import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX7 (#86; Chase, 2026-10-15, for Claude: "Yes, same rule"; providers are interchangeable): a message from another agent and the rotation's
/// handoff request may stand on a look at an empty Codex input box, so a fresh Codex pane can take its first message. Rule 2 is the trust
/// guard there: an Enter at the trust dialog trusts the folder. So only a positive read of the captured idle main box counts.
final class CodexEmptyBoxTests: XCTestCase {
  private static let fixtures = [
    "codex/cx1-0164-screens.txt", "codex/cx3-0164-overlay-screens.txt", "codex/cx5-0164-limit-screens.txt",
    CodexScreenFixture.path, CodexScreenFixture.effortAnimationPath,
  ]

  private func screens() throws -> [String: PaneScreen] {
    var all: [String: PaneScreen] = [:]
    for path in Self.fixtures {
      for (name, screen) in try CodexScreenFixture.screens(in: path) { all["\(path.dropFirst(6).prefix(4))/\(name)"] = screen }
    }
    return all
  }

  /// `folder`: the capture's own, as its rollouts name it (round E: a goal's row cut in its folder stands on it).
  private func isIdle(_ screen: PaneScreen?, folder: String? = nil) -> Bool {
    CodexScreenReader.showsIdleMainBox(screen, hasHadSubAgent: false, threadName: nil, folder: folder)
  }

  /// The captured screens that read as the idle main box, each read by eye. Exact: a new capture, or a loosened read, shows up here.
  /// The look stands in for a first turn only, so a limit screen's or an effort frame's box here is held by its own rule. This read says no second thread: a row cut with
  /// main's words on the box counts (#87), so `s-main-*`, `main-*-columns` and `v1-ultra-done-58` show up here, and with their true `hasHadSubAgent` they hold.
  private static let idleScreens: Set<String> = [
    "cx1-/a-A-ready",
    "cx1-/s-main-40",
    "cx1-/s-main-80",
    "cx10/v1-ultra-done-58",
    "cx5-/w-weekly-30x40",
    "cx5-/w-weekly-40x40",
    "cx9-/main-40-columns",
    "cx9-/main-60-columns",
    "cx1-/f-O4-elicit-after-enter",
    "cx1-/g-G1-goal-footer",
    "cx1-/o-O3-mcptool-after-key",
    "cx1-/r-pane-c-recap",
    "cx1-/s-main-back",
    "cx1-/s-main-labeled-idle",
    "cx1-/s-main-one-conversation-idle",
    "cx1-/t-first-plain",
    "cx10/v1-main-120",
    "cx10/v1-ultra-fade-in-58",
    "cx10/v1-ultra-scroll-out-start-58",
    "cx3-/f-bool-after-enter",
    "cx3-/f-enum-after-enter",
    "cx3-/f-text-after-esc1",
    "cx3-/f-text-after-esc2",
    "cx3-/f-text-after-esc2-settled",
    "cx3-/f-two-after-enter",
    "cx3-/m-after-tab-turn",
    "cx3-/m-exec-after-enter",
    "cx3-/m-sub-mcp-after",
    "cx3-/n-form-pasted-after-tab",
    "cx3-/n-form-pasted-sent",
    "cx3-/u-after-a",
    "cx3-/u-main-idle",
    "cx3-/u-sub-exec-after",
    "cx3-/u-sub-patch-after",
    "cx3-/x-exec-after-esc",
    "cx3-/x-execlong-after-enter",
    "cx3-/x-mcp-after-enter",
    "cx3-/x-patch-after-enter",
    "cx5-/g-goal-limit",
    "cx5-/g-goal-past-reset",
    "cx5-/gp-goal-at-limit",
    // #86: a goal at its limit with the row cut in its own folder, the note after it (round E: on the capture's folder).
    "cx5-/gp-goal-at-limit-60",
    "cx5-/gp-goal-at-limit-80",
    "cx5-/gp-goal-paused",
    "cx5-/gp-goal-paused-80",
    "cx5-/gp-pasted-goal",
    "cx5-/gp-pasted-goal-erased",
    "cx5-/gp-pasted-goal-resume",
    "cx5-/gp-pasted-whole-erased",
    "cx5-/gp-paused-resumed",
    "cx5-/gp-typed-erased",
    "cx5-/gr-goal-due",
    "cx5-/gr-goal-pasted-at-once",
    "cx5-/gr-goal-second-limit",
    "cx5-/o-overlay-esc",
    "cx5-/o-overlay-later",
    "cx5-/o-overlay-limit",
    "cx9-/main-80-columns",
    "cx9-/main-after-previous-agent-key",
    "cx9-/main-esc-hint",
    "cx9-/main-labeled-idle",
    "cx9-/main-one-conversation-idle",
    "cx9-/main-shortcuts",
    "cx9-/titled-main-labeled",
    "cx9-/titled-v1-main-labeled",
    "cx9-/v1-main-after-previous-agent-key",
    "cx9-/v1-main-labeled-idle",
    "cx9-/v1-main-one-conversation-idle",
  ]

  /// ⟲ Run over every captured screen: only these read as the idle main box.
  func testOnlyTheCapturedIdleBoxesReadAsIdle() throws {
    let all = try screens()
    XCTAssertGreaterThan(all.count, 100)
    let idle = Set(all.filter { isIdle($0.value, folder: $0.key.hasPrefix("cx5-/") ? "/private/tmp/corc-cx/cx5/repo" : nil) }.keys)
    XCTAssertEqual(idle.sorted(), Self.idleScreens.sorted())
  }

  /// ⟲ The mutant that matters most: the trust dialog, every picker, an overlay, a popup, a sub-agent's view, a running turn and a box
  /// holding text never read as idle.
  func testTheTrustDialogAndEveryOtherScreenNeverReadAsIdle() throws {
    let screens = try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")
    let names = [
      "t-first-repo", "e-model-picker", "e-effort-picker", "e-resume-picker", "s-picker-open", "s-main-slash-popup", "s-subagent-view",
      "o-O1-exec-overlay", "a-T2-streaming", "a-T1-write-1a",
    ]
    for name in names {
      let screen = try XCTUnwrap(screens[name], name)
      XCTAssertFalse(isIdle(screen), name)
      XCTAssertEqual(ClaudeBoxLook(codexOn: screen, hasHadSubAgent: false, threadName: nil, at: Clock.at(1)).box, .notSeen, name)
    }
    XCTAssertFalse(isIdle(nil), "no view")
  }

  /// ⟲ The older capture's dialogs, which hold no cursor: the trust dialog, the update dialog and the hooks screen never read as idle, wherever
  /// the cursor is. An Enter at the update dialog runs the update.
  func testTheCapturedUpdateAndTrustDialogsNeverReadAsIdle() throws {
    for title in ["Trust dialog", "Hooks need review", "Update dialog"] {
      let rows = try C0bFixture.screen(title).components(separatedBy: "\n")
      XCTAssertGreaterThan(rows.count, 5, title)
      for row in rows.indices {
        for column in [0, 2] {
          let screen = PaneScreen(
            rows: rows, cursorRow: row, cursorColumn: column, isCursorVisible: true, isAlternateScreen: true, isRedrawing: false)
          XCTAssertFalse(isIdle(screen), "\(title), cursor at \(row), \(column)")
        }
      }
    }
  }

  /// ⟲ The box as captured, then each thing that must break the read: the cursor off the prompt, hidden, the main screen, a redraw.
  func testEachPartOfTheShapeCounts() throws {
    let screens = try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")
    let idle = try XCTUnwrap(screens["a-A-ready"])
    XCTAssertTrue(isIdle(idle))
    func changed(_ make: (inout PaneScreenParts) -> Void) -> PaneScreen {
      var parts = PaneScreenParts(idle)
      make(&parts)
      return parts.screen
    }
    XCTAssertFalse(isIdle(changed { $0.cursorColumn += 1 }), "the caret moved")
    XCTAssertFalse(isIdle(changed { $0.isCursorVisible = false }), "the caret hidden")
    XCTAssertFalse(isIdle(changed { $0.isAlternateScreen = false }), "not the full screen")
    XCTAssertFalse(isIdle(changed { $0.isRedrawing = true }), "mid-frame")
    XCTAssertFalse(isIdle(changed { $0.rows[$0.cursorRow] += "x" }), "text after the words")
    XCTAssertFalse(isIdle(changed { $0.rows[$0.cursorRow] = "› Ask Codex" }), "other words")
  }

  // MARK: The verdict

  /// A terminal with paste mode on, whose last output came at `seconds`.
  private static func terminal(at seconds: TimeInterval) -> TerminalModeTracker {
    TerminalModeTracker().feeding(Data("\u{1B}[?2004hx".utf8), at: Clock.at(seconds))
  }

  private func verdict(
    _ kind: WriteKind, box: ScreenEcho.Before, quietFor: TimeInterval = 10, lookAt: TimeInterval = 20, now: TimeInterval = 20.05
  ) -> [InjectionHold] {
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    let terminal = Self.terminal(at: now - quietFor)
    let context = VerdictContext(
      writeGate: .allowed, terminal: terminal, claudeBox: ClaudeBoxLook(box: box, at: Clock.at(lookAt)), codexScreen: .mainConversation)
    return machine.injectionVerdict(for: kind, now: Clock.at(now), context: context).holds
  }

  /// ⟲ A fresh Codex pane: the look answers rule 2 for the two kinds of the rule. A message waits for the box to stand 3 s; the handoff
  /// request, for none.
  func testALookAnswersAFreshPanesFirstTurnHoldForTheTwoKinds() {
    XCTAssertEqual(verdict(.message, box: .empty), [])
    XCTAssertEqual(verdict(.handoffRequest, box: .empty), [])
    XCTAssertEqual(verdict(.message, box: .empty, quietFor: 2.5, lookAt: 20), [.firstTurnPending], "the box only just drew")
    XCTAssertEqual(verdict(.handoffRequest, box: .empty, quietFor: 2.5), [])
  }

  /// ⟲ #86 F7: a running turn's row keeps the box from reading as idle under any header, not only "Working".
  func testARunningTurnsRowCountsUnderAnyHeader() throws {
    let idle = try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")["a-A-ready"])
    XCTAssertTrue(isIdle(idle))
    let row = idle.cursorRow - 2
    for text in ["• Working (3s • esc to interrupt)", "◦ Thinking (0s • esc to interrupt)", "• Reviewing the diff (12s • esc to interrupt)", "  esc to interrupt"] {
      XCTAssertFalse(isIdle(idle.replacing([row: text])), text)
    }
    XCTAssertTrue(isIdle(idle.replacing([row: "• Working on it"])))
    // Review-m3 F5: only its elapsed time shows, with the hint hidden, another key, or a long header cut before the hint.
    for text in [
      "• Working (3s)", "• Working (3s • ctrl + x to interrupt)", "◦ Working (1m 03s)", "• Working (1h 02m 03s • ctrl + x to interrupt)",
      "• Investigating why the checkout flow drops discounts (12s • esc to…", "• Working (3s…",
    ] {
      XCTAssertFalse(isIdle(idle.replacing([row: text])), text)
    }
    XCTAssertTrue(isIdle(idle.replacing([row: "• Ran the suite (see above)"])))
    XCTAssertTrue(isIdle(idle.replacing([row: "Took (3s) in plain words"])))
  }

  /// ⟲ Not Continue, Deliver Now or the limit's continue: as for Claude, they keep the first-turn hold.
  func testTheOtherKindsKeepTheHold() {
    for kind in [WriteKind.continuePrompt, .deliverNow, .limitContinue] {
      XCTAssertTrue(verdict(kind, box: .empty).contains(.firstTurnPending), "\(kind)")
    }
  }

  /// ⟲ A look that isn't empty answers nothing, for any kind.
  func testALookThatIsNotEmptyHolds() {
    for kind in WriteKind.allCases {
      XCTAssertTrue(verdict(kind, box: .notSeen).contains(.firstTurnPending), "\(kind)")
    }
  }

  /// ⟲ An owner's key since the look isn't erased by it, and a Claude pane still reads `ready`'s rule alone.
  func testAClaudePanesFreshStartIsUnchanged() {
    let machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    let terminal = Self.terminal(at: 1)
    let context = VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: ClaudeBoxLook(box: .empty, at: Clock.at(20)))
    XCTAssertTrue(machine.injectionVerdict(for: .message, now: Clock.at(20.05), context: context).holds.contains(.firstTurnPending))
  }

  // MARK: The whole sequence

  private func run(_ write: AutomationWrite, _ pane: FakeCodexPane) async -> AutomationWriteOutcome {
    await pane.runner().run(write, into: pane, writeAhead: BoxWriteAhead())
  }

  /// ⟲ At the trust dialog, the look at the real captured screen says no: every kind holds, not one byte.
  func testAFreshPaneAtTheTrustDialogGetsNoByteWithTheLookOn() async throws {
    let trust = try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")["t-first-repo"])
    for kind in WriteKind.withNoLimitStanding {
      let pane = try FakeCodexPane()
      try await pane.startAtTrustDialog()
      await pane.advance(60)
      await pane.set {
        $0.boxLook = ClaudeBoxLook(codexOn: trust, hasHadSubAgent: false, threadName: nil, at: Clock.at(59))
        $0.readsItsOwnGate = true
      }
      let outcome = await run(try lineWrite(kind: kind), pane)
      XCTAssertEqual(outcome, .notWritten(InjectionHold.firstTurnPending.text), "\(kind)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind)")
    }
  }

  /// ⟲ The whole of CX6's one write and this look. A fresh pane takes its first message from the look. The second holds until the turn
  /// proves the contract, with words that say what is missing. The turn's own records clear it.
  func testTheFreshPaneSequence() async throws {
    let idle = try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")["a-A-ready"])
    let pane = try FakeCodexPane()
    await pane.start()
    await pane.advance(10)
    let lookAt = await pane.now
    await pane.set {
      $0.boxLook = ClaudeBoxLook(codexOn: idle, hasHadSubAgent: false, threadName: nil, at: lookAt)
      $0.readsItsOwnGate = true
    }
    let first = await run(try messageWrite(id: "1a2b3c4d5e6f7a8b"), pane)
    guard case .recorded = first else { return XCTFail("\(first)") }
    let writes = await pane.writes
    XCTAssertTrue(writes.contains(Data([0x0D])), "the first message got its Enter")
    // The turn it started runs; nothing is typed into it.
    await pane.advance(5)
    let during = await run(try messageWrite(id: "2a2b3c4d5e6f7a8b"), pane)
    guard case .notWritten = during else { return XCTFail("\(during)") }
    // The turn ended without proof of a token count: the second write still holds, and says what is missing.
    try await pane.finishTurn(reply: "done")
    await pane.advance(5)
    let unproven = await run(try messageWrite(id: "3a2b3c4d5e6f7a8b"), pane)
    XCTAssertEqual(unproven, .notWritten(InjectionHold.writesPaused(.selfCheckWaiting(.codex, waitingFor: ["a Codex token count"])).text))
    // The next turn proves it: the owner's own, with its count.
    try await pane.type("go on")
    try await pane.enter()
    try await pane.tokenCount()
    try await pane.finishTurn(reply: "done")
    await pane.advance(5)
    let proven = await run(try messageWrite(id: "4a2b3c4d5e6f7a8b"), pane)
    guard case .recorded = proven else { return XCTFail("\(proven)") }
  }
}

private struct BoxWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}

/// A captured screen's parts, to change one.
private struct PaneScreenParts {
  var rows: [String]
  var isAlternateScreen: Bool
  var isCursorVisible: Bool
  var isRedrawing: Bool
  var cursorRow: Int
  var cursorColumn: Int

  init(_ screen: PaneScreen) {
    rows = screen.rows
    isAlternateScreen = screen.isAlternateScreen
    isCursorVisible = screen.isCursorVisible
    isRedrawing = screen.isRedrawing
    cursorRow = screen.cursorRow
    cursorColumn = screen.cursorColumn
  }

  var screen: PaneScreen {
    PaneScreen(
      rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn, isCursorVisible: isCursorVisible, isAlternateScreen: isAlternateScreen,
      isRedrawing: isRedrawing)
  }
}
