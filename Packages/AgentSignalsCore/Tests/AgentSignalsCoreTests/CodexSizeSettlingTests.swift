import Foundation
import XCTest
@testable import AgentSignalsCore

/// CX8g, finding 2 of the second on-screen run (docs/evidence/codex-live-cx8f-2026-11-05.md): on a pane narrow enough that the banner's buttons wrap to their own row, the pane resized as the run began,
/// and the first look came about 34 ms later, before Codex redrew. It read "a list or a dialog covers Codex's input box" or "Codex's status line doesn't show" and held, 9 of 9. One rule, at the reader:
/// rows read inside the window after a size change say nothing. Every write waits that out, bounded, and fails closed in its own words.
final class CodexSizeSettlingTests: XCTestCase {
  private func facts(_ seconds: TimeInterval?) -> ViewFacts {
    ViewFacts(
      columns: 87, rows: 40, ptyColumns: 87, ptyRows: 40, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
      focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false), secondsSinceSizeChange: seconds)
  }

  private func seen(_ screen: PaneScreen, sizeChanged seconds: TimeInterval?) -> PaneScreen {
    PaneScreen(
      rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: screen.isCursorVisible,
      isAlternateScreen: screen.isAlternateScreen, isRedrawing: screen.isRedrawing, view: facts(seconds))
  }

  private func idle() throws -> PaneScreen {
    try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")["a-A-ready"])
  }

  private func read(_ screen: PaneScreen) -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: nil)
  }

  // MARK: The reader

  /// ⟲ Mutant: no rule at the reader. Inside the window a screen reads as settling, whatever its rows look like. Past it, and with no change at all, it reads as it always did.
  func testAReadInsideTheWindowSaysNothingYet() throws {
    let idle = try idle()
    XCTAssertEqual(read(idle), .mainConversation)
    XCTAssertEqual(read(seen(idle, sizeChanged: nil)), .mainConversation)
    XCTAssertEqual(read(seen(idle, sizeChanged: 0.03)), .cannotTell(.sizeSettling))
    XCTAssertEqual(read(seen(idle, sizeChanged: 1.49)), .cannotTell(.sizeSettling))
    XCTAssertEqual(read(seen(idle, sizeChanged: 1.5)), .mainConversation)
    let moved = idle.replacing([idle.rows.count - 2: ""])
    XCTAssertEqual(read(seen(moved, sizeChanged: 0.03)), .cannotTell(.sizeSettling), "the wrong words live")
    XCTAssertNotEqual(read(seen(moved, sizeChanged: 2)), .cannotTell(.sizeSettling), "past the window it is a screen problem, in its own words")
  }

  /// ⟲ The look that answers a hold reads nothing there either: "can't read" is never "empty".
  func testALookInsideTheWindowIsNeverAnEmptyBox() throws {
    let idle = try idle()
    XCTAssertTrue(CodexScreenReader.showsIdleMainBox(seen(idle, sizeChanged: 2), hasHadSubAgent: false, threadName: nil))
    XCTAssertFalse(CodexScreenReader.showsIdleMainBox(seen(idle, sizeChanged: 0.1), hasHadSubAgent: false, threadName: nil))
    XCTAssertEqual(ClaudeBoxLook(codexOn: seen(idle, sizeChanged: 0.1), hasHadSubAgent: false, threadName: nil, at: Clock.at(1)).box, .notSeen)
  }

  /// ⟲ A sub-agent's frame or an approval read there holds as itself: it never turns into a wait that could pass.
  func testASubAgentOrAnApprovalKeepsItsOwnHold() throws {
    let subAgent = try CodexScreenFixture.screen("sub-v2-65", in: CodexNarrowPaneTests.path)
    guard case .subAgent = read(seen(subAgent, sizeChanged: 0.1)) else { return XCTFail("\(read(seen(subAgent, sizeChanged: 0.1)))") }
    let approval = try CodexScreenFixture.screen("u-sub-exec", in: CodexApprovalShapesTests.cx3Path)
    guard case .approval = read(seen(approval, sizeChanged: 0.1)) else { return XCTFail("\(read(seen(approval, sizeChanged: 0.1)))") }
  }

  /// ⟲ The words, if it ever shows.
  func testTheHoldsWords() {
    XCTAssertEqual(
      InjectionHold.codexScreenUnclear(.sizeSettling).text,
      "Corc can't tell which Codex conversation is on screen: this pane just changed size, and Codex hasn't redrawn it yet. It holds its messages until it can.")
  }

  // MARK: The write

  private func pane() async throws -> FakeCodexPane {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(10)
    return pane
  }

  private func run(_ write: AutomationWrite, _ pane: FakeCodexPane) async -> AutomationWriteOutcome {
    await pane.runner().run(write, into: pane, writeAhead: SettlingWriteAhead())
  }

  /// ⟲ Mutant: no wait in the runner. Every kind of write waits a settling size out, and goes in whole on the next read. No hold, no breaker.
  func testEveryKindOfWriteWaitsTheSizeOut() async throws {
    for kind in WriteKind.withNoLimitStanding {
      let pane = try await pane()
      let started = await pane.now
      await pane.set { $0.sizeSettlesAt = started.addingTimeInterval(1.5) }
      let outcome = await run(try lineWrite(kind: kind), pane)
      guard case .recorded = outcome else { return XCTFail("\(kind): \(outcome)") }
      let writes = await pane.writes
      XCTAssertEqual(writes.last, Data([0x0D]), "\(kind)")
      let ended = await pane.now
      XCTAssertGreaterThanOrEqual(ended.timeIntervalSince(started), 1.5, "\(kind): it did wait")
      let breakers = await pane.breakerReasons
      XCTAssertTrue(breakers.isEmpty, "\(kind): \(breakers)")
    }
  }

  /// ⟲ Mutant: no bound. A size that keeps changing: nothing is typed, the wait ends, and the hold says why, with no breaker. Fails closed.
  func testASizeThatKeepsChangingHoldsInItsOwnWords() async throws {
    for kind in WriteKind.withNoLimitStanding {
      let pane = try await pane()
      let started = await pane.now
      await pane.set { $0.sizeSettlesAt = started.addingTimeInterval(3600) }
      let outcome = await run(try lineWrite(kind: kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.codexScreenUnclear(.sizeSettling).text), "\(kind)")
      let writes = await pane.writes
      XCTAssertTrue(writes.isEmpty, "\(kind)")
      let ended = await pane.now
      XCTAssertEqual(ended.timeIntervalSince(started), PaneInjectionRunner.sizeSettleWait, accuracy: 0.2, "\(kind)")
      let breakers = await pane.breakerReasons
      XCTAssertTrue(breakers.isEmpty, "\(kind): \(breakers)")
    }
  }

  /// ⟲ Mutant: the wait covers only the settling size. The redraw's last frame comes 0.9 s after the change: the window closes at 1.5 s, and the output isn't quiet until 1.9 s. Every kind of write waits that out too, and goes in whole, where it read "still printing" and counted as a try.
  func testALateRedrawIsWaitedOutToo() async throws {
    for kind in WriteKind.withNoLimitStanding {
      let pane = try await pane()
      let started = await pane.now
      await pane.set {
        $0.sizeSettlesAt = started.addingTimeInterval(1.5)
        $0.redrawPrintsUntil = started.addingTimeInterval(0.9)
      }
      let outcome = await run(try lineWrite(kind: kind), pane)
      guard case .recorded = outcome else { return XCTFail("\(kind): \(outcome)") }
      let ended = await pane.now
      XCTAssertGreaterThanOrEqual(ended.timeIntervalSince(started), 1.85, "\(kind): it waited past the window")
      let breakers = await pane.breakerReasons
      XCTAssertTrue(breakers.isEmpty, "\(kind): \(breakers)")
    }
  }

  /// ⟲ Mutant: no bound on the quiet rule's wait. Output that never stops past a size change: nothing is typed, the same bound ends the wait, and the hold stands in its own words.
  func testARedrawThatNeverStopsHoldsInItsOwnWords() async throws {
    let pane = try await pane()
    let started = await pane.now
    await pane.set {
      $0.sizeSettlesAt = started.addingTimeInterval(1.5)
      $0.redrawPrintsUntil = started.addingTimeInterval(3600)
    }
    let outcome = await run(try lineWrite(kind: .handoffRequest), pane)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.recentOutput.text))
    let writes = await pane.writes
    XCTAssertTrue(writes.isEmpty)
    let ended = await pane.now
    XCTAssertEqual(ended.timeIntervalSince(started), PaneInjectionRunner.sizeSettleWait, accuracy: 0.2)
  }

  /// ⟲ Mutant: the quiet rule waits with no size change. A pane that prints with its size still holds at once, as it always did.
  func testOutputWithNoSizeChangeHoldsAtOnce() async throws {
    let pane = try await pane()
    let started = await pane.now
    await pane.output("the agent prints")
    let outcome = await run(try lineWrite(kind: .handoffRequest), pane)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.recentOutput.text))
    let ended = await pane.now
    XCTAssertLessThan(ended.timeIntervalSince(started), 0.1)
  }

  /// ⟲ Mutant: any hold with the quiet rule in it waits. A key past the window stops the wait at once, however loud the redraw was.
  func testAKeyStopsTheQuietRulesWait() async throws {
    let pane = try await pane()
    let started = await pane.now
    await pane.set {
      $0.sizeSettlesAt = started.addingTimeInterval(1)
      $0.redrawPrintsUntil = started.addingTimeInterval(0.95)
    }
    try await pane.type("x")
    let outcome = await run(try lineWrite(kind: .message), pane)
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertTrue(writes.isEmpty)
    let ended = await pane.now
    XCTAssertLessThan(ended.timeIntervalSince(started), 1.5, "it stopped as the window closed, not when the output went quiet")
  }

  /// ⟲ A real hold still stops the write, at once past the wait: a key during it.
  func testAKeyDuringTheWaitStillHolds() async throws {
    let pane = try await pane()
    let started = await pane.now
    await pane.set { $0.sizeSettlesAt = started.addingTimeInterval(1) }
    try await pane.type("x")
    let outcome = await run(try lineWrite(kind: .message), pane)
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertTrue(writes.isEmpty)
  }

  /// ⟲ Mutant: the guards don't wait. The size changes with Corc's text in the box: it waits, and the Enter goes. Before, Corc's text stayed in the box with the breaker open.
  func testASizeChangeWithTheWriteInTheBoxWaitsForTheEnter() async throws {
    let pane = try await pane()
    await pane.set { $0.sizeSettlesOnceWritten = 1.5 }
    let outcome = await run(try lineWrite(kind: .message), pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let breakers = await pane.breakerReasons
    XCTAssertTrue(breakers.isEmpty, "\(breakers)")
  }
}

private struct SettlingWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
