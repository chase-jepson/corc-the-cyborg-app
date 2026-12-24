import Foundation

/// Which approval overlay a Codex pane's screen shows (CX3, #58). Codex writes no record while it waits at one (CX1:
/// 9 s silent in the rollout), so the screen is the only place Corc can see it.
public enum CodexApprovalKind: String, Sendable, Equatable, CaseIterable {
  /// "Would you like to run the following command?"
  case exec
  /// "Would you like to make the following edits?"
  case patch
  /// An MCP tool's "Allow the … MCP server to run tool …?": a select field with Allow options.
  case mcpTool
  /// An MCP elicitation form: a text field, whose cursor shows and whose keys are typed text, or a select field.
  case form
  /// "Hooks need review" at a launch (CX4's row): a typed Enter picks Review hooks.
  case hooksReview

  /// A permission prompt, or a dialog that asks for an answer (`AgentInputState.awaitingPermission` says both).
  public var isPermission: Bool { self == .exec || self == .patch || self == .mcpTool }

  /// The verdict's hold: the words a Claude pane's prompt and dialog already have, and the hooks screen's own.
  var hold: InjectionHold {
    switch self {
    case .exec, .patch, .mcpTool: .permissionPrompt
    case .form: .elicitationDialog
    case .hooksReview: .codexHooksReview
    }
  }
}

/// The overlays as Codex 0.164.0 draws them, from `cx3-0164-overlay-screens.txt` and `cx1-0164-screens.txt` (the real TUI,
/// each kind at 120, 80, 60 and 40 columns, a selection moved, a long command, a sub-agent's request) and read from the screen's
/// bottom. Only these shapes read as an approval: an overlay Corc has not captured — network access, permissions, input to a
/// terminal, `request_user_input`, a picker — reads as none, so its keys are draft input (fail closed), and the screen check
/// still holds every write, by the hidden cursor or the missing status line. A false positive here would hide a draft: the anchor
/// is the overlay's own footer on the last rows, where a transcript never draws.
///
/// - A list (`bottom_pane/approval_overlay.rs`): hidden cursor; the last rows are its footer (wrapped when narrow), one
///   empty row or a `↓` above them, then the option rows: exactly one selected (`› N. `), the first `1. Yes, proceed (y)`.
///   Higher up, the title on rows of its own. A sub-agent's request adds `or o to open thread` to the footer and a `Thread:` row.
/// - A field (`bottom_pane/mcp_server_elicitation.rs`): the last row is empty; above it the footer's tips, joined with ` | `, on one
///   to three rows (they wrap between tips); higher up `Field N/M`, with `(K required unanswered)` when some are. A text field shows
///   its cursor inside its input rows (`  › …`, then rows indented by four); a select field hides it and has exactly one
///   selected row (`  › N. `).
enum CodexApprovalShapes {
  static let execTitle = "Would you like to run the following command?"
  static let patchTitle = "Would you like to make the following edits?"
  static let titleStart = "  Would you like to "
  static let listFooters: Set<String> = [
    "Press enter to confirm or esc to cancel",
    "Press enter to confirm or esc to cancel or o to open thread",
  ]
  static let firstListOption = "1. Yes, proceed (y)"
  /// The tips of a field's footer, as captured: one field; two text fields, first and last; a select field of two.
  static let fieldFooters: Set<[String]> = [
    ["enter to submit", "esc to cancel"],
    ["enter to submit answer", "⌃p / ⌃n change field", "esc to cancel"],
    ["enter to submit all", "⌃p / ⌃n change field", "esc to cancel"],
    ["enter to submit answer", "←/→ to navigate fields", "esc to cancel"],
  ]
  static let tipSeparator = " | "
  /// The most rows a field's footer takes, wrapped (three tips).
  static let fieldFooterRows = 3
  /// The most rows a list's footer takes, wrapped at the narrowest pane captured (40 columns).
  static let listFooterRows = 2
  static let moreBelowMark = "↓"

  /// The kind of overlay `screen` shows, read from its rows and cursor; nil when it shows no captured shape.
  static func kind(on screen: PaneScreen) -> CodexApprovalKind? {
    if isHooksReview(on: screen) { return .hooksReview }
    return listKind(on: screen) ?? fieldKind(on: screen)
  }

  // MARK: "Hooks need review"

  static let hooksTitle = "Hooks need review"
  static let hooksFooter = "enter confirm · esc skip"
  static let hooksOptions = ["1. Review hooks", "2. Trust all and continue", "3. Continue without trusting (hooks won't run)"]

  /// The hooks screen, from the C0b capture (0.157.1, `codex/c0b-screens.txt`) and the rows CX4 recorded on 0.164.0, which match
  /// (`docs/evidence/codex-stop-hook-cx4-2026-11-02.md`; no 0.164.0 screen capture holds it yet): its footer
  /// on the last row with text, its title above, and all three options in order between them, with one selected. It is fail closed by
  /// reading either way: this only names it, so the pane says what it waits for.
  private static func isHooksReview(on screen: PaneScreen) -> Bool {
    let rows = screen.rows.map { $0.trimmingCharacters(in: .whitespaces) }
    guard let footer = rows.lastIndex(where: { !$0.isEmpty }), rows[footer] == hooksFooter,
      let title = rows[..<footer].lastIndex(of: hooksTitle)
    else { return false }
    let options = rows[title..<footer].filter { row in hooksOptions.contains { row == $0 || row == "› \($0)" } }
    return options.map { $0.replacingOccurrences(of: "› ", with: "") } == hooksOptions && options.filter { $0.hasPrefix("› ") }.count == 1
  }

  // MARK: A list

  private static func listKind(on screen: PaneScreen) -> CodexApprovalKind? {
    guard !screen.isCursorVisible else { return nil }
    let rows = screen.rows
    guard let footerTop = listFooterTop(in: rows), footerTop >= 2 else { return nil }
    let gap = rows[footerTop - 1]
    guard gap.isEmpty || gap == moreBelowMark else { return nil }
    let last = footerTop - 2
    guard !rows[last].isEmpty else { return nil }
    var first = last
    while first > 0, !rows[first - 1].isEmpty { first -= 1 }
    guard isListOptions(rows[first...last]) else { return nil }
    return listTitle(above: first, in: rows)
  }

  /// The first row of the footer on the screen's last rows, or nil.
  private static func listFooterTop(in rows: [String]) -> Int? {
    for count in 1...listFooterRows where rows.count >= count {
      let top = rows.count - count
      if listFooters.contains(joined(rows[top...])) { return top }
    }
    return nil
  }

  /// One selected row, numbers that count up from the first option's, the rest wrapped under them.
  private static func isListOptions(_ options: ArraySlice<String>) -> Bool {
    guard let first = options.first, String(first.dropFirst(2)) == firstListOption else { return false }
    var next = 1
    var selected = 0
    for row in options {
      if row.hasPrefix("     ") { continue }
      guard let number = optionNumber(row.dropFirst(2)), number == next else { return false }
      next += 1
      if row.hasPrefix("› ") {
        selected += 1
      } else if !row.hasPrefix("  ") {
        return false
      }
    }
    return selected == 1
  }

  /// The title on rows of its own above `row`: the nearest one that reads as a captured title. A row of a command may start with the
  /// same words, so one that reads as no title doesn't end the search; none at all is an overlay Corc hasn't captured.
  private static func listTitle(above row: Int, in rows: [String]) -> CodexApprovalKind? {
    for start in stride(from: row - 1, through: 0, by: -1) where rows[start].hasPrefix(titleStart) {
      var end = start
      while end + 1 < row, !rows[end + 1].isEmpty { end += 1 }
      switch joined(rows[start...end]) {
      case execTitle: return .exec
      case patchTitle: return .patch
      default: continue
      }
    }
    return nil
  }

  // MARK: A field

  private static func fieldKind(on screen: PaneScreen) -> CodexApprovalKind? {
    let rows = screen.rows
    guard rows.count >= 4, rows[rows.count - 1].isEmpty, let footerTop = fieldFooterTop(in: rows) else { return nil }
    guard let field = (0..<footerTop).last(where: { isFieldRow(rows[$0]) }), field + 1 < footerTop else { return nil }
    return screen.isCursorVisible
      ? textFieldKind(on: screen, field: field, footerTop: footerTop)
      : selectFieldKind(in: rows, field: field, footerTop: footerTop)
  }

  /// The first row of the tips above the last, empty row.
  private static func fieldFooterTop(in rows: [String]) -> Int? {
    for count in 1...fieldFooterRows where rows.count > count {
      let top = rows.count - 1 - count
      let tips = rows[top..<(rows.count - 1)].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: tipSeparator)
      if fieldFooters.contains(tips.components(separatedBy: tipSeparator)) { return top }
    }
    return nil
  }

  /// `  Field N/M`, with `(K required unanswered)` or alone (`mcp_server_elicitation.rs:1471`).
  private static func isFieldRow(_ row: String) -> Bool {
    guard row.hasPrefix("  Field ") else { return false }
    let words = row.dropFirst(8).components(separatedBy: " ")
    let fraction = words[0].components(separatedBy: "/")
    guard fraction.count == 2, fraction.allSatisfy(isNumber) else { return false }
    switch words.count {
    case 1: return true
    case 4: return words[1].hasPrefix("(") && isNumber(String(words[1].dropFirst())) && words[2] == "required" && words[3] == "unanswered)"
    default: return false
    }
  }

  /// A text field: the cursor sits in its input rows, `  › …` and the rows wrapped under it. Rows of the field under the cursor are
  /// input rows too, up to the footer.
  private static func textFieldKind(on screen: PaneScreen, field: Int, footerTop: Int) -> CodexApprovalKind? {
    let rows = screen.rows
    guard screen.cursorRow > field, screen.cursorRow < footerTop else { return nil }
    guard rows[(screen.cursorRow + 1)..<footerTop].allSatisfy(isFieldInputRow) else { return nil }
    for row in stride(from: screen.cursorRow, to: field, by: -1) {
      if rows[row].hasPrefix("  › ") { return .form }
      guard isFieldInputRow(rows[row]) else { return nil }
    }
    return nil
  }

  private static func isFieldInputRow(_ row: String) -> Bool {
    row.isEmpty || row.hasPrefix("    ")
  }

  /// A select field: its options end right above the footer, and one is selected. "Allow the … MCP server to run tool …?" over an
  /// `Allow` first option is an MCP tool's approval; anything else asks a question.
  private static func selectFieldKind(in rows: [String], field: Int, footerTop: Int) -> CodexApprovalKind? {
    let body = rows[(field + 1)..<footerTop]
    guard let last = body.last, !last.isEmpty else { return nil }
    let selected = body.filter { $0.hasPrefix("  › ") }
    guard selected.count == 1, let row = selected.first, optionNumber(row.dropFirst(4)) != nil else { return nil }
    let prompt = joined(body.prefix { !$0.isEmpty && !$0.hasPrefix("  › ") && optionNumber($0.dropFirst(4)) == nil })
    let isToolPrompt = prompt.hasPrefix("Allow the ") && prompt.contains(" MCP server to run tool ") && prompt.hasSuffix("?")
    let isAllowFirst = body.contains { $0.dropFirst(4).hasPrefix("1. Allow") }
    return isToolPrompt && isAllowFirst ? .mcpTool : .form
  }

  // MARK: Rows

  /// `N. ` at the start of `text`: its number.
  private static func optionNumber(_ text: Substring) -> Int? {
    guard let dot = text.firstIndex(of: "."), text[dot...].hasPrefix(". ") else { return nil }
    return Int(text[..<dot])
  }

  private static func isNumber(_ text: String) -> Bool {
    !text.isEmpty && text.allSatisfy(\.isNumber) && Int(text) != nil
  }

  /// The rows as one line of text: wrapping broke it at a space, and indented each part.
  private static func joined(_ rows: some Sequence<String>) -> String {
    rows.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
  }
}

/// One look at a Codex pane's screen for its approval overlay (CX3, #58): what the screen watch and the keystroke tap read.
public struct CodexOverlayLook: Sendable, Equatable {
  public enum Reading: Sendable, Equatable {
    /// A captured overlay shows.
    case shows(CodexApprovalKind)
    /// A settled full screen with no captured overlay.
    case noOverlay
    /// No view, no full screen, or a frame half drawn: this look says nothing.
    case cannotTell
  }

  public let reading: Reading
  /// The frames the view had taken at this look (`ViewFeed`); nil when the reader gave no view facts.
  public let framesTaken: UInt64?
  /// Frames read from the PTY and not yet taken at this look: the rows may be older than what Codex shows now.
  public let framesInFlight: UInt64
  /// A `/side` conversation's box shows at this look (`CodexScreenReader.showsSideBox`): a key now goes to the side, which an idle main box later says is gone (live miss 1).
  public let isOnSideBox: Bool

  init(reading: Reading, framesTaken: UInt64?, framesInFlight: UInt64, isOnSideBox: Bool = false) {
    self.reading = reading
    self.framesTaken = framesTaken
    self.framesInFlight = framesInFlight
    self.isOnSideBox = isOnSideBox
  }

  public init(on screen: PaneScreen?) {
    framesTaken = screen?.view?.feed.framesFed
    framesInFlight = screen?.view?.feed.framesInFlight ?? 0
    isOnSideBox = CodexScreenReader.showsSideBox(screen)
    guard let screen, screen.isAlternateScreen, !screen.isRedrawing else {
      reading = .cannotTell
      return
    }
    reading = CodexApprovalShapes.kind(on: screen).map(Reading.shows) ?? .noOverlay
  }

  /// The overlay this look shows; nil for anything else.
  public var kind: CodexApprovalKind? {
    if case .shows(let kind) = reading { return kind }
    return nil
  }
}
