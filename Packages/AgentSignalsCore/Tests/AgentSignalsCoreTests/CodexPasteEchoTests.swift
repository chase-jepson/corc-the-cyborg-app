import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// C0b delta 1: Codex draws a collapsed body as `[Pasted Content N chars]`, right after the preface with
/// no space (C0b-4, `codex/c0b-screens.txt` "T1 write 1b"); Claude draws `[Pasted text #N +L lines]`.
/// Each guard looks for its own CLI's placeholder, so a large Codex body gets its Enter.
final class CodexPasteEchoTests: XCTestCase {
  /// The production message of C0b's T1: its preface (id and sender as on the screen) and a framed body
  /// with the screen's body nonce, as long as the live one (23,886 characters, as Codex counts them).
  private func t1Message() throws -> PromptInjection {
    let line = try PromptLine.messagePreface(id: "c0b1a2b3c4d5e6f7", sender: "claude·peer 7Q2K").get()
    // The start line's size has 5 digits for any body this long, so the frame's length is fixed: its two
    // lines and 3 line breaks (the start line's, the empty line's, the end line's).
    let frame = BodyFrame.startLine("b0d7e1f2a3c4", size: 23_000).unicodeScalars.count
      + BodyFrame.endLine("b0d7e1f2a3c4").unicodeScalars.count + 3
    let text = "log ·\n" + String(repeating: "x", count: 23_886 - frame - 6)
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody(text).get(), nonce: "b0d7e1f2a3c4").get()
    XCTAssertEqual(body.text.unicodeScalars.count, 23_886)
    return try PromptInjection.make(line: line, body: body).get()
  }

  /// A machine of `subscription` at its prompt after one clean turn (Codex: `task_complete`).
  private func atPrompt(_ subscription: Subscription) -> AgentInputStateMachine {
    let machine = AgentInputStateMachine(subscription: subscription, generation: 1)
    switch subscription.provider {
    case .claude:
      return AgentInputStateMachine.claudeAtPrompt()
    case .codex:
      return machine.applying([
        signal(.turnStarted(), at: 1), signal(.promptRecorded(markers: []), at: 1.1),
        signal(.turnEnded(TurnEnd(replyHead: "ok", replyLength: 2)), at: 5),
      ])
    }
  }

  private func enter(_ machine: AgentInputStateMachine, shown: String) throws -> EnterGuard.Decision {
    let before = TerminalModeTracker.readyForPaste()
    return EnterGuard.decide(
      machine: machine, kind: .message, injection: try t1Message(), pasteStartedAt: Clock.at(10), pasteMark: before.mark,
      now: Clock.at(10.4), context: openContext(terminal: before.feeding(Data(shown.utf8), at: Clock.at(10.1))))
  }

  /// ⟲ Delta 1: the live Codex screen after the body paste — the preface wrapped over three lines, then
  /// `[Pasted Content 23886 chars]` with no space — gets the Enter. Before the fix no Codex body ever did:
  /// every large Codex message ended uncertain and opened the breaker.
  func testTheLiveCodexBodyPlaceholderGetsTheEnter() throws {
    let screen = try C0bFixture.screen("T1 write 1b")
    XCTAssertTrue(screen.contains("c0b1a2b3c4d5e6f7.[Pasted Content 23886 chars]"), "the fixture moved")
    XCTAssertEqual(try enter(atPrompt(.codexPersonal), shown: screen), .sendEnter(Data([0x0D])))
  }

  /// ⟲ The preface alone (write 1a's screen) is not the body: no Enter.
  func testTheCodexPrefaceAloneGetsNoEnter() throws {
    let screen = try C0bFixture.screen("T1 write 1a")
    XCTAssertEqual(
      try enter(atPrompt(.codexPersonal), shown: screen),
      .withhold("The pasted message body did not show in the session."))
  }

  /// ⟲ Each CLI's own placeholder only: Claude's in a Codex pane, or Codex's in a Claude pane, is not the
  /// body's echo.
  func testAPlaceholderCountsOnlyForItsOwnCLI() throws {
    let preface = try t1Message().line.text
    let claudeShown = "› \(preface) [Pasted text #1 +5 lines]"
    let codexShown = "› \(preface)[Pasted Content 23886 chars]"
    let withheld = EnterGuard.Decision.withhold("The pasted message body did not show in the session.")
    XCTAssertEqual(try enter(atPrompt(.codexPersonal), shown: claudeShown), withheld)
    XCTAssertEqual(try enter(atPrompt(.claudePersonal), shown: codexShown), withheld)
    XCTAssertTrue(try enter(atPrompt(.claudePersonal), shown: claudeShown).isSend)
  }

  /// ⟲ review-cxw S2 (probe P5): Codex's placeholder counts the body's characters (Unicode scalars, as
  /// Rust counts them). One of another size after the preface — a draft's, redrawn — is not this body.
  func testACodexPlaceholderOfAnotherSizeIsNotTheBody() throws {
    let preface = try t1Message().line.text
    let withheld = EnterGuard.Decision.withhold("The pasted message body did not show in the session.")
    XCTAssertEqual(try enter(atPrompt(.codexPersonal), shown: "› \(preface)[Pasted Content 5000 chars]"), withheld)
    XCTAssertEqual(try enter(atPrompt(.codexPersonal), shown: "› \(preface)[Pasted Content 23885 chars]"), withheld)
    XCTAssertTrue(try enter(atPrompt(.codexPersonal), shown: "› \(preface)[Pasted Content 23886 chars]").isSend)
  }

  /// ⟲ A Codex placeholder drawn BEFORE the preface (an older paste, a redraw) is not this body (review #4c).
  func testACodexPlaceholderBeforeThePrefaceIsNotTheBody() throws {
    let preface = try t1Message().line.text
    XCTAssertEqual(
      try enter(atPrompt(.codexPersonal), shown: "› [Pasted Content 23899 chars] \(preface)"),
      .withhold("The pasted message body did not show in the session."))
  }

  /// A short body Codex draws inline shows its nonce: that counts too.
  func testAnInlineCodexBodyCountsByItsNonce() throws {
    let preface = try t1Message().line.text
    XCTAssertTrue(try enter(atPrompt(.codexPersonal), shown: "› \(preface)Corc body b0d7e1f2a3c4 starts").isSend)
  }
}
