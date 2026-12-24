import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// #86: a Codex goal at its usage limit in a narrow pane. Codex draws the goal's note at the status row's right and cuts the items in front of it, so the row ends in
/// the note, not in the `…` the cut row's rule reads. The note comes off only where the limit's own reader reads the goal's whole limit screen on the same frame, in
/// the cut form, and every rule of the cut row still applies to what is left (Rule A). A note after a cut other than the goal's limit note is no limit screen for the
/// plain line (Rule B). Real Codex 0.166.0 frames on the stand-in: `codex/narrowgoal-0166-screens.txt`, docs/evidence/codex-narrow-goal-2026-11-12.md.
final class CodexNarrowGoalTests: XCTestCase {
  static let path = "codex/narrowgoal-0166-screens.txt"
  static let title = "Fix the login bug"
  private static let note = CodexLimitShapes.goalNote
  private static let reset = Clock.at(1_000)
  private static let due = reset.addingTimeInterval(60)
  private static let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: Clock.at(4))

  // MARK: Helpers

  /// A captured screen, read as the App reads a pane: with its view's width, taken from the name's last part (`t-goal-65`).
  private func screen(_ name: String, viewed: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    let shown = try CodexScreenFixture.screen(name, in: Self.path, file: file, line: line)
    guard viewed else { return shown }
    let width = try XCTUnwrap(Int(name.split(separator: "-").last ?? ""), name, file: file, line: line)
    return shown.viewed(columns: width)
  }

  /// The captures' folder, as their rollouts' `session_meta` name it (round D: a row cut in its folder stands on the folder Corc read).
  static let folder = "/private/tmp/corc-cx/ng/repo"

  private func reading(
    _ shown: PaneScreen, had: Bool = false, everyV2: Bool = false, name: String? = title, own: String? = nil, folder: String? = folder
  ) -> CodexScreenReading {
    CodexScreenReader.read(shown, hasHadSubAgent: had, threadName: name, ownWriteStart: own, isEverySubAgentV2: everyV2, folder: folder)
  }

  /// A Codex pane whose turn failed on the limit at 4 s, the reset at 1,000 s.
  private var limited: AgentInputStateMachine {
    AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.promptRecorded(markers: []), at: 1), signal(.turnEnded(TurnEnd()), at: 2), signal(.turnStarted(), at: 3),
      signal(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(Self.hit))), at: 4),
    ])
  }

  /// The verdict's holds for the limit's write of `resume` on `shown`, both readers on the same frame, as the drain reads them.
  private func holds(_ resume: LimitResume, on shown: PaneScreen, name: String? = title, own: String? = nil, folder: String? = folder) -> [InjectionHold] {
    let context = VerdictContext(
      writeGate: .allowed, terminal: TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: Clock.at(0)),
      codexScreen: reading(shown, name: name, own: own, folder: folder), limitContinue: LimitContinueClearance(due: Self.due, resume: resume),
      codexLimitScreen: CodexLimitShapes.read(shown))
    return limited.injectionVerdict(for: .limitContinue, now: Self.due, context: context).holds
  }

  /// Codex's own status row with the goal's note at `width`, for items of one-column characters: the note right-aligned 2 short of the width; the items at their
  /// 2-column inset in the W−41 columns left, cut to W−42 and `…` when longer; one column between (`footer.rs` `right_aligned_x`, `max_left_width_for_right`,
  /// `chat_composer/status_surface.rs`, `line_truncation.rs`). With no room, the note alone at its place.
  static func codexRow(_ items: String, width: Int) -> String {
    let room = width - 41
    guard room > 0 else { return String(repeating: " ", count: width - 2 - note.count) + note }
    if items.count <= room { return "  " + items + String(repeating: " ", count: width - 4 - items.count - note.count) + note }
    return "  " + items.prefix(room - 1) + "… " + note
  }

  /// `shown` with `row` as its status row, keeping its view.
  private func withStatus(_ row: String, on shown: PaneScreen) -> PaneScreen {
    var rows = shown.rows
    rows[rows.count - 2] = row
    return shown.with(rows: rows)
  }

  // MARK: The band (Rule A)

  private static let titledWidths = [120, 100, 90, 80, 75, 70, 65, 62, 60, 55, 50, 45, 42, 41, 40]

  /// ⟲ The fix, on Codex's own draw: a goal at its limit reads as the main conversation wherever the cut row shows its items as far as the folder, which is from the
  /// model label's length + 46 columns: here 65 for `GPT-6-Luna low Fast`, read off the row itself. There the limit reader reads the goal's limit, the empty box is
  /// main's, and the verdict passes `/goal resume` and holds the plain line. Below the band nothing passes.
  func testAGoalAtItsLimitReadsAsMainFromTheLabelsLengthPlus46Columns() throws {
    let whole = try screen("t-goal-120")
    let label = try XCTUnwrap(whole.rows[whole.rows.count - 2].trimmingCharacters(in: .whitespaces).components(separatedBy: " · ").first)
    XCTAssertEqual(label, "GPT-6-Luna low Fast")
    for width in Self.titledWidths {
      let name = "t-goal-\(width)"
      let shown = try screen(name)
      let isInBand = width >= label.count + 46
      XCTAssertEqual(isInBand, reading(shown) == .mainConversation, name)
      // At 41 the note alone starts a column off the inset: no limit screen (CX5's rule, unchanged).
      let limit: CodexLimitScreenReading = width == 41 ? .notCaptured : .goalLimitShown(isBoxIdle: true)
      XCTAssertEqual(CodexLimitShapes.read(shown), limit, name)
      XCTAssertEqual(CodexLimitShapes.read(try screen(name, viewed: false)), limit, "\(name), the width from the hint row")
      // The empty-box look takes the folder too, so it agrees with the reading (round E).
      XCTAssertEqual(CodexScreenReader.showsIdleMainBox(shown, hasHadSubAgent: false, threadName: Self.title, folder: Self.folder), isInBand, name)
      XCTAssertEqual(holds(.goalResume, on: shown).isEmpty, isInBand, "\(name): \(holds(.goalResume, on: shown))")
      XCTAssertNotEqual(holds(.continueLine, on: shown), [], "\(name): never the plain line on the goal's screen")
      if isInBand { XCTAssertEqual(holds(.continueLine, on: shown), [.limitScreenChanged], name) }
    }
    // Untitled (`/goal` first, label `GPT-6-Luna low`): whole at 120, 100, 90; cut in the folder at 70 and 65.
    for width in [120, 100, 90, 70, 65] {
      let shown = try screen("u-goal-\(width)")
      XCTAssertEqual(reading(shown, name: nil), .mainConversation, "u-goal-\(width)")
      XCTAssertEqual(holds(.goalResume, on: shown, name: nil), [], "u-goal-\(width)")
    }
    // 0.164.0's capture, cut in the folder at 80 and 60 (label `GPT-6-Luna low`, 14: from 60).
    for name in ["gp-goal-at-limit-80", "gp-goal-at-limit-60"] {
      let shown = try CodexScreenFixture.screen(name, in: CodexLimitShapesTests.path)
      XCTAssertEqual(reading(shown, name: nil, folder: "/private/tmp/corc-cx/cx5/repo"), .mainConversation, name)
    }
  }

  /// ⟲ The layout the rule checks is Codex's own: the formula draws every captured row, 42 to 120 columns, character for character. So the synthetic rows below are
  /// Codex's rows too.
  func testTheLayoutFormulaDrawsEveryCapturedRow() throws {
    let items = "GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · \(Self.title)"
    for width in Self.titledWidths {
      let shown = try screen("t-goal-\(width)")
      XCTAssertEqual(Self.codexRow(items, width: width), shown.rows[shown.rows.count - 2], "t-goal-\(width)")
      XCTAssertEqual(shown.rows[shown.rows.count - 2].count, width - 2, "t-goal-\(width): W−2")
    }
    for width in [120, 100, 90, 70, 65] {
      let shown = try screen("u-goal-\(width)")
      XCTAssertEqual(Self.codexRow("GPT-6-Luna low · /private/tmp/corc-cx/ng/repo", width: width), shown.rows[shown.rows.count - 2], "u-goal-\(width)")
    }
  }

  /// ⟲ The band comes from the label's length, not from a constant (synthetic: Codex's layout, as proven above, with a 16-character label): from 62 columns.
  func testASixteenCharacterLabelReadsAsMainFrom62Columns() throws {
    let base = try screen("t-goal-65")
    let label = "GPT-6-Sol medium"
    XCTAssertEqual(label.count, 16)
    for width in 50...104 {
      let row = Self.codexRow("\(label) · /private/tmp/corc-cx/ng/repo · \(Self.title)", width: width)
      let shown = withStatus(row, on: base.viewed(columns: width), hint: width)
      XCTAssertEqual(CodexLimitShapes.read(shown), .goalLimitShown(isBoxIdle: true), "\(width): \(row)")
      XCTAssertEqual(reading(shown) == .mainConversation, width >= label.count + 46, "\(width): \(row)")
    }
  }

  /// ⟲ Below the band the pane holds, in today's words: cut in the label or right after it, the row can't be this thread's own; with no room for the items, the
  /// note alone at 41 (one column off the inset, which reads as a moving row) and at 40 (no item at all).
  func testNarrowerPanesStillHoldAndSayWhy() throws {
    for width in [62, 60, 55, 50, 45, 42] {
      XCTAssertEqual(reading(try screen("t-goal-\(width)")), .cannotTell(.statusLineCut), "t-goal-\(width)")
    }
    XCTAssertEqual(reading(try screen("t-goal-41")), .cannotTell(.statusLineMoving))
    XCTAssertEqual(reading(try screen("t-goal-40")), .cannotTell(.noStatusLine))
  }

  /// ⟲ Corc's own paste of `/goal resume` in the box: past its first byte the box holds the write, so the first word stands for main's empty box. Nothing else
  /// does: no first byte, another word, or an owner's draft holds. The guarded Enter's proof reads the box as at a wide pane.
  func testCorcsGoalResumeInTheBoxReadsAsMainOnItsFirstWord() throws {
    for width in [65, 80] {
      let pasted = try screen("t-pasted-\(width)")
      XCTAssertEqual(CodexLimitShapes.read(pasted), .goalLimitShown(isBoxIdle: false), "\(width)")
      XCTAssertTrue(CodexLimitShapes.holdsGoalResume(pasted), "\(width)")
      XCTAssertEqual(reading(pasted, own: "/goal"), .mainConversation, "\(width)")
      for other in [nil, "continue", "CommandOS"] as [String?] {
        XCTAssertEqual(reading(pasted, own: other), .cannotTell(.statusLineCut), "\(width), \(other ?? "no first byte")")
      }
      XCTAssertEqual(reading(try screen("t-erased-\(width)")), .mainConversation, "\(width): erased, the empty box again")
    }
    let draft = try screen("t-draft-65")
    for own in [nil, "/goal"] as [String?] {
      XCTAssertEqual(reading(draft, own: own), .cannotTell(.statusLineCut), "an owner's draft, \(own ?? "no first byte")")
    }
    XCTAssertNotEqual(holds(.goalResume, on: draft), [])
    XCTAssertEqual(reading(try screen("t-draft-erased-65")), .mainConversation)
  }

  // MARK: The consistency gate

  /// ⟲ The note comes off only where the limit's reader reads the goal's whole limit screen on this same frame, and only in the cut form. Each way the frame could
  /// differ holds: the limit's sentence gone (the owner typed a line: the note stays, the limit isn't the last block), a hint row not at rest, the note a column off
  /// either way or two columns after the cut, words after or before it, another note, the pane's width another, a row a character short.
  func testTheNoteComesOffOnlyOnTheGoalsWholeLimitScreen() throws {
    let shown = try screen("t-goal-65")
    XCTAssertEqual(reading(shown), .mainConversation, "the control")
    let row = shown.rows[shown.rows.count - 2]
    XCTAssertEqual(row, "  GPT-6-Luna low Fast · /… " + Self.note)
    let items = "  GPT-6-Luna low Fast · /"
    XCTAssertTrue(shown.rows[14].hasPrefix("■ You’ve hit your usage limit."))
    var noSentence = shown.rows
    for index in 14...17 { noSentence[index] = "" }
    let held: [(String, PaneScreen)] = [
      ("no limit sentence", shown.with(rows: noSentence)),
      ("a hint row not at rest", shown.with(rows: shown.rows.enumerated().map { $0.offset == shown.rows.count - 1 ? "  tab to queue message" : $0.element })),
      ("the note a column right", withStatus(" " + items + "… " + Self.note, on: shown)),
      ("the note a column left", withStatus(items + "…" + Self.note + " ", on: shown)),
      ("two columns after the cut", withStatus(String(items.dropLast()) + "…  " + Self.note, on: shown)),
      ("IDE context after it", withStatus("  GPT-6-Luna l… " + Self.note + " · IDE context", on: shown)),
      ("vim before it", withStatus("  GPT-6-Luna low… INSERT | " + Self.note, on: shown)),
      ("the note's words, another state", withStatus(items + "… Goal stalled (/goal resume)" + String(repeating: " ", count: 9), on: shown)),
      ("another pane width", shown.viewed(columns: 66)),
      ("a character short", withStatus(String(items.dropLast()) + "… " + Self.note, on: shown)),
    ]
    for (why, frame) in held {
      XCTAssertNotEqual(reading(frame), .mainConversation, why)
      XCTAssertNotEqual(holds(.goalResume, on: frame), [], why)
    }
    // The goal the owner paused: its own shape, and nothing comes off.
    for width in [65, 80] {
      let paused = try screen("s-paused-\(width)")
      XCTAssertEqual(CodexLimitShapes.read(paused), .goalPausedByOwner, "s-paused-\(width)")
      XCTAssertEqual(reading(paused), .cannotTell(.statusLineCut), "s-paused-\(width)")
    }
  }

  // MARK: /side and sub-agents

  /// ⟲ A `/side` conversation at a goal's limit: it draws no note, its box and hint are its own, and it never reads as main, at any width, with or without this
  /// write's first word, with or without a name. Hidden (ctrl+/) or closed, main shows, with the note, and reads as main. Were a later Codex to draw the note in a
  /// side conversation, its box and hint still hold it.
  func testASideConversationAtAGoalLimitIsNeverMain() throws {
    for name in ["s-side-open-120", "s-side-open-80", "s-side-open-65", "s-side-back-120", "s-side-back-65"] {
      let side = try screen(name)
      XCTAssertFalse(side.rows[side.rows.count - 2].contains(Self.note), "\(name): no note in a side conversation")
      for own in [nil, "/goal"] as [String?] {
        for title in [Self.title, nil] as [String?] {
          XCTAssertNotEqual(reading(side, name: title, own: own), .mainConversation, "\(name) \(own ?? "-") \(title ?? "-")")
        }
      }
      XCTAssertFalse(CodexScreenReader.showsIdleMainBox(side, hasHadSubAgent: false, threadName: Self.title), name)
      XCTAssertNotEqual(holds(.goalResume, on: side), [], name)
    }
    for name in ["s-side-hidden-120", "s-side-hidden-80", "s-side-hidden-65", "s-side-closed-80", "s-side-closed-65"] {
      XCTAssertEqual(reading(try screen(name)), .mainConversation, "\(name): main shows")
    }
    XCTAssertTrue(try screen("s-side-hidden-120").rows[38].hasSuffix("· Main … " + Self.note), "hidden at 120: cut in main's label")
    // A side conversation with the goal's note drawn in place (synthetic): its hint isn't at rest, its box isn't main's.
    let side = try screen("s-side-open-65")
    let noted = withStatus(Self.codexRow("GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · \(Self.title) · Agent", width: 65), on: side)
    XCTAssertNotEqual(reading(noted), .mainConversation)
    XCTAssertNotEqual(reading(noted.with(rows: noted.rows.enumerated().map { $0.offset == noted.cursorRow ? "› Ask Codex to do anything" : $0.element })), .mainConversation, "main's words, the side's hint")
    XCTAssertNotEqual(reading(noted.with(rows: noted.rows.enumerated().map { $0.offset == noted.rows.count - 1 ? "  ? for shortcuts" : $0.element })), .mainConversation, "the side's words, a hint at rest")
  }

  /// ⟲ A session that had a sub-agent holds on a cut row at a goal's limit, as on any cut row: a V1 sub-agent's box reads like main's. One whose sub-agents were
  /// all V2 goes on the same proof. A V2 sub-agent's own box reads as itself.
  func testASubAgentSessionStillHoldsAtANarrowGoalLimit() throws {
    for name in ["t-goal-100", "t-goal-80", "t-goal-65", "t-pasted-65"] {
      let shown = try screen(name)
      let own = name.contains("pasted") ? "/goal" : nil
      XCTAssertEqual(reading(shown, had: true, own: own), .cannotTell(.statusLineCut), name)
      XCTAssertEqual(reading(shown, had: true, everyV2: true, own: own), .mainConversation, name)
    }
    let shown = try screen("t-goal-65")
    let v2 = shown.with(rows: shown.rows.enumerated().map { $0.offset == shown.cursorRow ? "› Viewing sub-agent — direct input is disabled" : $0.element })
    guard case .subAgent = reading(v2, had: true) else { return XCTFail("\(reading(v2, had: true))") }
  }

  /// ⟲ What is left must still be this thread's own row, by the 11-03 rule (`CodexNarrowPaneTests.testACutRowMustBeACopyOfThisThreadsOwn`'s rows, with the note):
  /// cut in a folder after another item, in this thread's name, or in main's label. Cut in another name, `Agent`, a nickname or another label: hold. Each row is
  /// Codex's layout at the width that shows exactly these items (W − 42 characters and `…`), so the limit's reader reads the goal on every one. Where the note comes off,
  /// text drawn after the second item must also be the start of this thread's own name (LOW-1): main's label right after the folder, in a thread that has a name, holds.
  func testTheRowWithoutTheNoteMustStillBeThisThreadsOwn() throws {
    let base = try screen("t-goal-80")
    let start = "GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo"
    let held = [
      "\(start) · Other na", "\(start) · Ag", "\(start) · Agent", "\(start) · \(Self.title) · Ag", "\(start) · \(Self.title) · Peirce",
      "\(start) · \(Self.title) · Main [other", "GPT-6-Luna l", "GPT-6-Luna low Fast ·", "GPT-6-Luna low Fast · ", "GPT-6-Luna low Fast · Peirce · ", "GPT-6-Luna low Fast · Pei",
      "\(start) · Main [d", "\(start) · ~/notes",
    ]
    let main = [
      "\(start) · Fix the lo", "\(start) · F", "\(start) · \(Self.title)", "\(start) · \(Self.title) ·", "\(start) · \(Self.title) · ", "\(start) · \(Self.title) · Main [d",
      start, "\(start) ·", "\(start) · ", "GPT-6-Luna low Fast · /p", "GPT-6-Luna low Fast · ~/Pro",
    ]
    for (shownItems, isMain) in held.map({ ($0, false) }) + main.map({ ($0, true) }) {
      let width = shownItems.count + 42
      let row = "  " + shownItems + "… " + Self.note
      let shown = withStatus(row, on: base.viewed(columns: width), hint: width)
      // The row cut in a folder under the home folder draws it as Codex does: `~/…`.
      let folder = shownItems.hasSuffix("~/Pro") ? NSHomeDirectory() + "/Projects/corc" : Self.folder
      XCTAssertEqual(CodexLimitShapes.read(shown), .goalLimitShown(isBoxIdle: true), row)
      XCTAssertEqual(reading(shown, folder: folder) == .mainConversation, isMain, row)
    }
  }

  // MARK: Names and wide characters

  /// ⟲ Where the row draws the name, a name that holds the note's words or a `…` keeps its note: the row can't tell Codex's cut from the name. Captured: `Fix it…`
  /// whole at 101, one column before the note, which looks exactly like a cut row; cut in it at 100 and 97. Where the row is cut in the folder (80, 65) no name is
  /// drawn, so none can have drawn the note: the note comes off. Synthetic: a name planted to end in the note's words.
  func testANameThatHoldsTheNotesWordsOrACutMarkKeepsTheNoteWhereItIsDrawn() throws {
    let whole = try screen("l-goal-101")
    XCTAssertEqual(whole.rows[38], "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · Fix it… " + Self.note)
    XCTAssertEqual(CodexLimitShapes.read(whole), .goalLimitShown(isBoxIdle: true), "the limit reader can't tell it from a cut")
    for name in ["l-goal-101", "l-goal-100", "l-goal-97"] {
      XCTAssertNotEqual(reading(try screen(name), name: "Fix it…"), .mainConversation, name)
      XCTAssertNotEqual(holds(.goalResume, on: try screen(name), name: "Fix it…"), [], name)
    }
    for name in ["l-goal-80", "l-goal-65"] {
      XCTAssertEqual(reading(try screen(name), name: "Fix it…"), .mainConversation, "\(name): cut in the folder, no name drawn")
      XCTAssertEqual(holds(.goalResume, on: try screen(name), name: "Fix it…"), [], name)
    }
    XCTAssertNotEqual(reading(whole, name: nil), .mainConversation, "an unread name")
    // A planted name drawn whole, no note of Codex's, at the one width where it ends at the note's place: the limit's reader can't tell it from the note.
    let planted = "x… Goal hit usage limits (/goal resume)"
    let row = "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · \(planted)"
    let width = row.count + 2
    let forged = withStatus(row, on: whole.viewed(columns: width), hint: width)
    XCTAssertEqual(CodexLimitShapes.read(forged), .goalLimitShown(isBoxIdle: true))
    XCTAssertNotEqual(reading(forged, name: planted), .mainConversation)
    XCTAssertNotEqual(holds(.goalResume, on: forged, name: planted), [])
  }

  /// ⟲ review-narrowgoal LOW-1, the reviewer's P1, on a PLAIN limit (no goal): a title drawn whole at the one width where it ends in the note's place, `… Goal hit usage
  /// limits (/goal resume)`. The limit's reader can't tell it from the note, so the name the row draws decides. An unread name holds (P1a, P1b); a known name the drawn
  /// text isn't the start of holds; the planted name itself holds (P1d). P1c, a stale copy of the name, is the write's drain's to refresh: the reader stands on the name
  /// it is given (round D, `CodexNarrowGoalMonitorTests`). A folder named to end in the note holds, whatever Corc read of the folder (round D).
  func testAnUnreadOrStaleNameNeverStandsForTheNameTheRowDraws() throws {
    let base = try screen("w-plain-120")
    func forged(_ title: String) -> PaneScreen {
      let row = "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · \(title)"
      return withStatus(row, on: base.viewed(columns: row.count + 2), hint: row.count + 2)
    }
    let planted = "Wait… Goal hit usage limits (/goal resume)"
    let cases: [(String, String, String?)] = [
      ("P1a, unread, a folder-like title", "~/notes… Goal hit usage limits (/goal resume)", nil),
      ("P1b, unread", "Fix it… Goal hit usage limits (/goal resume)", nil),
      ("a known name the drawn text isn't the start of", "~/notes… Goal hit usage limits (/goal resume)", Self.title),
      ("P1d, the planted name itself", planted, planted),
      ("a stale name the drawn text isn't the start of", planted, "Run the tests"),
    ]
    for (why, title, name) in cases {
      let shown = forged(title)
      XCTAssertEqual(CodexLimitShapes.read(shown), .goalLimitShown(isBoxIdle: true), "\(why): the limit's reader is fooled")
      XCTAssertNotEqual(reading(shown, name: name), .mainConversation, why)
      XCTAssertNotEqual(holds(.goalResume, on: shown, name: name), [], why)
    }
    // The folder: an untitled thread in a folder named to end in the note, drawn whole at its one width. No name is drawn: the folder Corc read decides. Unread,
    // the forged folder itself, or another: each holds (round D; before it, the known gap).
    let forgedFolder = "/tmp/x… Goal hit usage limits (/goal resume)"
    let row = "  GPT-6-Luna low Fast · \(forgedFolder)"
    let inFolder = withStatus(row, on: base.viewed(columns: row.count + 2), hint: row.count + 2)
    XCTAssertEqual(CodexLimitShapes.read(inFolder), .goalLimitShown(isBoxIdle: true))
    for folder in [nil, forgedFolder, Self.folder] as [String?] {
      XCTAssertNotEqual(reading(inFolder, name: nil, folder: folder), .mainConversation, "a folder ending in the note, Corc's folder \(folder ?? "unread")")
    }
  }

  /// ⟲ Round E (LOW-D1): on one pane's thread, the reading and the empty-box look agree on a goal's limit row, cut in its folder (65, 80) or whole (120): main and
  /// an idle box on the folder Corc read; neither with the folder unread.
  func testTheReadingAndTheEmptyBoxLookAgreeOnAThread() throws {
    func thread(folder: String?) -> CodexThreadWatch {
      var watch = CodexThreadWatch(launchedAt: .distantPast).following("/private/tmp/corc-ng-agree/rollout.jsonl")
      watch = watch.withHistory(ofFollow: watch.follow, hasSubAgent: false).withName(ofFollow: watch.follow, Self.title)
      return folder.map { watch.withFolder($0) } ?? watch
    }
    for width in [65, 80, 120] {
      let shown = try screen("t-goal-\(width)")
      for folder in [Self.folder, nil] as [String?] {
        let reads = CodexScreenReader.read(shown, thread: thread(folder: folder)) == .mainConversation
        XCTAssertEqual(reads, CodexScreenReader.showsIdleMainBox(shown, thread: thread(folder: folder)), "t-goal-\(width), folder \(folder ?? "unread")")
        XCTAssertEqual(reads, folder != nil || width == 120, "t-goal-\(width), folder \(folder ?? "unread")")
      }
    }
  }

  /// ⟲ Round D (the folder): where a cut row's folder item is the last thing it draws, the folder Corc read from the rollout stands for it: known, holding neither the
  /// note's words nor a `…`, and the drawn text its start, as Codex draws it (the whole path, or `~/…` under the home folder). The captures at 80 and 65 read as
  /// main on their own folder, and hold unread, on another folder, or on a folder holding `…` or the note's words. Synthetic: a folder under the home folder, drawn
  /// `~/…` and drawn whole (built at run time); a folder whose start a row cut in it is.
  func testARowCutInItsFolderStandsOnTheFolderCorcRead() throws {
    for name in ["t-goal-80", "t-goal-65"] {
      let shown = try screen(name)
      XCTAssertEqual(reading(shown), .mainConversation, "\(name): its own folder")
      XCTAssertEqual(holds(.goalResume, on: shown), [], name)
      XCTAssertNotEqual(reading(shown, folder: nil), .mainConversation, "\(name): an unread folder")
      XCTAssertNotEqual(holds(.goalResume, on: shown, folder: nil), [], name)
      for folder in ["/private/tmp/corc…/ng/repo", "/private/tmp/corc-cx/Goal hit usage limits"] {
        XCTAssertNotEqual(reading(shown, folder: folder), .mainConversation, "\(name): a folder holding `…` or the note's words")
      }
    }
    XCTAssertNotEqual(reading(try screen("t-goal-80"), folder: "/private/tmp/other"), .mainConversation, "another folder")
    let base = try screen("t-goal-80")
    func framed(_ items: String) -> PaneScreen {
      let width = items.count + 42
      return withStatus("  " + items + "… " + Self.note, on: base.viewed(columns: width), hint: width)
    }
    let home = NSHomeDirectory() + "/Projects/corc-the-cyborg"
    XCTAssertEqual(reading(framed("GPT-6-Luna low Fast · ~/Projects/co"), folder: home), .mainConversation, "drawn `~/…`")
    XCTAssertEqual(reading(framed("GPT-6-Luna low Fast · " + String(home.prefix(12))), folder: home), .mainConversation, "drawn whole")
    XCTAssertNotEqual(reading(framed("GPT-6-Luna low Fast · ~/Other"), folder: home), .mainConversation, "another folder under home")
    XCTAssertEqual(reading(framed("GPT-6-Luna low Fast · /tmp/xy"), folder: "/tmp/xyz/repo"), .mainConversation, "a folder whose start the row is")
    XCTAssertEqual(reading(framed("GPT-6-Luna low Fast · /tmp/xyz/repo ·"), folder: "/tmp/xyz/repo"), .mainConversation, "cut right at the folder's separator")
  }

  /// ⟲ review-narrowgoal LOW-A, the re-review's H1–H8 (synthetic rows on a plain limit's frame, each at the width where the note stands in its place): the name is
  /// whatever follows the row's first folder item, wherever an owner's `tui.status_line` puts it. Drawn right after the folder (H1, H3, H3b) or the model (H2), a
  /// planted or unread name holds; a known name whose start the drawn text is reads as main (H4); a folder holding ` · ` holds, as before (H5); one drawn character
  /// of a known name reads as main (H6), of another name holds (H6b); a name holding ` · ` cut after it reads as main (H7); Codex's own row cut right at the second
  /// separator draws no name and reads as now (H8).
  func testTheNameIsWhatFollowsTheFolderItem() throws {
    let base = try screen("w-plain-120")
    func framed(_ row: String) -> PaneScreen { withStatus(row, on: base.viewed(columns: row.count + 2), hint: row.count + 2) }
    let planted = "Wait… " + Self.note
    let folder = "/private/tmp/corc-cx/ng/repo"
    let model = "GPT-6-Luna low Fast"
    let cases: [(String, String, String?, Bool)] = [
      ("H1 [folder, name], the planted name known", "  \(folder) · \(planted)", planted, false),
      ("H2 [model, name], the planted name known", "  \(model) · \(planted)", planted, false),
      ("H3 [folder, name], unread, ~/notes", "  \(folder) · ~/notes… " + Self.note, nil, false),
      ("H3b [folder, name], unread", "  \(folder) · Fix it… " + Self.note, nil, false),
      ("H4 [folder, name], cut in a known name", "  \(folder) · Fix the lo… " + Self.note, Self.title, true),
      ("H5 a folder holding ` · `", "  \(model) · /tmp/a · b/repo · Fix the lo… " + Self.note, Self.title, false),
      ("H6 one character of a known name", "  \(model) · \(folder) · F… " + Self.note, Self.title, true),
      ("H6b one character, another name", "  \(model) · \(folder) · F… " + Self.note, "Other name", false),
      ("H7 a name holding ` · `, cut after it", "  \(model) · \(folder) · a · b… " + Self.note, "a · bcd", true),
      ("H8 Codex's row cut right at the second separator", "  \(model) · \(folder) ·… " + Self.note, nil, true),
    ]
    for (why, row, name, isMain) in cases {
      let shown = framed(row)
      XCTAssertEqual(CodexLimitShapes.read(shown), .goalLimitShown(isBoxIdle: true), why)
      XCTAssertEqual(reading(shown, name: name) == .mainConversation, isMain, why)
      XCTAssertEqual(holds(.goalResume, on: shown, name: name).isEmpty, isMain, why)
    }
  }

  /// ⟲ Wide characters: Corc's rows skip a wide character's second cell, so a row counts short of its columns, and the note is off its place; a wide character at
  /// the cut leaves two columns before the note. Neither reads as main by this rule, nor passes `/goal resume`. Where none is in view (cut in the folder, or before
  /// the name with one column), the row is Codex's layout and reads as main. A combining mark sits in its letter's cell: its rows count right, and read as main.
  func testWideCharactersNeverReadAsMainByThisRule() throws {
    let cjk = "修复登录页面 checkout bug"
    let emoji = "Fix 🐛 in the login flow"
    for width in [116, 114, 112, 110, 108, 106, 104, 100, 96] {
      let shown = try screen("k-goal-\(width)")
      XCTAssertEqual(reading(shown, name: cjk), .cannotTell(.statusLineCut), "k-goal-\(width)")
      XCTAssertNotEqual(holds(.goalResume, on: shown, name: cjk), [], "k-goal-\(width)")
    }
    for width in [116, 114, 112, 110, 108, 106, 104, 100] {
      let shown = try screen("e-goal-\(width)")
      XCTAssertEqual(reading(shown, name: emoji), .cannotTell(.statusLineCut), "e-goal-\(width)")
      XCTAssertNotEqual(holds(.goalResume, on: shown, name: emoji), [], "e-goal-\(width)")
    }
    // Whole rows with a wide character: today's whole-row rule reads them as main, but the note is off its place, so the limit's reader reads no limit screen.
    for (name, title) in [("k-goal-120", cjk), ("e-goal-120", emoji)] {
      XCTAssertEqual(CodexLimitShapes.read(try screen(name)), .notCaptured, name)
      XCTAssertNotEqual(holds(.goalResume, on: try screen(name), name: title), [], name)
    }
    // None in view: Codex's layout, main.
    for (name, title) in [("k-goal-92", cjk), ("k-goal-80", cjk), ("k-goal-65", cjk), ("e-goal-96", emoji), ("e-goal-92", emoji), ("e-goal-65", emoji)] {
      XCTAssertEqual(reading(try screen(name), name: title), .mainConversation, name)
      XCTAssertEqual(holds(.goalResume, on: try screen(name), name: title), [], name)
    }
    // A combining mark: e + U+0301, one character in one cell.
    let combining = "Cafe\u{301} menu fix"
    for width in [116, 108, 106, 104, 100, 96, 92, 65] {
      let shown = try screen("m-goal-\(width)")
      XCTAssertEqual(shown.rows[38].count, width - 2, "m-goal-\(width): its row counts its columns")
      XCTAssertEqual(reading(shown, name: combining), .mainConversation, "m-goal-\(width)")
    }
    // Synthetic: a terminal that gave the mark a cell of its own, or drew a wide character's second cell as a space: the column count or the name breaks. Hold.
    let shown = try screen("m-goal-106")
    let ownCell = withStatus(shown.rows[38].replacingOccurrences(of: "Cafe\u{301}", with: "Cafe \u{301}"), on: shown)
    XCTAssertNotEqual(reading(ownCell, name: combining), .mainConversation, "the mark in a cell of its own")
    let spaced = try screen("k-goal-108")
    let filled = withStatus(spaced.rows[38].replacingOccurrences(of: "修复登录页面", with: "修 复 登 录 页 面 "), on: spaced)
    XCTAssertEqual(filled.rows[38].count, 106, "its count now matches its columns")
    XCTAssertNotEqual(reading(filled, name: cjk), .mainConversation, "second cells as spaces")
  }

  // MARK: Rule B: the plain line

  /// ⟲ A note one column after a cut is a note: only the goal's limit note in its place is read, and any other is no limit screen for the plain line, as a wide pane
  /// reads it. Captured: a title holding `… ` at a plain limit. Synthetic, in Codex's layout: the other notes. (Plan mode switched on AT the limit, `s-plan-*`, is no
  /// limit screen for another reason: Codex prints "Model changed to … for Plan mode." under the sentence, so the block over the box isn't the sentence alone. With a
  /// plain status row those frames still read as none. Plan mode set BEFORE the limit is `testAModeNoteHoldsThePlainLineHoweverCloseItStands`.)
  func testANoteAfterACutIsANoteForThePlainLine() throws {
    for width in [120, 80, 65] {
      let plan = try screen("s-plan-\(width)")
      XCTAssertTrue(plan.rows[38].hasSuffix(width == 120 ? "Plan mode (⇧tab to cycle)" : "… Plan mode"), "s-plan-\(width)")
      XCTAssertEqual(CodexLimitShapes.read(plan), .notCaptured, "s-plan-\(width)")
      XCTAssertEqual(CodexLimitShapes.read(withStatus("  GPT-6-Luna medium Fast · /private/tmp/corc-cx/ng/repo", on: plan)), .notCaptured, "s-plan-\(width): the block over the box refuses it")
    }
    for width in [120, 100, 80, 65] {
      XCTAssertEqual(CodexLimitShapes.read(try screen("w-plain-\(width)")), .notCaptured, "w-plain-\(width): a name holding `… `")
    }
    XCTAssertEqual(CodexLimitShapes.read(try screen("w-plain-60")), .limitShown(isBoxIdle: true), "w-plain-60: cut right after `Wait`, ending in `…`")
    let plain = try screen("w-plain-60")
    let cut = "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · Wait…"
    XCTAssertEqual(plain.rows[38], cut)
    for other in ["Pursuing goal", "Goal stalled (/goal resume)", "Goal achieved", "IDE context", "Plan mode"] {
      let row = String(cut.prefix(60 - 2 - other.count - 2)) + "… " + other
      XCTAssertEqual(CodexLimitShapes.read(withStatus(row, on: plain)), .notCaptured, other)
    }
    XCTAssertEqual(CodexLimitShapes.read(withStatus("  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · Run sl…", on: plain)), .limitShown(isBoxIdle: true), "a plain cut row, as today")
    // Plan mode with Codex's IDE-context note after it, cut (`status_line_right_indicator_line`): a note, by this rule and by the mode note's.
    let planAndIDE = String(cut.prefix(60 - 2 - 23 - 2)) + "… Plan mode · IDE context"
    XCTAssertEqual(CodexLimitShapes.read(withStatus(planAndIDE, on: plain)), .notCaptured, planAndIDE)
  }

  /// ⟲ review-narrowgoal LOW-B: every other note Codex draws at the right (`CodexScreenReader.rightNotes`: a goal's state, IDE context) holds the plain line one column
  /// after whole items too, as a wide pane reads it: alone, with its usage part, or with IDE context after it. Measured: the pursuing label's form,
  /// `Pursuing goal (0s)` (q-goal-set-120, before the limit), and that a plain prompt at a limit turns a pursuing goal's note to the limit's own (q-goal-*), so the
  /// stand-in draws no other goal state at a limit. Synthetic, in Codex's layout, on a plain limit's frame: each label at Codex's least gap.
  func testEveryRightNoteHoldsThePlainLineHoweverCloseItStands() throws {
    let measured = try screen("q-goal-set-120")
    XCTAssertTrue(measured.rows[38].hasSuffix("                            Pursuing goal (0s)"), "the label's measured form")
    for width in [120, 100, 80, 65] {
      XCTAssertEqual(CodexLimitShapes.read(try screen("q-goal-\(width)")), .goalLimitShown(isBoxIdle: true), "q-goal-\(width): the limit's own note")
    }
    let base = try screen("w-plain-120")
    let items = "GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · \(Self.title)"
    let notes = [
      "Pursuing goal", "Pursuing goal (0s)", "Pursuing goal (12m)", "Goal stalled (/goal resume)", "Goal unmet (1h)", "Goal abandoned", "Goal achieved",
      "Goal achieved (3m)", "IDE context", "Goal stalled (/goal resume) · IDE context", "Pursuing goal (0s) · IDE context", "Goal paused (/goal resume) · IDE context",
    ]
    for note in notes {
      for gap in [1, 2] {
        let row = "  \(items)" + String(repeating: " ", count: gap) + note
        let shown = withStatus(row, on: base.viewed(columns: row.count + 2), hint: row.count + 2)
        XCTAssertEqual(CodexLimitShapes.read(shown), .notCaptured, "gap \(gap): \(note)")
        XCTAssertNotEqual(holds(.continueLine, on: shown), [], "gap \(gap): \(note)")
      }
    }
    // Not a note: a title whose last words aren't a note's; a row cut short of a note's whole words; a last item that only ENDS in a note's words, with no space
    // before them (round E: a note stands one column or more after the items). The plain line, as before.
    for row in [
      "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · Goal limit", "  \(items) Pursuing goa", "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · xIDE context",
      "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · xGoal achieved", "  GPT-6-Luna low Fast · /private/tmp/corc-cx/ng/repo · xPlan mode",
    ] {
      XCTAssertEqual(CodexLimitShapes.read(withStatus(row, on: base.viewed(columns: row.count + 2), hint: row.count + 2)), .limitShown(isBoxIdle: true), row)
    }
  }

  /// ⟲ review-narrowgoal MED-1, captured: a pane already in Plan mode when the limit hits, a goal set, the limit's sentence the last block (on 0.166 a `/goal` set in
  /// Plan mode starts no turn, so a plain prompt meets the limit). Plan mode stands where the goal's note would. Every width holds the plain line: two columns or more
  /// between the items and the note (120, 104, 102, 88), exactly one after whole items (103 with the key hint, 87 without: Codex's least gap, `footer.rs`
  /// FOOTER_CONTEXT_GAP_COLS), and the cut (86, 80, 65). With a plain row in its place each frame reads as the limit, so the status row is what holds it. Before
  /// this rule 103 and 87 read as the limit, and the plain line passed.
  func testAModeNoteHoldsThePlainLineHoweverCloseItStands() throws {
    let items = "GPT-6-Luna medium Fast · /private/tmp/corc-cx/ng/repo · \(Self.title)"
    XCTAssertEqual(try screen("p-goal-103").rows[38], "  \(items) Plan mode (⇧tab to cycle)", "one column, with the key hint")
    XCTAssertEqual(try screen("p-goal-87").rows[38], "  \(items) Plan mode", "one column, without it")
    XCTAssertTrue(try screen("p-goal-80").rows[38].hasSuffix("… Plan mode"), "cut")
    for width in [120, 104, 103, 102, 88, 87, 86, 80, 65] {
      let shown = try screen("p-goal-\(width)")
      XCTAssertEqual(shown.rows[38].count, width - 2, "p-goal-\(width): the note's place")
      XCTAssertEqual(CodexLimitShapes.read(shown), .notCaptured, "p-goal-\(width)")
      XCTAssertNotEqual(holds(.continueLine, on: shown), [], "p-goal-\(width)")
      XCTAssertEqual(CodexLimitShapes.read(withStatus("  \(items)", on: shown)), .limitShown(isBoxIdle: true), "p-goal-\(width): the frame reads as the limit with a plain row")
    }
    // Synthetic, in Codex's layout: the note alone (no room for items), with the IDE-context note after it one column after whole items, and a folder whose name
    // ends in the same words (the cost: fail closed).
    let base = try screen("p-goal-87")
    for row in ["           Plan mode", "  \(items) Plan mode · IDE context", "  GPT-6-Luna low · /tmp/My Plan mode"] {
      XCTAssertEqual(CodexLimitShapes.read(withStatus(row, on: base)), .notCaptured, row)
    }
  }
}

extension PaneScreen {
  /// The same screen read from a view `columns` wide.
  func viewed(columns: Int) -> PaneScreen {
    let view = ViewFacts(
      columns: columns, rows: rows.count, ptyColumns: columns, ptyRows: rows.count, topVisibleRow: 0, bufferBase: 0,
      feed: ViewFeed.Snapshot(framesHanded: 1, framesFed: 1, fedBytes: 1, secondsSinceFed: 0, secondsOldestInFlight: 0, fedSequence: nil),
      focus: ViewFacts.Focus(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: false))
    return PaneScreen(
      rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn, isCursorVisible: isCursorVisible, isAlternateScreen: isAlternateScreen,
      isRedrawing: isRedrawing, view: view)
  }

  /// The same screen with `rows`, keeping its view.
  func with(rows: [String]) -> PaneScreen {
    PaneScreen(
      rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn, isCursorVisible: isCursorVisible, isAlternateScreen: isAlternateScreen,
      isRedrawing: isRedrawing, view: view)
  }
}

extension CodexNarrowGoalTests {
  /// `shown` with `row` as its status row and a hint row of warnings ending one column short of `hint` columns, as Codex draws it.
  fileprivate func withStatus(_ row: String, on shown: PaneScreen, hint width: Int) -> PaneScreen {
    var rows = shown.rows
    rows[rows.count - 2] = row
    let warnings = "⚠ 1 warning · f2 to view"
    rows[rows.count - 1] = "  ? for shortcuts" + String(repeating: " ", count: max(width - 1 - 17 - warnings.count, 1)) + warnings
    return shown.with(rows: rows)
  }
}
