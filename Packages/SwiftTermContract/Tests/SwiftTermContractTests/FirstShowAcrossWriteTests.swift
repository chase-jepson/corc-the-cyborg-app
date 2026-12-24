import Foundation
import SessionPaneCore
import XCTest

@testable import AgentSignalsCore

/// #89, items 4 and 5: a Codex pane's view exists from its start, so a write can go in while it has never been on screen, and its first show can land in the middle of one. First show means: the view gets its real
/// size, the PTY resizes and Codex redraws. CX8b's worst bug was this class: a look across Corc's own resize threw away a finished handoff. So each first show here takes the path every resize takes, and each
/// test plays Codex 0.166.0's own bytes for that very moment (the stand-in, zero real turns). The runner, the monitor, the reader, the machine and the view are real; the clock is fake.
@MainActor
final class FirstShowAcrossWriteTests: XCTestCase {
  private func message() throws -> AutomationWrite { try message(body: "body", framed: "framed") }

  /// A message as Corc builds it, from the capture's own texts: the body `body`, framed as `framed`.
  private func message(body name: String, framed: String) throws -> AutomationWrite {
    let line = try LegacyWords.preface(id: "9f3a1c7e", sender: "corc·personal").get()
    XCTAssertEqual(line.text, try FirstShowCapture.text("line"), "the capture typed this write's own bytes")
    let body = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(try FirstShowCapture.text(name)).get(), nonce: "b1c2d3e4f5a60718").get()
    XCTAssertEqual(body.text, try FirstShowCapture.text(framed), "the capture typed this write's own bytes")
    return AutomationWrite(kind: .message, injection: try PromptInjection.make(line: line, body: body).get())
  }

  private func oneLine(_ kind: WriteKind, _ text: String) throws -> AutomationWrite {
    AutomationWrite(kind: kind, injection: PromptInjection(line: try PromptLine.replaying(try FirstShowCapture.text(text), marker: "1a2b3c4d5e6f7a8b").get()))
  }

  private static let enter = Data([0x0D])

  /// The bytes of `write`, in the order they must go: nothing else, nothing twice. A Codex body's paste starts on its own line.
  private func expected(_ write: AutomationWrite) -> [Data] {
    let injection = write.injection.startingBodyOnItsOwnLine()
    let pastes = [injection.lineWrite] + (injection.bodyWrite.map { [$0] } ?? [])
    return pastes + [Self.enter]
  }

  private func assertLandedWhole(_ outcome: AutomationWriteOutcome, _ write: AutomationWrite, _ stage: FirstShowStage, _ note: String, line: UInt = #line) {
    guard case .recorded = outcome else { return XCTFail("\(note): \(outcome)", line: line) }
    XCTAssertEqual(stage.cli.writes, expected(write), note, line: line)
    let signals = stage.monitor.current.signals
    XCTAssertFalse(signals.machine.isBreakerOpen, note, line: line)
    XCTAssertNil(signals.machine.unsentInput(now: stage.clock.now, seen: nil, terminal: signals.terminal), "\(note): no false \"You typed\"", line: line)
  }

  // MARK: Item 5: never shown

  /// ⟲ Stall A, on the stand-in. A relaunched pane in Single layout, never drawn: its conversation has turns from before the launch, and none since. A message is typed and delivered with no Show.
  /// Before this fix it held 86 s with 0 bytes. Mutant: the view at mount again (`PaneViewStart`).
  func testAMessageGoesIntoARelaunchedPaneNeverShown() async throws {
    let stage = try FirstShowStage(
      capture: FirstShowCapture("relaunch-80x24"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: nil, hasTurnThisLaunch: false, earlier: .turns)
    let write = try message()
    let outcome = await stage.run(write)
    assertLandedWhole(outcome, write, stage, "never shown")
    XCTAssertNil(stage.view?.view.window, "off window throughout")
    XCTAssertEqual(stage.view?.sizes, [], "no resize, so Codex never redrew")
  }

  /// ⟲ The same with a pane that has had a turn this launch.
  func testAMessageGoesIntoAPaneNeverShownAfterAFirstTurn() async throws {
    let stage = try FirstShowStage(capture: FirstShowCapture("plain-80x24"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: nil)
    let write = try message()
    assertLandedWhole(await stage.run(write), write, stage, "never shown")
  }

  /// ⟲ What the stall was: with no view the same pane reads no screen, holds, and types nothing. This pins that the tests above fail without the rule, whatever the rule says today.
  func testWithNoViewThePaneHolds() async throws {
    let stage = try FirstShowStage(
      capture: FirstShowCapture("relaunch-80x24"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: nil, hasTurnThisLaunch: false, earlier: .turns,
      isViewAtStart: false)
    let outcome = await stage.run(try message())
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes, [])
  }

  /// ⟲ review-unseen's captures: a fresh session at 80x24, a first turn, then each write, never shown, through the real runner. The rotation's request; Continue; a message whose
  /// body is so long Codex shows its paste as a placeholder. Mutant: the view at mount again (`PaneViewStart`).
  func testEachWriteGoesIntoAPaneNeverShown() async throws {
    let request = try FirstShowStage(capture: FirstShowCapture("never-request-80x24"), echoes: ["line-in"], turn: "turn", start: (80, 24), show: nil)
    let asked = try oneLine(.handoffRequest, "request")
    assertLandedWhole(await request.run(asked), asked, request, "the request")
    let next = try FirstShowStage(capture: FirstShowCapture("never-continue-80x24"), echoes: ["line-in"], turn: "turn", start: (80, 24), show: nil)
    let going = try oneLine(.continuePrompt, "continue")
    assertLandedWhole(await next.run(going), going, next, "Continue")
    let huge = try FirstShowStage(capture: FirstShowCapture("never-huge-80x24"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: nil)
    let long = try message(body: "huge", framed: "hugeFramed")
    assertLandedWhole(await huge.run(long), long, huge, "a huge paste")
    for stage in [request, next, huge] {
      XCTAssertNil(stage.view?.view.window)
      XCTAssertEqual(stage.view?.sizes, [], "no resize, so Codex never redrew")
    }
  }

  // MARK: #89 round 2: resumed after a sub-agent

  /// ⟲ A relaunched pane whose conversation had a sub-agent, never shown, its status row whole at 80 wide (a short folder): a message goes in whole, through the real runner. Codex 0.166.0
  /// resumed draws no label, so this row once read `labelMissing` and held every write. Its sub-agent isn't proven V2: a whole row needs no such proof. Mutant: the label rule counts history
  /// (`CodexScreenReader`, `isLabelRule`).
  func testAMessageGoesIntoAResumedPaneThatHadASubAgent() async throws {
    let stage = try FirstShowStage(
      capture: FirstShowCapture("resumed-msg-80x24"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: nil, hasTurnThisLaunch: false,
      earlier: .subAgent(isV2: false))
    let write = try message()
    assertLandedWhole(await stage.run(write), write, stage, "resumed, 80x24")
    let thread = stage.monitor.current.signals.codexThread
    XCTAssertTrue(thread.hasSubAgent, "the session had one")
    XCTAssertFalse(thread.hasSubAgentThisLaunch, "none since the relaunch")
  }

  /// ⟲ Continue the same way, at 140x40. Continue's write kind takes no look's answer to a first turn (a successor's kickoff gives it one), so this pane has had a turn since its start: no
  /// sub-agent record, so the label rule stays off. Mutant: the label rule counts history.
  func testContinueGoesIntoAResumedPaneThatHadASubAgent() async throws {
    let stage = try FirstShowStage(
      capture: FirstShowCapture("resumed-continue-140x40"), echoes: ["line-in"], turn: "turn", start: (140, 40), show: nil, hasTurnThisLaunch: true,
      earlier: .subAgent(isV2: false))
    let write = try oneLine(.continuePrompt, "continue")
    assertLandedWhole(await stage.run(write), write, stage, "resumed, 140x40")
  }

  /// ⟲ A first show across a write on such a pane no longer flips its reading. At 80x24 its long folder cuts the row, and with its sub-agent proven V2 it reads as main; the show makes the row
  /// whole, which read `labelMissing`, so the Enter never went and Corc's text stayed in the box. The show lands at each look from the body's on. Mutant: the label rule counts history.
  func testAFirstShowAcrossAWriteOnAResumedPaneKeepsItsReading() async throws {
    let looks = try await sweep(
      capture: "resumed-show-140x40", echoes: ["line-in", "body-in"], afterWrites: 2, to: (140, 40), hasTurnThisLaunch: false, earlier: .subAgent(isV2: true), write: message)
    XCTAssertGreaterThanOrEqual(looks, 3, "the sweep reached the Enter's own looks")
  }

  /// ⟲ The cut row's rule stands: with its sub-agent not proven V2, the same pane at 80x24 types nothing, and says why. A V1 sub-agent comes back on a resume, and its box reads like main's.
  /// Mutant: the cut row's rule counts this launch's sub-agents only.
  func testAResumedPaneWithAnUnprovenSubAgentHoldsOnACutRow() async throws {
    let stage = try FirstShowStage(
      capture: FirstShowCapture("resumed-show-140x40"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: nil, hasTurnThisLaunch: true,
      earlier: .subAgent(isV2: false))
    let outcome = await stage.run(try message())
    XCTAssertEqual(outcome, .notWritten(InjectionHold.codexScreenUnclear(.statusLineCut).text))
    XCTAssertEqual(stage.cli.writes, [])
  }

  // MARK: Item 4: the first show lands during a write

  /// Every look, from the first byte's on: the first show lands there, once the given writes went in. Each must end whole, with the same bytes in the same order. Stops when the show would land after the CR.
  private func sweep(
    capture name: String, echoes: [String], afterWrites: Int, to size: (columns: Int, rows: Int), start: (columns: Int, rows: Int) = (80, 24), isBeforeFrames: Bool = false,
    hasTurnThisLaunch: Bool = true, earlier: FirstShowStage.Earlier = .none, write make: () throws -> AutomationWrite, file: StaticString = #filePath, line: UInt = #line
  ) async throws -> Int {
    var landed = 0
    for look in 0..<200 {
      let stage = try FirstShowStage(
        capture: FirstShowCapture(name), echoes: echoes, turn: "turn", start: start,
        show: .init(afterWrites: afterWrites, look: look, columns: size.columns, rows: size.rows, isBeforeFrames: isBeforeFrames), hasTurnThisLaunch: hasTurnThisLaunch, earlier: earlier)
      let write = try make()
      let outcome = await stage.run(write)
      // Past the CR it is no first show across this write, and its frames are for another moment.
      guard stage.didShow else { return landed }
      landed += 1
      assertLandedWhole(outcome, write, stage, "\(name), look \(look)", line: line)
      XCTAssertEqual(stage.view?.sizes, ["\(size.columns)x\(size.rows)"], "\(name), look \(look): the one resize", line: line)
    }
    XCTFail("no end to the sweep", line: line)
    return landed
  }

  /// ⟲ A message whose body is in the box: the show lands before the Enter, at each look up to the last one in `writeEnter`. Wide. Mutant: the reader's size rule off, so a look across it reads the old rows.
  func testAFirstShowAcrossAMessageInTheBoxWide() async throws {
    let looks = try await sweep(capture: "msg-120x40", echoes: ["line-in", "body-in"], afterWrites: 2, to: (120, 40), write: message)
    XCTAssertGreaterThanOrEqual(looks, 3, "the sweep reached the Enter's own looks")
  }

  /// ⟲ The frame race: the show lands before the view takes the body's echo, drawn for the old size. It lands on the new buffer in the wrong place, and only the redraw puts it right. The Enter waits for that. Mutant: the reader's size rule off.
  func testAnEchoDrawnForTheOldSizeLandingAfterTheFirstShow() async throws {
    let wide = try await sweep(capture: "msg-120x40", echoes: ["line-in", "body-in"], afterWrites: 2, to: (120, 40), isBeforeFrames: true, write: message)
    XCTAssertGreaterThanOrEqual(wide, 3)
    let short = try await sweep(capture: "msg-58x19", echoes: ["line-in", "body-in"], afterWrites: 2, to: (58, 19), isBeforeFrames: true, write: message)
    XCTAssertGreaterThanOrEqual(short, 3)
  }

  /// ⟲ The same, short and narrow: Codex caps its box and cuts its status row, so only the box's rows prove the conversation.
  func testAFirstShowAcrossAMessageInTheBoxShort() async throws {
    let looks = try await sweep(capture: "msg-58x19", echoes: ["line-in", "body-in"], afterWrites: 2, to: (58, 19), write: message)
    XCTAssertGreaterThanOrEqual(looks, 3)
  }

  /// ⟲ The show lands between the line's paste and the body's: the body waits the redraw out, and goes in once.
  func testAFirstShowBetweenAMessagesPastes() async throws {
    let stage = try FirstShowStage(
      capture: FirstShowCapture("between-120x40"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: .init(afterWrites: 1, look: 0, columns: 120, rows: 40))
    let write = try message()
    assertLandedWhole(await stage.run(write), write, stage, "between the pastes")
    XCTAssertTrue(stage.didShow)
  }

  /// ⟲ The show lands before the first byte, with the write already asked for: the write waits, then goes in at the new size. Wide and short.
  func testAFirstShowJustBeforeAMessage() async throws {
    for (name, size) in [("before-120x40", (columns: 120, rows: 40)), ("before-58x19", (columns: 58, rows: 19))] {
      let stage = try FirstShowStage(
        capture: FirstShowCapture(name), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: .init(afterWrites: 0, look: 0, columns: size.columns, rows: size.rows))
      let write = try message()
      assertLandedWhole(await stage.run(write), write, stage, name)
      XCTAssertTrue(stage.didShow, name)
    }
  }

  /// ⟲ The rotation's request across a first show. Wide, and at the 58x19 where its long text scrolled off the box's first row (CX8f, finding 1).
  func testAFirstShowAcrossTheRequest() async throws {
    for (name, size) in [("request-120x40", (columns: 120, rows: 40)), ("request-58x19", (columns: 58, rows: 19))] {
      let looks = try await sweep(capture: name, echoes: ["line-in"], afterWrites: 1, to: size, write: { try self.oneLine(.handoffRequest, "request") })
      XCTAssertGreaterThanOrEqual(looks, 3, name)
    }
  }

  /// ⟲ Continue across a first show: a fresh session, adopted at its cell's size, whose first show lands as Corc types Continue.
  func testAFirstShowAcrossContinue() async throws {
    let looks = try await sweep(
      capture: "continue-120x40", echoes: ["line-in"], afterWrites: 1, to: (120, 40), start: (87, 31), write: { try self.oneLine(.continuePrompt, "continue") })
    XCTAssertGreaterThanOrEqual(looks, 3)
  }

  // MARK: Item 4: the rotation's look

  /// ⟲ CX8b's own case on a first show. An Enter that wrote no record stands (`/status`): the look finds it across the resize, as it must not call it gone, and the box's rows say nothing there. Past the redraw and
  /// the window, Codex's idle box answers it, so the owner never reads "You typed". Two guards stand here, each enough alone: the reader's size rule and the idle box's settle. So the mutant takes both off.
  func testAnUnseenEnterIsAnsweredOnlyPastTheFirstShow() throws {
    let stage = try FirstShowStage(capture: FirstShowCapture("idle-58x19"), echoes: [], turn: "turn", start: (80, 24), show: nil)
    _ = stage.screen()
    stage.tick()
    _ = stage.monitor.recordUserInput(isSubmitKey: true)
    stage.clock.advance(6)
    stage.tick()
    let view = try XCTUnwrap(stage.view)
    view.firstShow(columns: 58, rows: 19)
    XCTAssertEqual(view.sizes, ["58x19"])
    let across = stage.screen()
    XCTAssertEqual(across?.view?.isAcrossResize, true)
    let thread = stage.monitor.current.signals.codexThread
    XCTAssertEqual(ClaudeBoxLook(codexOn: across, hasHadSubAgent: thread.hasSubAgent, threadName: thread.threadName, at: stage.clock.now).box, .notSeen, "can't read is never empty")
    XCTAssertEqual(stage.unsentInput(), .unseenEnter, "across the first show it can't say the Enter is gone")
    stage.clock.advance(FirstShowStage.redrawSeconds + 0.01)
    stage.tick()
    XCTAssertEqual(stage.unsentInput(), .unseenEnter, "inside the window, with Codex redrawn")
    stage.clock.advance(ViewFacts.redrawSeconds)
    stage.tick()
    XCTAssertNil(stage.unsentInput(), "the box stood idle past the window: nothing waits")
  }

  /// ⟲ The owner's recorded key still holds a write after a first show moved their draft: the text stands in the box, in Codex's own draw, and the first show moves it. Past the redraw, past the
  /// key's own moment and past the window, the key's hold stands, every character is still in the box, and no byte goes over it. The hold comes from the key the pane recorded, not from a
  /// guard of the first show's own. Mutant: the owner's text holds no write.
  func testTheOwnersKeyStillHoldsAWriteAfterAFirstShowMovesTheirDraft() async throws {
    let stage = try FirstShowStage(capture: FirstShowCapture("between-120x40"), echoes: ["line-in", "body-in"], turn: "turn", start: (80, 24), show: nil)
    stage.cli.printNextEcho()
    _ = stage.screen()
    _ = stage.monitor.recordUserInput(isSubmitKey: false, isTextEdit: true)
    stage.clock.advance(5)
    stage.view?.firstShow(columns: 120, rows: 40)
    stage.clock.advance(FirstShowStage.redrawSeconds + 0.01)
    _ = stage.screen()
    stage.tick()
    stage.clock.advance(ViewFacts.redrawSeconds + 1)
    let shown = try XCTUnwrap(stage.screen())
    stage.tick()
    XCTAssertFalse(shown.view?.isAcrossResize ?? true)
    XCTAssertTrue(shown.rows.contains { $0.contains("CommandOS message 9f3a1c7e") }, "the box holds the draft at its new size: \(shown.rows.suffix(8))")
    let outcome = await stage.run(try message())
    XCTAssertEqual(outcome, .notWritten(InjectionHold.userTyping.text))
    XCTAssertEqual(stage.cli.writes, [], "no byte over the owner's draft")
  }
}
