import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionMessaging
import XCTest

@testable import OrchestrationCore

/// What messaging says to Chase: one period at a sentence's end (review-f2 B4).
final class MessagingTextTests: XCTestCase {
  /// The reasons a reads-only recipient shows (MED-6): whole sentences, from their real sources.
  private var readsOnlyHolds: [DeliveryHold] {
    let codexOff = SignalSupport.automation(codexWritesEnabled: false)
      .writeGate(provider: .codex, version: "0.157.1")
    let reasons = [
      AgentAutomationUse.of(
        launch: AgentLaunchFacts(provider: .codex, writeGate: codexOff, lineage: .usable), offReason: nil, hasConversation: true
      ).reason,
      AgentAutomationUse.of(launch: nil, offReason: nil).reason,
      WritePause.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."]).text,
    ]
    return reasons.compactMap { $0 }.map(DeliveryHold.other)
  }

  /// ⟲ (review-f2 B4) The ✉ hover, Deliver Now's refusal and its "Not delivered" line end with ONE period
  /// for every recipient — a Codex or reads-only one too.
  func testNoMessagingTextEndsWithTwoPeriods() async throws {
    let holds = readsOnlyHolds + [.agentWorking, .notRunning, .messageTurnsInARow(10)]
    XCTAssertEqual(holds.count, 6)
    let ledger = try await MessagingFixtures.ledger()
    let message = try await MessagingFixtures.send("hi", in: ledger)
    for hold in holds {
      let texts = [
        MessagingText.badgeHelp(waiting: 1, hold: hold),
        MessagingText.badgeHelp(waiting: 2, hold: hold),
        MessagingText.deliverNowProblem(.step(.waiting(message, hold))) ?? "",
        "Can't deliver now: \(hold).",
      ]
      for text in texts {
        XCTAssertFalse(text.contains(".."), text)
        XCTAssertTrue(text.hasSuffix("."), text)
      }
    }
    XCTAssertEqual(
      MessagingText.badgeHelp(waiting: 1, hold: readsOnlyHolds[0]),
      "1 message waits: This session started with Type into Codex sessions off. With it on in Settings ▸ Automation, a Relaunch lets Corc type here.")
  }

  /// ⟲ (review-f6 B5) "Found one" and "couldn't check" both fail closed, but each says its own reason — the
  /// "already has" text only for a server that was found — for Claude's tools not pre-approved and for
  /// Codex's tools withheld (review-f2 B11).
  func testTheMessageToolsNoticesSayTheTrueReason() {
    XCTAssertEqual(MessagingText.messageToolsNotices([.notPreApproved(.defined)]), [MessagingText.toolsNotPreApproved])
    XCTAssertEqual(
      MessagingText.messageToolsNotices([.notPreApproved(.unchecked)]), [MessagingText.toolsNotPreApprovedUnchecked])
    XCTAssertEqual(MessagingText.messageToolsNotices([.codexWithoutTools(.defined)]), [MessagingText.codexWithoutTools])
    XCTAssertEqual(
      MessagingText.messageToolsNotices([.codexWithoutTools(.unchecked)]), [MessagingText.codexWithoutToolsUnchecked])
    XCTAssertEqual(
      MessagingText.messageToolsNotices([
        .codexWithoutTools(.unchecked), .notPreApproved(.unchecked), .notPreApproved(.defined), .notPreApproved(.unchecked),
      ]),
      [MessagingText.toolsNotPreApproved, MessagingText.toolsNotPreApprovedUnchecked, MessagingText.codexWithoutToolsUnchecked])
    XCTAssertEqual(MessagingText.messageToolsNotices([]), [])
    XCTAssertEqual(MessagingText.messageToolsNotices([.notPreApproved(.none)]), [])
    for found in [MessagingText.toolsNotPreApproved, MessagingText.codexWithoutTools] {
      XCTAssertTrue(found.contains("already has an MCP server named"), found)
    }
    for unchecked in [MessagingText.toolsNotPreApprovedUnchecked, MessagingText.codexWithoutToolsUnchecked] {
      XCTAssertFalse(unchecked.contains("already has"), unchecked)
      XCTAssertTrue(unchecked.hasPrefix("Corc couldn't check your"), unchecked)
    }
    XCTAssertTrue(MessagingText.codexWithoutTools.hasSuffix("Messages to that Codex session wait."))
    XCTAssertFalse(MessagingText.toolsNotPreApproved.contains("Codex"))
  }

  /// ⟲ (review-f6 B5) A check's unknown finding is "couldn't check", never "found"; both fail closed.
  func testAnUnknownFindingIsUncheckedNotDefined() {
    XCTAssertEqual(UserServerCheck(.unknown(path: "/private/tmp/x/.claude.json")), .unchecked)
    XCTAssertEqual(UserServerCheck(.defined(path: "/private/tmp/x/.mcp.json")), .defined)
    XCTAssertEqual(UserServerCheck(.none), .none)
    XCTAssertTrue(UserServerCheck.unchecked.mayDefineServer)
    XCTAssertTrue(UserServerCheck.defined.mayDefineServer)
    XCTAssertFalse(UserServerCheck.none.mayDefineServer)
  }

  /// ⟲ Retry's hover says what Retry does: it searches, then the message counts as delivered or goes back
  /// to Waiting; when the records can't be searched nothing changes. Retry never types it by itself.
  func testRetrysHoverSaysWhatRetryDoes() {
    let help = MessagingText.retryHelp
    XCTAssertTrue(help.contains("If the message is there, it becomes Delivered."), help)
    XCTAssertTrue(help.contains("If not, it goes back to Waiting."), help)
    XCTAssertTrue(help.contains("If Corc can't search the records, nothing changes, and the list says why."), help)
    XCTAssertFalse(help.contains("type it again"), help)
  }

  /// The hover describes the manual override, including own text after the breaker closes.
  func testDeliverNowsHoverNamesTheManualOverride() {
    let help = MessagingText.deliverNowHelp
    XCTAssertTrue(help.contains("Your click can pass your unsent text"), help)
    XCTAssertTrue(help.contains("Corc's earlier text still in the input box"), help)
    XCTAssertTrue(help.contains("an earlier input Corc couldn't confirm"), help)
    XCTAssertTrue(help.contains("the \(MessageLimits.standard.messageTurnsInARow)-turns-in-a-row hold"), help)
    XCTAssertTrue(help.contains("a Codex sub-agent Corc can't tell has ended"), help)
    XCTAssertTrue(help.contains("a fresh session waiting after Plan mode"), help)
    XCTAssertTrue(help.contains("Text already in the box goes with the message after you confirm."), help)
    XCTAssertFalse(help.contains("only five"), help)
    XCTAssertTrue(help.hasSuffix("Every other hold still applies."), help)
    XCTAssertEqual(MessageLimits.standard.messageTurnsInARow, 10)
  }
}
