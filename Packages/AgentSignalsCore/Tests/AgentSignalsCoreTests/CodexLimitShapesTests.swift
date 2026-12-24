import Foundation
import XCTest
@testable import AgentSignalsCore

/// CX5, D4: only a captured shape reads as a limit screen. `cx5-0164-limit-screens.txt` is lane-cx5's zero-spend capture: the real TUI against a local 429, so
/// stand-in evidence. A real hit is OWED-LIVE: its file from `CodexLimitRecorder` goes in as a fixture, in this same form. The lists are exact.
final class CodexLimitShapesTests: XCTestCase {
  static let path = "codex/cx5-0164-limit-screens.txt"

  /// Every screen of the capture, by what it must read.
  private static let idleBox: Set<String> = [
    "w-weekly-120", "w-weekly-80x40", "w-weekly-60x40", "w-weekly-40x40", "w-weekly-30x40", "w-weekly-120x24", "w-weekly-80x24", "w-weekly-80x14", "w-weekly-back-120",
    "r-fresh-80x24", "t-wait-limit", "t-wait-draft-erased", "t-wait-picker-gone", "c-continue-limit", "c-continue-due", "c-continue-second-limit", "o-overlay-limit",
    "o-overlay-esc", "o-overlay-later",
  ]
  private static let boxWithText: Set<String> = ["t-wait-draft", "c-continue-pasted"]
  /// A goal at its limit (r05, r08, r09): the goal's note in its place. The empty box, and the box holding Corc's `/goal resume`.
  private static let goalIdleBox: Set<String> = [
    "g-goal-limit", "g-goal-past-reset", "gr-goal-due", "gr-goal-pasted-at-once", "gr-goal-second-limit", "gp-goal-at-limit", "gp-goal-at-limit-80", "gp-goal-at-limit-60", "gp-goal-at-limit-40",
    "gp-typed-erased", "gp-pasted-goal", "gp-pasted-goal-erased", "gp-pasted-goal-resume", "gp-pasted-whole-erased", "gp-paused-resumed",
  ]
  private static let goalBoxWithText: Set<String> = ["gr-goal-pasted", "gr-goal-after-enter-at-once", "gp-typed-goal-resume"]
  private static let noLimit: Set<String> = [
    // Before the limit, and after the resumed turn.
    "w-before-120", "c-continue-after",
    // A short pane where the limit's first row is off the screen: fail closed.
    "w-weekly-60x10",
    // Esc: `esc again to edit previous message`, so the next Esc picks a message.
    "t-wait-after-esc",
    // A picker, an overlay: the cursor hides. /status: a block under the limit.
    "t-wait-picker", "o-overlay-exec", "t-wait-status",
    // A goal whose last block isn't the limit: a typed "continue" ran, and left the goal paused.
    "g-goal-after-continue",
    // A pane so narrow Codex cuts the goal's note.
    "gp-goal-at-limit-30",
    // Codex's slash popup over the box: an Enter would take its row.
    "gp-typed-slash", "gp-typed-goal",
    // A goal the owner paused: its note isn't the limit's, whatever the screen above it shows. Corc never touches it.
    "gp-goal-paused", "gp-goal-paused-80", "gp-paused-pasted",
  ]

  /// CX1's stand-in capture: its limit screens read too.
  private static let cx1Limit: Set<String> = ["l-L1-limit", "l-L1-after-reset"]

  private func screen(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: Self.path)
  }

  /// A goal the owner paused (N10): no limit to type past, and no one to ask. In `noLimit`: `resume` is nil.
  private static let goalPausedByOwner: Set<String> = ["gp-goal-paused", "gp-goal-paused-80", "gp-paused-pasted"]

  /// ⟲ Every screen of the capture reads as the lists say, and the lists name them all.
  func testEveryCapturedScreenReadsAsItsList() throws {
    let screens = try CodexScreenFixture.screens(in: Self.path)
    XCTAssertEqual(
      Set(screens.keys), Self.idleBox.union(Self.boxWithText).union(Self.goalIdleBox).union(Self.goalBoxWithText).union(Self.noLimit), "a new capture needs a row here")
    for (name, shown) in screens {
      let expected: CodexLimitScreenReading =
        Self.goalPausedByOwner.contains(name)
        ? .goalPausedByOwner
        : Self.idleBox.contains(name)
        ? .limitShown(isBoxIdle: true)
        : Self.boxWithText.contains(name)
          ? .limitShown(isBoxIdle: false)
          : Self.goalIdleBox.contains(name) ? .goalLimitShown(isBoxIdle: true) : Self.goalBoxWithText.contains(name) ? .goalLimitShown(isBoxIdle: false) : .notCaptured
      XCTAssertEqual(CodexLimitShapes.read(shown), expected, name)
    }
  }

  /// ⟲ D4's sweep: no other screen of any capture reads as a limit: turns, goals, sub-agents, pickers, animation frames, overlays, trust, notices, recap, paste.
  func testNoOtherCapturedScreenReadsAsALimit() throws {
    var swept = 0
    for path in [Cx1Fixture.screensPath, CodexApprovalShapesTests.cx3Path, CodexScreenFixture.path, CodexScreenFixture.effortAnimationPath] {
      for (name, shown) in try CodexScreenFixture.screens(in: path) {
        swept += 1
        let isLimit = path == Cx1Fixture.screensPath && Self.cx1Limit.contains(name)
        XCTAssertEqual(CodexLimitShapes.read(shown), isLimit ? .limitShown(isBoxIdle: true) : .notCaptured, "\(path) \(name)")
      }
    }
    XCTAssertGreaterThan(swept, 150, "the captures were not found")
  }

  /// ⟲ D4: the shapes say where they came from. Today: the stand-in alone. When a real hit's capture goes in, this list moves with it.
  func testTheShapesAreStandInEvidenceUntilARealHit() {
    XCTAssertEqual(CodexLimitShapes.captures.map(\.version), ["0.164.0"])
    XCTAssertEqual(CodexLimitShapes.captures.map(\.source), [.standIn])
  }

  /// No screen, or one that isn't a whole frame on the alternate screen with the cursor showing: never a limit.
  func testAScreenThatCantBeReadIsNoLimit() throws {
    let shown = try screen("c-continue-due")
    XCTAssertEqual(CodexLimitShapes.read(shown), .limitShown(isBoxIdle: true))
    XCTAssertEqual(CodexLimitShapes.read(nil), .notCaptured)
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, isAlternate: false)), .notCaptured)
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, isRedrawing: true)), .notCaptured)
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, isCursorVisible: false)), .notCaptured)
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, cursorRow: 2)), .notCaptured, "the cursor isn't in the box")
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, cursorRow: 99)), .notCaptured)
  }

  // MARK: D8, what a real account can show: text from the source, none of it seen live

  private let bottom = "› Ask Codex to do anything"

  /// The capture with `rows` in place of its usage row, right above the box's empty row.
  private func withRowsOverTheBox(_ rows: [String], cursorHidden: Bool = false) throws -> PaneScreen {
    let shown = try screen("c-continue-due")
    let prompt = try XCTUnwrap(shown.rows.firstIndex(of: bottom))
    var next = shown.rows
    let start = prompt - 1 - rows.count
    next.replaceSubrange(start..<(prompt - 1), with: rows)
    return changed(shown, rows: next, isCursorVisible: !cursorHidden)
  }

  /// ⟲ D8: Codex's `luna_reserve` picker: "Choose an option below to continue", its purchase choices under Enter (`backend_banners.rs:425`). It covers the box, so the cursor hides,
  /// and Enter would pick the first: no limit screen.
  func testTheReservePickerIsNoLimitScreen() throws {
    let shown = try screen("t-wait-picker")
    var rows = shown.rows
    rows[27] = "  Usage limit reached"
    rows[28] = "  Your included usage is exhausted. Choose an option below to continue."
    rows[30] = "› 1. Reset usage"
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured)
  }

  /// ⟲ D8: an inline backend banner over the box, with its keys (`actionable_banner.rs`): the composer still has the cursor, so nothing but these rows tells it from a normal idle box.
  func testABackendBannerOverTheBoxIsNoLimitScreen() throws {
    for rows in [
      ["  Usage limit reached", "  Your included usage is exhausted.", "", "  1. Add credits  esc to dismiss"],
      ["  Luna Reserve is on", "  Continue with Luna Reserve"],
    ] {
      XCTAssertEqual(CodexLimitShapes.read(try withRowsOverTheBox(rows)), .notCaptured, "\(rows)")
    }
  }

  /// ⟲ D8: queued input over the box: while `rate_limit_recovery_pending` holds, Enter queues the words and Codex sends them itself later, on whichever model it then has.
  func testQueuedInputOverTheBoxIsNoLimitScreen() throws {
    XCTAssertEqual(CodexLimitShapes.read(try withRowsOverTheBox(["• Queued follow-up messages", "  ↳ carry on"])), .notCaptured)
  }

  /// ⟲ D8: "Automatically switched to Luna Reserve … due to usage limits." under the limit (`backend_banner_fallback.rs:103`): the last block isn't the limit's.
  func testAnAutomaticSwitchUnderTheLimitIsNoLimitScreen() throws {
    let shown = try screen("c-continue-due")
    var rows = shown.rows
    let limitEnd = try XCTUnwrap(rows.lastIndex { $0.hasPrefix("usage to purchase more credits") })
    rows[limitEnd + 2] = "• Automatically switched to Luna Reserve low due to usage limits."
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured)
  }

  /// ⟲ A model's own limit: "You've hit your usage limit for GPT-6-Luna. Switch to another model now" (`error.rs:734`): another remedy, no capture.
  func testAModelsOwnLimitIsNoLimitScreen() throws {
    let shown = try screen("c-continue-due")
    var rows = shown.rows
    let start = try XCTUnwrap(rows.lastIndex { $0.hasPrefix("■ ") })
    rows[start] = "■ You’ve hit your usage limit for GPT-6-Luna. Switch to another model now, or try again at 11:01 AM."
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured)
  }

  /// ⟲ Another usage row than the captured ones: another state, no capture.
  func testAnotherUsageRowIsNoLimitScreen() throws {
    let padded = String(repeating: " ", count: 80)
    for row in ["⚠ weekly limit: only 3% left · /status", "⚠ 5h limit: 0% left", "⚠ daily limit: only <1% left · /status", "⚠ Something else"] {
      XCTAssertEqual(CodexLimitShapes.read(try withRowsOverTheBox([padded + row])), .notCaptured, row)
    }
    // The captured ones, so this isn't passing for another reason.
    for row in ["⚠ weekly limit: only <1% left · /status", "⚠ 5h limit: only <1% left · resets at 1:15 AM · /status", "⚠ weekly limit: only <1% left", "⚠ weekly <1% left"] {
      XCTAssertEqual(CodexLimitShapes.read(try withRowsOverTheBox([padded + row])), .limitShown(isBoxIdle: true), row)
    }
  }

  /// ⟲ A warning in the transcript's own column isn't the usage row: it stands under the limit, so the last block isn't the limit's.
  func testAWarningInTheTranscriptIsNoLimitScreen() throws {
    XCTAssertEqual(CodexLimitShapes.read(try withRowsOverTheBox(["⚠ weekly limit: only <1% left"])), .notCaptured)
  }

  /// ⟲ A row right over the box, with no empty row between: Codex's rest draws one. Queued input sits there.
  func testARowRightOverTheBoxIsNoLimitScreen() throws {
    let shown = try screen("c-continue-due")
    let prompt = try XCTUnwrap(shown.rows.firstIndex(of: bottom))
    var rows = shown.rows
    rows[prompt - 1] = "  ↳ carry on"
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured)
  }

  /// ⟲ Shell-command mode: typed text would run as a command.
  func testAShellPromptIsNoLimitScreen() throws {
    let shown = try screen("c-continue-due")
    let prompt = try XCTUnwrap(shown.rows.firstIndex(of: bottom))
    var rows = shown.rows
    rows[prompt] = "! ls"
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured)
  }

  /// ⟲ Any note at the status row's right: a mode, a state Corc has no capture of. Not the goal's only.
  func testANoteAtTheStatusRowsRightIsNoLimitScreen() throws {
    let shown = try screen("c-continue-due")
    var rows = shown.rows
    rows[rows.count - 2] = "  GPT-6-Luna low · /private/tmp/x                                                     Something new"
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured)
  }

  /// ⟲ The goal's note, however narrow the pane: one column after the row.
  func testAGoalNoteOneColumnAfterTheRowIsNoLimitScreen() throws {
    let shown = try screen("c-continue-due")
    var rows = shown.rows
    rows[rows.count - 2] = "  GPT-6-Luna low · /private/tmp/x Goal hit usage limits (/goal resume)"
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured)
  }

  // MARK: A goal at its limit (Chase, 2026-11-02: "Yes, resume it")

  private static let goalScreen = "g-goal-past-reset"

  /// `shown` with `row` in its status row.
  private func withStatus(_ row: String, on shown: PaneScreen) -> PaneScreen {
    var rows = shown.rows
    rows[rows.count - 2] = row
    return changed(shown, rows: rows)
  }

  /// The captured status row with its note `offset` columns from its place: a negative offset nearer the items.
  private func noteMoved(by offset: Int) -> String {
    let left = "  GPT-6-Luna low · /private/tmp/corc-cx/cx5/repo"
    let gap = 118 - left.count - CodexLimitShapes.goalNote.count + offset
    return left + String(repeating: " ", count: gap) + CodexLimitShapes.goalNote
  }

  /// ⟲ The goal's own shape, from the capture: the note in its place, the box idle. Each screen says what it asks for: the goal's `/goal resume`, a plain limit's line, an unknown screen nothing.
  func testAGoalsLimitIsItsOwnShape() throws {
    let shown = try screen(Self.goalScreen)
    XCTAssertEqual(CodexLimitShapes.read(shown), .goalLimitShown(isBoxIdle: true))
    XCTAssertEqual(CodexLimitShapes.read(shown).resume, .goalResume)
    XCTAssertEqual(CodexLimitShapes.read(try screen("c-continue-due")).resume, .continueLine)
    XCTAssertNil(CodexLimitShapes.read(try screen("gp-goal-paused")).resume)
    XCTAssertEqual(noteMoved(by: 0), shown.rows[shown.rows.count - 2], "the helper's row is the captured row")
  }

  /// ⟲ Only in its captured place: one column left or right of it, the note reads as no limit screen, in any of the ways a row could differ. So does the note cut, changed, or with words after it,
  /// and a goal's note over a sentence that isn't the captured one.
  func testAGoalNoteOffItsPlaceIsNoLimitScreen() throws {
    let shown = try screen(Self.goalScreen)
    XCTAssertEqual(CodexLimitShapes.read(withStatus(noteMoved(by: 0), on: shown)), .goalLimitShown(isBoxIdle: true))
    for offset in [-1, 1, -2, 2, -10] {
      XCTAssertEqual(CodexLimitShapes.read(withStatus(noteMoved(by: offset), on: shown)), .notCaptured, "\(offset) columns off")
    }
    let note = CodexLimitShapes.goalNote
    let padded = "  GPT-6-Luna low · /private/tmp/corc-cx/cx5/repo"
    func row(_ words: String) -> String { padded + String(repeating: " ", count: max(118 - padded.count - words.count, 2)) + words }
    for other in ["Goal hit usage limits", "Goal hit usage limit (/goal resume)", "Goal hit usage limits (/goal resume) ", note + " x", "x " + note, "Goal paused (/goal resume)", "Goal active (/goal pause)", "(/goal resume)"] {
      XCTAssertEqual(
        CodexLimitShapes.read(withStatus(row(other), on: shown)), other == CodexLimitShapes.goalPausedNote ? .goalPausedByOwner : .notCaptured, other)
    }
    // The items: at their inset, and one column of gap only after a cut.
    let onlyOneColumn = String(repeating: "x", count: 118 - 2 - 1 - note.count)
    XCTAssertEqual(CodexLimitShapes.read(withStatus("  \(onlyOneColumn) \(note)", on: shown)), .notCaptured, "one column after items not cut")
    XCTAssertEqual(CodexLimitShapes.read(withStatus("  \(onlyOneColumn.dropLast())… \(note)", on: shown)), .goalLimitShown(isBoxIdle: true), "one column after a cut, as at 80 columns")
    XCTAssertEqual(CodexLimitShapes.read(withStatus(" " + noteMoved(by: 0).dropFirst(2), on: shown)), .notCaptured, "items off their inset")
    for items in ["   GPT-6-Luna low", " GPT-6-Luna low", "GPT-6-Luna low"] {
      XCTAssertEqual(CodexLimitShapes.read(withStatus(items + String(repeating: " ", count: 118 - items.count - note.count) + note, on: shown)), .notCaptured, "items off their inset: \(items)")
    }
    XCTAssertEqual(CodexLimitShapes.read(withStatus(" " + note, on: shown)), .notCaptured, "the note alone, off its place")
    // Items with a note of their own between them and the goal's.
    let two = "  GPT-6-Luna low  Something new"
    XCTAssertEqual(CodexLimitShapes.read(withStatus(two + String(repeating: " ", count: 118 - two.count - note.count) + note, on: shown)), .notCaptured, "another note")
    // The sentence rule is the plain limit's.
    XCTAssertEqual(CodexLimitShapes.read(try replacingTheLimit(in: shown, with: ["■ You’ve hit your usage limit."])), .notCaptured)
  }

  private func viewFacts(columns: Int) -> ViewFacts {
    ViewFacts(
      columns: columns, rows: 40, ptyColumns: columns, ptyRows: 40, topVisibleRow: 0, bufferBase: 0,
      feed: ViewFeed.Snapshot(framesHanded: 1, framesFed: 1, fedBytes: 1, secondsSinceFed: 0, secondsOldestInFlight: 0, fedSequence: nil),
      focus: ViewFacts.Focus(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: false))
  }

  /// ⟲ The place is `rightInset` short of the pane's width, by the view when there is one; with none the hint row's warnings say it, and with neither nothing can place the note.
  func testTheNotesPlaceComesFromThePanesWidth() throws {
    let shown = try screen(Self.goalScreen)
    var rows = shown.rows
    rows[rows.count - 1] = "  ? for shortcuts"
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .notCaptured, "no view, and no warnings to go by")
    var unmarked = rows
    let words = "something else"
    unmarked[rows.count - 1] = "  ? for shortcuts" + String(repeating: " ", count: 119 - 17 - words.count) + words
    XCTAssertEqual(unmarked[rows.count - 1].count, 119, "where the warnings end")
    XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: unmarked)), .notCaptured, "another word at that edge says nothing of the width")
    func viewed(columns: Int) -> PaneScreen {
      PaneScreen(rows: rows, cursorRow: shown.cursorRow, cursorColumn: shown.cursorColumn, isCursorVisible: true, isAlternateScreen: true, view: viewFacts(columns: columns))
    }
    XCTAssertEqual(CodexLimitShapes.read(viewed(columns: 120)), .goalLimitShown(isBoxIdle: true))
    XCTAssertEqual(CodexLimitShapes.read(viewed(columns: 121)), .notCaptured)
    XCTAssertEqual(CodexLimitShapes.read(viewed(columns: 119)), .notCaptured)
  }

  /// ⟲ The guarded Enter's proof: the box holds exactly `/goal resume`, on its row, the caret right after it, on the goal's limit screen. The captured box, then each way it could differ.
  func testOnlyTheExactCommandInTheBoxProvesAGoalResume() throws {
    let pasted = try screen("gr-goal-pasted")
    XCTAssertEqual(pasted.cursorColumn, 14)
    XCTAssertTrue(CodexLimitShapes.holdsGoalResume(pasted))
    XCTAssertTrue(CodexLimitShapes.holdsGoalResume(try screen("gp-typed-goal-resume")))
    for name in ["gr-goal-due", "c-continue-pasted", "t-wait-draft", "gp-paused-pasted", "gp-typed-slash", "gp-typed-goal", "gp-goal-paused"] {
      XCTAssertFalse(CodexLimitShapes.holdsGoalResume(try screen(name)), name)
    }
    let prompt = pasted.cursorRow
    func box(_ text: String, cursor: Int? = nil) -> PaneScreen {
      var rows = pasted.rows
      rows[prompt] = text
      return PaneScreen(
        rows: rows, cursorRow: prompt, cursorColumn: cursor ?? text.count, isCursorVisible: true, isAlternateScreen: true)
    }
    XCTAssertTrue(CodexLimitShapes.holdsGoalResume(box("› /goal resume")))
    XCTAssertTrue(CodexLimitShapes.holdsGoalResume(box("» /goal resume")), "the prompt at ultra effort")
    for text in ["› /goal resume now", "› /goal resum", "› /goal  resume", "› /goal", "› x/goal resume", "! /goal resume", "›/goal resume"] {
      XCTAssertFalse(CodexLimitShapes.holdsGoalResume(box(text)), text)
    }
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(box("› /goal resume", cursor: 8)), "the caret inside it")
    // N9: a row under the command, in the box: it holds more than the command.
    var under = pasted.rows
    under[prompt + 1] = "  more text"
    let more = PaneScreen(rows: under, cursorRow: prompt, cursorColumn: 14, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(CodexLimitShapes.read(more), .goalLimitShown(isBoxIdle: false))
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(more))
    // The command in a plain limit's box, whole, with the caret after it: that screen doesn't ask for it.
    let plain = try screen("c-continue-pasted")
    var plainRows = plain.rows
    plainRows[plain.cursorRow] = "› /goal resume"
    let onPlain = PaneScreen(rows: plainRows, cursorRow: plain.cursorRow, cursorColumn: 14, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(CodexLimitShapes.read(onPlain), .limitShown(isBoxIdle: false))
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(onPlain))
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(box("› /goal resume now", cursor: 14)), "words after the caret")
    // The command on a draft's second row, the caret at its end: the box holds more than the command.
    var second = pasted.rows
    second[prompt - 3] = second[prompt - 2]
    second[prompt - 2] = ""
    second[prompt - 1] = "› first row"
    second[prompt] = "  /goal resume"
    let draft = PaneScreen(rows: second, cursorRow: prompt, cursorColumn: 14, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(CodexLimitShapes.read(draft), .goalLimitShown(isBoxIdle: false))
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(draft))
    // A draft on a second row: the caret isn't on the command's row.
    var two = pasted.rows
    two[prompt - 1] = "› /goal resume"
    two[prompt] = "  and more"
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(PaneScreen(rows: two, cursorRow: prompt, cursorColumn: 12, isCursorVisible: true, isAlternateScreen: true)))
    // A popup over the box, the command whole under it: what would take the Enter isn't the box. Its rows are the capture's.
    let popup = try screen("gp-typed-slash")
    var covered = popup.rows
    covered[popup.cursorRow] = "› /goal resume"
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(PaneScreen(rows: covered, cursorRow: popup.cursorRow, cursorColumn: 14, isCursorVisible: true, isAlternateScreen: true)))
    // Mid-frame, or with the cursor hidden.
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(changed(pasted, isRedrawing: true)))
    XCTAssertFalse(CodexLimitShapes.holdsGoalResume(changed(pasted, isCursorVisible: false)))
  }

  // MARK: F1, the whole block is the sentence, on both shapes

  /// A short transcript, with empty rows between the limit and the usage row; a full screen, at two widths, where the limit sits right on the usage row.
  private static let shapes = ["c-continue-due", "c-continue-second-limit", "w-weekly-80x24"]

  /// Where a row of the bottom pane lands, as far as a screen can show it.
  private enum Place: CaseIterable {
    case rightUnderTheLimit, overTheUsageRow, inPlaceOfTheUsageRow, underTheUsageRow
  }

  /// `shown` with `added` at `place`. The box stays where it is, so the transcript gives up its empty rows and then scrolls, as a full screen does.
  private func adding(_ added: [String], at place: Place, to shown: PaneScreen) throws -> PaneScreen {
    let prompt = try XCTUnwrap(shown.rows.lastIndex(of: bottom))
    let usage = prompt - 2
    XCTAssertTrue(shown.rows[usage].contains("⚠"), "the usage row")
    let limitEnd = try XCTUnwrap(shown.rows[..<usage].lastIndex { !$0.isEmpty })
    var rows = shown.rows
    switch place {
    case .rightUnderTheLimit: rows.insert(contentsOf: added, at: limitEnd + 1)
    case .overTheUsageRow: rows.insert(contentsOf: added, at: usage)
    case .inPlaceOfTheUsageRow: rows.replaceSubrange(usage...usage, with: added)
    case .underTheUsageRow: rows.insert(contentsOf: added, at: usage + 1)
    }
    let extra = rows.count - shown.rows.count
    let fromTheGap = min(extra, max(usage - limitEnd - 2, 0))
    let gapStart = limitEnd + 1 + (place == .rightUnderTheLimit ? added.count : 0)
    rows.removeSubrange(gapStart..<(gapStart + fromTheGap))
    rows.removeFirst(extra - fromTheGap)
    return changed(shown, rows: rows)
  }

  /// ⟲ F1, D8: every row a real account can put there, in every place, on both shapes: the limit's rows and those rows are no captured sentence. A full-screen transcript has no
  /// empty row to tell them apart.
  func testEveryBottomPaneRowReadsAsNoLimitScreenOnEveryShape() throws {
    let added = [
      ["• Queued follow-up messages", "  ↳ carry on"], ["  ↳ carry on"], ["  Usage limit reached"], ["  1. Add credits  esc to dismiss"],
      ["  Usage limit reached", "  Your included usage is exhausted.", "", "  1. Add credits  esc to dismiss"], ["  Luna Reserve is on", "  Continue with Luna Reserve"],
      ["• Automatically switched to Luna Reserve low due to usage limits."], ["⚠ Something new"], ["carry on"],
    ]
    for shape in Self.shapes {
      let shown = try screen(shape)
      XCTAssertEqual(CodexLimitShapes.read(shown), .limitShown(isBoxIdle: true), "\(shape) reads with nothing added, so these don't pass for another reason")
      for rows in added {
        for place in Place.allCases {
          let read = CodexLimitShapes.read(try adding(rows, at: place, to: shown))
          XCTAssertEqual(read, .notCaptured, "\(shape), \(place): \(rows)")
        }
      }
    }
  }

  /// `shown` with its limit block replaced by `block`, the box where it is.
  private func replacingTheLimit(in shown: PaneScreen, with block: [String]) throws -> PaneScreen {
    let prompt = try XCTUnwrap(shown.rows.lastIndex(of: bottom))
    let end = try XCTUnwrap(shown.rows[..<(prompt - 2)].lastIndex { !$0.isEmpty })
    let start = try XCTUnwrap(shown.rows[...end].lastIndex { $0.hasPrefix("■ ") })
    var rows = shown.rows
    rows.replaceSubrange(start...end, with: block)
    let extra = rows.count - shown.rows.count
    if extra > 0 { rows.removeFirst(extra) } else { rows.insert(contentsOf: Array(repeating: "", count: -extra), at: 0) }
    return changed(shown, rows: rows)
  }

  private static let firstRow = "■ You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/"
  private static let lastRow = "usage to purchase more credits or try again at 11:01 AM."

  /// ⟲ F1: anything in the block but the captured sentence, whole: another plan's sentence, no reset in it, words after it, a row in its middle, a row off column 0. Each on each shape.
  func testTheBlockHoldsTheCapturedSentenceAndNothingElse() throws {
    let blocks: [(String, [String])] = [
      ("the words a real hit may start with, no more", ["■ You’ve hit your usage limit."]),
      ("another plan's sentence", ["■ You’ve hit your usage limit. Visit https://chatgpt.com/settings/usage to purchase more credits or try again at 11:01 AM."]),
      ("the same length, other words", [Self.firstRow.replacingOccurrences(of: "Upgrade to Pro", with: "Upgrade to Max"), Self.lastRow]),
      ("no reset in it", [Self.firstRow, "usage to purchase more credits or try again later."]),
      ("words before the time", [Self.firstRow, "usage to purchase more credits or try again at about 11:01 AM."]),
      ("a sentence cut short", [Self.firstRow, "usage to purchase more credits or try again at"]),
      ("words after it, on its row", [Self.firstRow, Self.lastRow + " And some more."]),
      ("a row after it", [Self.firstRow, Self.lastRow, "carry on"]),
      ("a row before it", ["carry on", Self.firstRow, Self.lastRow]),
      ("a row in its middle", [Self.firstRow, "• Queued follow-up messages", Self.lastRow]),
      ("a row off column 0", [Self.firstRow, "  " + Self.lastRow]),
      ("its start off column 0", ["  " + Self.firstRow, Self.lastRow]),
      ("a time that is no time", [Self.firstRow, "usage to purchase more credits or try again at noon."]),
      ("a time with words after it", [Self.firstRow, "usage to purchase more credits or try again at 11:01 AM and then."]),
    ]
    for shape in Self.shapes {
      let shown = try screen(shape)
      XCTAssertEqual(CodexLimitShapes.read(try replacingTheLimit(in: shown, with: [Self.firstRow, Self.lastRow])), .limitShown(isBoxIdle: true), shape)
      for (name, block) in blocks {
        XCTAssertEqual(CodexLimitShapes.read(try replacingTheLimit(in: shown, with: block)), .notCaptured, "\(shape): \(name)")
      }
    }
  }

  /// ⟲ The sentence's two captured times, and each day's suffix, wrapped anywhere: at a space, or inside a URL with no space lost.
  func testTheSentenceReadsHoweverItWraps() throws {
    let shown = try screen("c-continue-due")
    for time in ["2:00 PM", "11:01 AM", "Nov 5th, 2026 10:59 AM", "Dec 1st, 2026 1:05 AM", "Dec 2nd, 2026 12:00 PM", "Jan 3rd, 2027 9:15 PM"] {
      let block = ["■ You’ve hit your usage limit.", "Upgrade to Pro (https://", "chatgpt.com/explore/pro), visit https://chatgpt.com/", "settings/usage to purchase more credits or try again", "at \(time)."]
      XCTAssertEqual(CodexLimitShapes.read(try replacingTheLimit(in: shown, with: block)), .limitShown(isBoxIdle: true), time)
    }
  }

  /// ⟲ The box stands over the status and hint rows: a box in the status row's place is no box at rest, and no screen is too short to read.
  func testTheBoxStandsOverTheStatusRows() {
    func read(_ rows: [String], cursor: Int) -> CodexLimitScreenReading {
      CodexLimitShapes.read(PaneScreen(rows: rows, cursorRow: cursor, cursorColumn: 2, isCursorVisible: true, isAlternateScreen: true))
    }
    let sentence = Self.firstRow + Self.lastRow
    XCTAssertEqual(read([sentence, "", bottom, "  status", "  ? for shortcuts"], cursor: 2), .limitShown(isBoxIdle: true), "the fewest rows")
    XCTAssertEqual(read([sentence, "", bottom, "  ? for shortcuts"], cursor: 2), .notCaptured, "the box is where the status row goes")
    XCTAssertEqual(read(["", bottom], cursor: 1), .notCaptured)
    XCTAssertEqual(read([bottom], cursor: 0), .notCaptured)
    XCTAssertEqual(read([], cursor: 0), .notCaptured)
  }

  /// ⟲ The idle box holds Codex's words and nothing more: a draft that holds those words has text in it, and a paste would join it.
  func testADraftThatHoldsTheIdleWordsIsNoIdleBox() throws {
    let shown = try screen("c-continue-due")
    let prompt = try XCTUnwrap(shown.rows.firstIndex(of: bottom))
    for draft in ["› Ask Codex to do anything else", "› please Ask Codex to do anything"] {
      var rows = shown.rows
      rows[prompt] = draft
      XCTAssertEqual(CodexLimitShapes.read(changed(shown, rows: rows)), .limitShown(isBoxIdle: false), draft)
    }
  }

  private func changed(
    _ screen: PaneScreen, rows: [String]? = nil, cursorRow: Int? = nil, isCursorVisible: Bool? = nil, isAlternate: Bool? = nil, isRedrawing: Bool? = nil
  ) -> PaneScreen {
    PaneScreen(
      rows: rows ?? screen.rows, cursorRow: cursorRow ?? screen.cursorRow, cursorColumn: screen.cursorColumn,
      isCursorVisible: isCursorVisible ?? screen.isCursorVisible, isAlternateScreen: isAlternate ?? screen.isAlternateScreen,
      isRedrawing: isRedrawing ?? screen.isRedrawing)
  }
}
