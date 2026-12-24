import Foundation

/// What a Codex pane's screen says of a usage limit (CX5, #55, D4): the one proof a typed "continue" stands on, besides
/// the pane's own records and the reset.
public enum CodexLimitScreenReading: Sendable, Equatable {
  /// The input box under a captured limit screen. `isBoxIdle`: it shows Codex's empty prompt, so a paste holds only Corc's words.
  case limitShown(isBoxIdle: Bool)
  /// The same, with a goal at this limit: Codex's own note in its captured place. A typed line would leave the goal paused, so only `/goal resume` goes here.
  case goalLimitShown(isBoxIdle: Bool)
  /// The input box under Codex's own note that the owner paused this session's goal: nothing is typed, and no one is asked (N10).
  case goalPausedByOwner
  /// Anything else, every "can't tell" included. Never read as a limit: nothing is typed. That takes in a goal the owner paused: only the limit's own note counts.
  case notCaptured

  /// What this screen asks Corc to type; nil on any screen Corc didn't capture.
  public var resume: LimitResume? {
    switch self {
    case .limitShown: .continueLine
    case .goalLimitShown: .goalResume
    case .goalPausedByOwner, .notCaptured: nil
    }
  }

  var isBoxIdle: Bool {
    switch self {
    case .limitShown(let isBoxIdle), .goalLimitShown(let isBoxIdle): isBoxIdle
    case .goalPausedByOwner, .notCaptured: false
    }
  }
}

/// The limit screen as Codex draws it, from captured shapes only (D4).
///
/// **Only a capture counts.** `captures` lists where each shape came from. Today that is the stand-in's alone: the real
/// `codex-cli 0.164.0` TUI against a local 429 (`cx5-0164-limit-screens.txt`, `docs/evidence/codex-limit-cx5-2026-11-02.md`). A real hit
/// is OWED-LIVE: the recorder (`CodexLimitRecorder`) saves its screen in this same `NN|text` shape, so it goes into a fixture as is.
/// Add it there, add or replace the words below until `CodexLimitShapesTests` reads it, and drop the stand-in's entry.
///
/// Read from the input box upward, and all of it must hold:
/// - the alternate screen, a whole frame, the cursor showing, in an input box;
/// - under the box a status row with no note at its right, or Codex's goal note in its captured place (`Goal hit usage limits (/goal resume)`: a typed "continue" leaves a goal
///   paused, CX5's row, so that screen takes `/goal resume`), and a hint row Codex draws at rest (not `esc again to edit previous message`: the next Esc picks a message);
/// - one empty row over the box, and over that at most Codex's usage row (`⚠ weekly limit: only <1% left · /status`) and empty rows;
/// - then one block of rows, the transcript's last, that holds Codex's limit sentence and nothing else, each row at column 0. On a full-screen
///   transcript that block sits right on the bottom pane, with no empty row, so a row under the sentence joins the block: it must not pass.
///
/// So what a real account can show there reads as no limit screen: Codex's own recovery after a limit, on a ChatGPT sign-in
/// (`rate_limit_recovery_pending`, `tui/src/chatwidget/turn_runtime.rs:467`), a `luna_reserve` picker or banner over the box
/// (`tui/src/chatwidget/backend_banners.rs`), queued input over the box, "Automatically switched to …" under the limit
/// (`tui/src/app/backend_banner_fallback.rs:103`). None of those has been seen live: the tests hold them as text from the source.
public enum CodexLimitShapes {
  /// Where a shape comes from.
  public enum Source: String, Sendable, Equatable {
    /// The real TUI against the local stand-in: what the CLI does with a 429, not what the real service sends.
    case standIn
    /// A real hit, from the recorder's file.
    case realHit
  }

  /// The shapes this reader knows and where they came from. A real capture adds its entry here (A6, G1).
  public static let captures: [(version: String, source: Source)] = [("0.164.0", .standIn)]

  /// `new_error_event`'s mark and the captured sentence up to its time (`protocol/src/error.rs:781-816`). With the period after "limit", so a
  /// model's own limit ("… usage limit for <model>. Switch to another model now") is not this shape. Another plan's sentence isn't captured either: it reads
  /// `.notCaptured` until a real hit's file adds its words.
  static let limitSentence = "■ You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at "
  /// The sentence's end, with its white space out: `11:01 AM.` or `Nov 5th, 2026 10:59 AM.`, as captured.
  static let limitTimePattern = #"^([A-Z][a-z]{2}[0-9]{1,2}(st|nd|rd|th),[0-9]{4})?[0-9]{1,2}:[0-9]{2}(AM|PM)\.$"#
  /// The empty input box's words.
  static let idleBoxWords = "Ask Codex to do anything"
  /// A status row's note at its right is one column or more after the row (`footer.rs:110`). Two columns is what a wide pane draws.
  static let noteGap = "  "
  /// The goal's note at a usage limit, whole (r05, r08). `Goal paused (/goal resume)` is another note: the owner paused that goal, and it reads as no limit screen.
  static let goalNote = "Goal hit usage limits (/goal resume)"
  /// Codex's note for a goal the owner paused (`gp-goal-paused`, `-80`): the status row's end.
  static let goalPausedNote = "Goal paused (/goal resume)"
  /// What any row of that note holds, cut or moved.
  static let goalNoteWords = "Goal hit usage limits"
  /// How far short of the pane's width the goal's note ends, at every width captured. The hint row's warnings end one column less.
  static let rightInset = 2
  /// The hint row at rest: its left part, or none with text in the box; then Codex's warnings at the right.
  static let hintStart = "? for shortcuts"
  static let warningMark = "⚠ "
  /// The usage row's windows and words, as captured at each width: `⚠ weekly limit: only <1% left · /status`,
  /// `⚠ 5h limit: only <1% left · resets at 1:15 AM · /status`, `⚠ weekly limit: only <1% left`, `⚠ weekly <1% left`.
  static let usageWindows = ["5h", "weekly"]
  static let usageLeft = "<1% left"
  static let usageSeparator = " · "

  public static func read(_ screen: PaneScreen?) -> CodexLimitScreenReading {
    guard let screen, screen.isAlternateScreen, !screen.isRedrawing, screen.isCursorVisible else { return .notCaptured }
    let rows = screen.rows
    guard rows.indices.contains(screen.cursorRow),
      let prompt = CodexScreenReader.promptRow(above: screen.cursorRow, in: rows),
      let mark = rows[prompt].first, CodexScreenReader.inputPrompts.contains(mark),
      prompt < rows.count - 2
    else { return .notCaptured }
    if rows[rows.count - 2].hasSuffix(goalPausedNote) { return .goalPausedByOwner }
    guard let resume = restingShape(hint: rows[rows.count - 1], status: rows[rows.count - 2], columns: screen.view?.columns),
      isLimitAbove(prompt, in: rows)
    else { return .notCaptured }
    let isBoxIdle = rows[prompt].dropFirst().trimmingCharacters(in: .whitespaces) == idleBoxWords
    return resume == .goalResume ? .goalLimitShown(isBoxIdle: isBoxIdle) : .limitShown(isBoxIdle: isBoxIdle)
  }

  /// A goal's limit screen whose input box holds exactly `/goal resume` and nothing else, on its one row, with the caret right after it and every row under it empty down to the status row (CX5; Chase, "Yes, resume it"). The output can't
  /// prove this: the status row's own note holds the same words. A slash popup over the box is no limit screen, so it reads false (r09); a paste of the whole command draws none on 0.164 (r08).
  public static func holdsGoalResume(_ screen: PaneScreen) -> Bool {
    guard read(screen) == .goalLimitShown(isBoxIdle: false) else { return false }
    let text = PromptLine.goalResume.text
    let row = screen.rows[screen.cursorRow]
    guard let mark = row.first, CodexScreenReader.inputPrompts.contains(mark) else { return false }
    return row == "\(mark) \(text)" && screen.cursorColumn == 2 + text.count
      && screen.rows[(screen.cursorRow + 1)..<(screen.rows.count - 2)].allSatisfy(\.isEmpty)
  }

  /// The hint row is what Codex draws at rest; and what the status row asks for: with no note at its right a plain "continue", with the goal's note in its place `/goal resume`, with
  /// anything else nothing. A note is two columns or more after whole items, or one column after items Codex cut.
  private static func restingShape(hint: String, status: String, columns: Int?) -> LimitResume? {
    let words = hint.trimmingCharacters(in: .whitespaces)
    guard words.isEmpty || words.hasPrefix(hintStart) || words.hasPrefix(warningMark) else { return nil }
    let row = status.trimmingCharacters(in: .whitespaces)
    guard !row.isEmpty else { return nil }
    if row.contains(goalNoteWords) { return isGoalNoteInPlace(status, hint: hint, columns: columns) ? .goalResume : nil }
    // Any other note, two columns after the items or one after a cut (`… Plan mode`), as a wide pane reads it. Plan mode takes the goal note's place, so a goal can
    // stand behind it (#86; docs/evidence/codex-narrow-goal-2026-11-12.md).
    if row.contains(noteGap) || row.contains(CodexScreenReader.cutMark + " ") { return nil }
    // Any note Codex draws at the row's right, however close to the items: one column after whole items (`footer.rs` FOOTER_CONTEXT_GAP_COLS), alone, with its usage
    // part, or with another note after it (` · IDE context`). A mode's note, with or without its key hint, and a goal's state: the reader's own lists
    // (`CodexScreenReader.modeIndicators`, `rightNotes`). A folder or name ending in the same words holds too (review-narrowgoal MED-1, LOW-B).
    let notes = CodexScreenReader.modeIndicators.flatMap { [$0, $0 + CodexScreenReader.modeKeyHint] } + CodexScreenReader.rightNotes
    return notes.contains { endsInNote(row, $0) } ? nil : .continueLine
  }

  /// `note` ends `row`: the row is the note, or the note follows a space; after it comes nothing, its usage part (` (…)`), or another note (` · …`).
  private static func endsInNote(_ row: String, _ note: String) -> Bool {
    var from = row.startIndex
    while let found = row.range(of: note, range: from..<row.endIndex) {
      from = found.upperBound
      guard found.lowerBound == row.startIndex || row[row.index(before: found.lowerBound)] == " " else { continue }
      var rest = row[found.upperBound...]
      if rest.hasPrefix(" ("), let close = rest.firstIndex(of: ")") { rest = rest[rest.index(after: close)...] }
      if rest.isEmpty || rest.hasPrefix(CodexScreenReader.itemSeparator) { return true }
    }
    return false
  }

  /// The goal's note, whole, where each capture draws it: right-aligned, `rightInset` short of the pane's width, after the status row's items at their inset. Two columns or more after
  /// the items; one after items Codex cut with `…`; or with no items at all, at 40 columns (`gp-goal-at-limit-*`). The width is the view's, or with none the hint row's warnings say it.
  private static func isGoalNoteInPlace(_ status: String, hint: String, columns: Int?) -> Bool {
    guard status.hasSuffix(goalNote) else { return false }
    let width = columns ?? (hint.contains(warningMark) ? hint.count + 1 : nil)
    guard status.count == width.map({ $0 - rightInset }) else { return false }
    let left = String(status.dropLast(goalNote.count))
    let items = left.trimmingCharacters(in: .whitespaces)
    guard left.hasPrefix(noteGap), !left.dropFirst(noteGap.count).hasPrefix(" "), !items.contains(noteGap) else { return false }
    return left.hasSuffix(noteGap) || (items.hasSuffix("…") && left.hasSuffix(" "))
  }

  /// Over the box: an empty row, at most the usage row and more empty rows, then a block that is the limit's sentence and nothing else.
  private static func isLimitAbove(_ prompt: Int, in rows: [String]) -> Bool {
    var row = prompt - 1
    guard row >= 0, rows[row].isEmpty else { return false }
    row -= 1
    if row >= 0, isUsageRow(rows[row]) { row -= 1 }
    while row >= 0, rows[row].isEmpty { row -= 1 }
    guard row >= 0 else { return false }
    let end = row
    while row > 0, !rows[row - 1].isEmpty { row -= 1 }
    return isLimitSentence(rows[row...end])
  }

  /// The rows hold the captured sentence, whole, from column 0. A pane's width wraps it at a space or inside a URL, so the white space goes before they're compared.
  private static func isLimitSentence(_ block: ArraySlice<String>) -> Bool {
    guard block.allSatisfy({ $0.first?.isWhitespace == false }) else { return false }
    let words = block.joined().filter { !$0.isWhitespace }
    let start = limitSentence.filter { !$0.isWhitespace }
    guard words.hasPrefix(start) else { return false }
    return words.dropFirst(start.count).range(of: limitTimePattern, options: .regularExpression) != nil
  }

  /// Codex's usage row over the box: right-aligned, a window, and under 1 % left.
  private static func isUsageRow(_ text: String) -> Bool {
    guard text.hasPrefix(" ") else { return false }
    let words = text.trimmingCharacters(in: .whitespaces)
    guard words.hasPrefix(warningMark) else { return false }
    let first = words.dropFirst(warningMark.count).components(separatedBy: usageSeparator)[0]
    return usageWindows.contains { first == "\($0) limit: only \(usageLeft)" || first == "\($0) \(usageLeft)" }
  }
}
