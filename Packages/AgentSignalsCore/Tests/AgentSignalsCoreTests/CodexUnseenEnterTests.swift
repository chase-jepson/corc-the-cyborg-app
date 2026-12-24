import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// #87, the second on-screen run (docs/evidence/codex-live-recheck-2026-11-03.md): an Enter Codex takes with no prompt held its pane for good. The trust dialog's held the first
/// session in any new folder; `/side`'s too. For Codex only, its idle main box, standing since the Enter's settle, lapses it. Nothing else does. Captured screens.
final class CodexUnseenEnterTests: XCTestCase {
  private func idle() throws -> PaneScreen {
    try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")["a-A-ready"])
  }

  private func side() throws -> PaneScreen {
    try CodexScreenFixture.screen("side-open-120", in: CodexNarrowPaneTests.path)
  }

  /// A fresh pane whose Enter came at second 10, looked at and read at `now`, its output last at `lastOutput`.
  private func holds(
    _ screen: PaneScreen?, kind: WriteKind = .message, subscription: Subscription = .codexPersonal, enterAt: TimeInterval = 10, lastOutput: TimeInterval = 11,
    now: TimeInterval = 20, checkpoint: VerdictCheckpoint = .beforePaste, threadName: String? = nil
  ) throws -> [InjectionHold] {
    let folder = try TempFolder()
    defer { folder.remove() }
    let signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: subscription, spoolPath: folder.path("signals.jsonl"), launchedAt: Clock.at(0),
        launchVersion: "0.164.0", expectsStatusLine: false)
    ).recordingUserInput(isSubmitKey: true, at: Clock.at(enterAt))
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004hx".utf8), at: Clock.at(lastOutput))
    let look = ClaudeBoxLook(codexOn: screen, hasHadSubAgent: false, threadName: threadName, at: Clock.at(now))
    let context = VerdictContext(
      writeGate: .allowed, terminal: terminal, claudeBox: look,
      codexScreen: subscription.provider == .codex ? CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: threadName) : nil)
    return signals.machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(now), context: context).holds
  }

  /// ⟲ The bug, reproduced: an Enter at the trust dialog, then Codex's idle main box. Standing 3 s, nothing holds a message, the first-turn hold included.
  func testTheTrustDialogsEnterLapsesOnTheIdleBox() throws {
    XCTAssertEqual(try holds(try idle()), [])
    XCTAssertEqual(try holds(try idle(), kind: .handoffRequest), [])
  }

  /// ⟲ While the dialog itself shows, the Enter and the first-turn hold stand.
  func testTheTrustDialogItselfKeepsIt() throws {
    let rows = try C0bFixture.screen("Trust dialog").components(separatedBy: "\n")
    let dialog = PaneScreen(rows: rows, cursorRow: 0, cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true, isRedrawing: false)
    let found = try holds(dialog)
    XCTAssertTrue(found.contains(.unseenEnter), "\(found)")
    XCTAssertTrue(found.contains(.firstTurnPending), "\(found)")
  }

  /// ⟲ Mutant "lapsing on a `/side` box": `/side`'s Enter holds while its box shows. Its box and its hint are not main's.
  func testASideBoxKeepsIt() throws {
    let found = try holds(try side())
    XCTAssertTrue(found.contains(.unseenEnter), "\(found)")
    // At each captured width, where the status row is cut and the thread's own name is known.
    for width in CodexNarrowPaneTests.widths.filter({ $0 != 100 }) {
      let narrow = try CodexScreenFixture.screen("side-\(width)", in: CodexNarrowPaneTests.path)
      let held = try holds(narrow, threadName: CodexNarrowPaneTests.short)
      XCTAssertTrue(held.contains(.unseenEnter), "\(width): \(held)")
    }
  }

  /// ⟲ Mutant "lapsing during a Working row": a turn that began keeps it, under any header. So does a picker, with its hidden cursor.
  func testAWorkingRowAndAPickerKeepIt() throws {
    let screen = try idle()
    for text in ["• Working (3s • esc to interrupt)", "◦ Thinking (0s • esc to interrupt)"] {
      let found = try holds(screen.replacing([screen.cursorRow - 2: text]))
      XCTAssertTrue(found.contains(.unseenEnter), "\(text): \(found)")
    }
    let picker = PaneScreen(
      rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: false, isAlternateScreen: true, isRedrawing: false)
    XCTAssertTrue(try holds(picker).contains(.unseenEnter))
  }

  /// ⟲ The sequence: an Enter that really started a turn must not lapse before its `task_started` is read. Inside the match window it isn't "unseen" yet; past that, a box that
  /// hasn't stood the whole settle, or output since, keeps it. A turn draws (its Working row animates), so it never stands quiet.
  func testAnEnterThatMayHaveStartedATurnDoesNotLapseEarly() throws {
    XCTAssertTrue(try holds(try idle(), enterAt: 19, lastOutput: 18, now: 20).contains(.userTyping), "inside the match window")
    XCTAssertTrue(try holds(try idle(), enterAt: 17.5, lastOutput: 10, now: 20).contains(.unseenEnter), "past the window, inside the settle")
    XCTAssertTrue(try holds(try idle(), enterAt: 10, lastOutput: 19.99, now: 20).contains(.unseenEnter), "output a moment ago")
    let terminalBusy = try holds(try idle(), enterAt: 10, lastOutput: 18, now: 20)
    XCTAssertTrue(terminalBusy.contains(.unseenEnter), "output inside the settle: \(terminalBusy)")
  }

  /// ⟲ Claude's behaviour does not change: an idle box answers nothing of an unseen Enter there.
  func testClaudeKeepsIt() throws {
    let found = try holds(try idle(), subscription: .claudePersonal)
    XCTAssertTrue(found.contains(.unseenEnter), "\(found)")
  }

  /// ⟲ Only the write kinds that stand on the box. The limit's continue and Continue keep it.
  func testOnlyTheKindsThatStandOnTheBox() throws {
    for kind in [WriteKind.continuePrompt, .limitContinue] {
      XCTAssertTrue(try holds(try idle(), kind: kind).contains(.unseenEnter), "\(kind)")
    }
  }

  // MARK: A key on a `/side` box (live run, 2026-11-03, miss 1, review F1)

  /// A fresh pane whose keys, none a text edit, went in on these screens at these seconds, shown `screen` at `now`.
  private func holdsAfterKeys(
    _ keys: [(on: PaneScreen?, at: TimeInterval)], shown screen: PaneScreen?, kind: WriteKind = .message, subscription: Subscription = .codexPersonal, lastOutput: TimeInterval = 11,
    now: TimeInterval = 20
  ) throws -> [InjectionHold] {
    let folder = try TempFolder()
    defer { folder.remove() }
    var signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: subscription, spoolPath: folder.path("signals.jsonl"), launchedAt: Clock.at(0),
        launchVersion: "0.164.0", expectsStatusLine: false))
    for key in keys {
      signals = signals.recordingUserInput(isSubmitKey: false, codexLook: CodexOverlayLook(on: key.on), at: Clock.at(key.at))
    }
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004hx".utf8), at: Clock.at(lastOutput))
    let look = ClaudeBoxLook(codexOn: screen, hasHadSubAgent: false, threadName: nil, at: Clock.at(now))
    let context = VerdictContext(
      writeGate: .allowed, terminal: terminal, claudeBox: look,
      codexScreen: subscription.provider == .codex ? CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: nil) : nil)
    return signals.machine.injectionVerdict(for: kind, now: Clock.at(now), context: context).holds
  }

  /// ⟲ The reading at a key: every captured `/side` box, empty or with a draft, and nothing else: main at any width, a V2 sub-agent, a hidden cursor, no screen.
  func testTheSideBoxReading() throws {
    let names = CodexNarrowPaneTests.widths.map { "side-\($0)" } + ["side-open-120", "side-draft-120", "side-draft-40", "side-draft-65"]
    for name in names {
      XCTAssertTrue(CodexOverlayLook(on: try CodexScreenFixture.screen(name, in: CodexNarrowPaneTests.path)).isOnSideBox, name)
    }
    for name in ["long-main-labeled-idle-65", "long-main-labeled-idle-120", "sub-v2-65", "sub-v2-idle-40", "main-65"] {
      XCTAssertFalse(CodexOverlayLook(on: try CodexScreenFixture.screen(name, in: CodexNarrowPaneTests.path)).isOnSideBox, name)
    }
    XCTAssertFalse(CodexOverlayLook(on: try idle()).isOnSideBox)
    XCTAssertFalse(CodexOverlayLook(on: nil).isOnSideBox)
    let shown = try side()
    let hidden = PaneScreen(
      rows: shown.rows, cursorRow: shown.cursorRow, cursorColumn: shown.cursorColumn, isCursorVisible: false, isAlternateScreen: true, isRedrawing: false)
    XCTAssertFalse(CodexOverlayLook(on: hidden).isOnSideBox)
  }

  /// ⟲ The miss: ^c on a `/side` box held "you are typing" over an empty box. Main's idle box, standing the settle, lapses it for the two kinds, at each captured width.
  func testAKeyOnASideBoxLapsesOnTheIdleBox() throws {
    XCTAssertEqual(try holdsAfterKeys([(try side(), 10)], shown: try idle()), [])
    XCTAssertEqual(try holdsAfterKeys([(try side(), 10)], shown: try idle(), kind: .handoffRequest), [])
    for width in CodexNarrowPaneTests.widths {
      let narrow = try CodexScreenFixture.screen("side-\(width)", in: CodexNarrowPaneTests.path)
      XCTAssertEqual(try holdsAfterKeys([(narrow, 10)], shown: try idle()), [], "\(width)")
    }
    for kind in [WriteKind.continuePrompt, .limitContinue] {
      XCTAssertTrue(try holdsAfterKeys([(try side(), 10)], shown: try idle(), kind: kind).contains(.userTyping), "\(kind)")
    }
  }

  /// ⟲ Mutant "a main key lapses" (review F1): Shift-Tab to Plan mode on main's idle box. The box looks the same, and a message would start a turn in the mode the owner was preparing. It
  /// holds until the next prompt, however long the box stands. Deliver Now still skips it.
  func testAKeyOnMainKeepsItsHold() throws {
    for now in [20.0, 10_000] {
      XCTAssertTrue(try holdsAfterKeys([(try idle(), 10)], shown: try idle(), now: now).contains(.userTyping), "\(now)")
      XCTAssertTrue(try holdsAfterKeys([(try idle(), 10)], shown: try idle(), kind: .handoffRequest, now: now).contains(.userTyping), "\(now)")
    }
    XCTAssertFalse(try holdsAfterKeys([(try idle(), 10)], shown: try idle(), kind: .deliverNow).contains(.userTyping))
    XCTAssertTrue(try holdsAfterKeys([(nil, 10)], shown: try idle()).contains(.userTyping), "a key with no screen read")
  }

  /// ⟲ Mutant "the V1-look row after a key reads with no hold" (review F1, F3 of the narrow doc): a key that switched to a view with main's words on a cut row, in a session whose records
  /// name no second thread. The screen reads as main. The key is the last guard, and it stands.
  func testAKeyThatMayHaveSwitchedToAMainLookingViewHolds() throws {
    let base = try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx9-subagent-screens.txt")["v1-subagent-idle"])
    let cut = base.replacing([base.rows.count - 2: "  GPT-5.5 medium · /private/tmp/corc-cx/m3t/re…"])
    XCTAssertEqual(CodexScreenReader.read(cut, hasHadSubAgent: false, threadName: nil), .mainConversation, "the fixture's point")
    for now in [20.0, 10_000] {
      XCTAssertTrue(try holdsAfterKeys([(try idle(), 10)], shown: cut, now: now).contains(.userTyping), "\(now)")
    }
  }

  /// ⟲ Any key on anything else stands, in either order, beside a key on a side box.
  func testASideKeyAndAMainKeyTogetherHold() throws {
    XCTAssertTrue(try holdsAfterKeys([(try idle(), 9), (try side(), 10)], shown: try idle()).contains(.userTyping))
    XCTAssertTrue(try holdsAfterKeys([(try side(), 9), (try idle(), 10)], shown: try idle()).contains(.userTyping))
  }

  /// ⟲ A key on a side box keeps it on anything but the idle main box: the side still open at each width, a Working row, a picker, output since, a box that hasn't stood the settle.
  func testASideKeyHoldsOnAnythingElse() throws {
    let key = [(on: Optional(try side()), at: 10.0)]
    XCTAssertTrue(try holdsAfterKeys(key, shown: try side()).contains(.userTyping))
    for width in CodexNarrowPaneTests.widths.filter({ $0 != 100 }) {
      let narrow = try CodexScreenFixture.screen("side-\(width)", in: CodexNarrowPaneTests.path)
      XCTAssertTrue(try holdsAfterKeys(key, shown: narrow).contains(.userTyping), "\(width)")
    }
    let screen = try idle()
    XCTAssertTrue(try holdsAfterKeys(key, shown: screen.replacing([screen.cursorRow - 2: "• Working (3s • esc to interrupt)"])).contains(.userTyping))
    let picker = PaneScreen(
      rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: false, isAlternateScreen: true, isRedrawing: false)
    XCTAssertTrue(try holdsAfterKeys(key, shown: picker).contains(.userTyping))
    XCTAssertTrue(try holdsAfterKeys(key, shown: screen, lastOutput: 18).contains(.userTyping), "output inside the settle")
    XCTAssertTrue(try holdsAfterKeys([(try side(), 18)], shown: screen, lastOutput: 10).contains(.userTyping), "the key inside the settle")
  }

  /// ⟲ Claude's rule does not change, whatever a look says.
  func testAKeyOnClaudeKeepsItsHold() throws {
    XCTAssertTrue(try holdsAfterKeys([(try side(), 10)], shown: try idle(), subscription: .claudePersonal).contains(.userTyping))
  }

  /// ⟲ The sequence: an Enter still in its window keeps "typing", even for the handoff request, whose settle is shorter than that window: its prompt may yet come.
  func testAnEnterInItsWindowKeepsTyping() throws {
    let found = try holds(try idle(), kind: .handoffRequest, enterAt: 18.5, lastOutput: 10, now: 20)
    XCTAssertTrue(found.contains(.userTyping), "\(found)")
  }

  /// ⟲ C4: a separate-window editor (`Save and close external editor to continue.`): main's idle frame, paste mode off. One rule holds it, and it is that one.
  func testTheExternalEditorHoldsOnPasteModeOff() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"), launchedAt: Clock.at(0),
        launchVersion: "0.164.0", expectsStatusLine: false))
    let base = try idle()
    let screen = base.replacing([base.rows.count - 1: "  Save and close external editor to continue."])
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004lx".utf8), at: Clock.at(1))
    let look = ClaudeBoxLook(codexOn: screen, hasHadSubAgent: false, threadName: nil, at: Clock.at(20))
    XCTAssertEqual(look.box, .empty, "the frame reads as main's idle box")
    let context = VerdictContext(
      writeGate: .allowed, terminal: terminal, claudeBox: look, codexScreen: CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: nil))
    XCTAssertEqual(signals.machine.injectionVerdict(for: .message, now: Clock.at(20), context: context).holds, [.pasteModeOff])
  }

  /// ⟲ The live run's whole path: a pane with a finished turn, ^c on the `/side` box. Held on the side's box with no byte, delivered on the idle box. Shift-Tab on main: held on that same box.
  func testAMessageGoesInAfterAKeyOnTheSideBoxAndNotAfterOneOnMain() async throws {
    for (keyOn, delivers) in [(try side(), true), (try idle(), false)] {
      let pane = try FakeCodexPane()
      await pane.start()
      try await pane.ownerTurn()
      await pane.advance(5)
      _ = await pane.drain()
      await pane.otherKey(on: keyOn)
      await pane.advance(5)
      let lookAt = await pane.now
      let sideBox = ClaudeBoxLook(codexOn: try side(), hasHadSubAgent: false, threadName: nil, at: lookAt)
      await pane.set { $0.boxLook = sideBox }
      let runner = await pane.runner()
      let held = await runner.run(try messageWrite(id: "1a2b3c4d5e6f7a8b"), into: pane, writeAhead: UnseenEnterWriteAhead())
      XCTAssertEqual(held, .notWritten(InjectionHold.userTyping.text))
      let idleBox = ClaudeBoxLook(codexOn: try idle(), hasHadSubAgent: false, threadName: nil, at: lookAt)
      await pane.set { $0.boxLook = idleBox }
      let next = await runner.run(try messageWrite(id: "2a2b3c4d5e6f7a8b"), into: pane, writeAhead: UnseenEnterWriteAhead())
      if delivers {
        guard case .recorded = next else { return XCTFail("\(next)") }
      } else {
        XCTAssertEqual(next, .notWritten(InjectionHold.userTyping.text))
      }
    }
  }

  /// ⟲ The whole path on the fake Codex, as the on-screen run saw it: the Enter at the dialog, then a message. On the `/side` box it holds in its own words, with no byte. On the
  /// idle box it goes in with its Enter. The next turn's records then clear the Enter for good.
  func testTheMessageGoesInOnceTheBoxStands() async throws {
    let pane = try FakeCodexPane()
    await pane.start()
    await pane.enterWithNoPrompt()
    await pane.advance(10)
    let lookAt = await pane.now
    let sideBox = ClaudeBoxLook(codexOn: try side(), hasHadSubAgent: false, threadName: nil, at: lookAt)
    await pane.set { $0.boxLook = sideBox }
    let runner = await pane.runner()
    let held = await runner.run(try messageWrite(id: "1a2b3c4d5e6f7a8b"), into: pane, writeAhead: UnseenEnterWriteAhead())
    guard case .notWritten = held else { return XCTFail("\(held)") }
    let none = await pane.writes
    XCTAssertFalse(none.contains(Data([0x0D])))
    let idleBox = ClaudeBoxLook(codexOn: try idle(), hasHadSubAgent: false, threadName: nil, at: lookAt)
    await pane.set { $0.boxLook = idleBox }
    let sent = await runner.run(try messageWrite(id: "2a2b3c4d5e6f7a8b"), into: pane, writeAhead: UnseenEnterWriteAhead())
    guard case .recorded = sent else { return XCTFail("\(sent)") }
    let writes = await pane.writes
    XCTAssertTrue(writes.contains(Data([0x0D])))
  }
}

private struct UnseenEnterWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
