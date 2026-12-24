import Foundation

/// Which conversation a Claude pane's screen shows (cl5a; PQ-3, review-cl5d M1): its main one, or a teammate's or
/// sub-agent's. A write typed into a teammate's view goes to that teammate, with no hook and no record of the lead's
/// (V1o V5) — and an idle teammate's view draws nothing, so no other rule holds it. Claude's analog of CT-122.
public enum ClaudeViewReading: Sendable, Equatable {
  /// The main conversation: the agent list's filled dot on its first row, `main`, and no `@name` in the input box's
  /// top rule. Also a pane with no view yet: Claude starts in main, and only a key or a click in the view switches it.
  case main
  /// A teammate's or sub-agent's conversation: the filled dot on another row of the list, or `@name` in the input
  /// box's top rule — each positive, and each survives Corc's own paste hint and a 58-column pane (V1o V4).
  case teammate(name: String)
  /// No agent list and no label: the session has no team. Also a pane off Claude's full-screen view in a session
  /// with no agent (screen reader mode keeps the classic view, CT-165): no teammate's view can show there, so
  /// Corc types as it always did (review-cl5d MUST-1).
  case noList
  /// Corc can't tell: Claude is drawing a frame, no input box shows (a dialog in its place: "Background this
  /// session?"), the agent list has the keyboard, the list shows no single filled dot on a row it can place, or —
  /// with an agent alive, on a version whose team footer layout is unproven — no list, or one without a teammate row.
  case unclear
  /// Claude isn't on its alternate (full-screen) view while the session has an agent: its rows may be scrollback,
  /// and a teammate's view can't be told from the main one (review-cl5d MUST-1).
  case notFullScreen
}

/// Reads which conversation a Claude 2.1.302 pane shows, from its screen (cl5a). Shapes from lane-v1o's zero-spend
/// captures at 120x40, 80x24 and 58x24 (`docs/evidence/v1o-claude-team-footer-2026-10-18.md`, F5 and V4–V7):
///
/// - The input box's bottom rule is the lowest row of `─` alone. Under it: the status line, the mode line (a hint
///   takes its place: "paste again to expand", "↑/↓ to select"), then the agent list, one row per agent, at the
///   screen's bottom: `  ⏺ main`, `  ◯ v1o-mate  v1o mate … 12s · ↓ 67.6k tokens`. The filled dot marks the
///   conversation on screen and moves when a view opens, by key or by click; `◯` and `⏺` never animate.
/// - The box's top rule carries `@name` in a teammate's view only (`──── @v1o-mate ─`); a named session's name sits
///   there with no `@`. The "Viewing @name · esc to return" row scrolls with the teammate's flow (gone at 80x24):
///   never read.
/// - With the list focused, its selected row starts with `❯ ` (the cursor moves there): a paste is dropped and an
///   Enter acts on the list (V1o V4).
///
/// Positive evidence only: the main conversation needs the filled dot on `main`; a teammate's needs its label or
/// its dot. The rows are read as plain text; colors are not. On a version whose layout no probe proved (any Claude
/// version drives, Chase's 2026-10-23 ruling), a session with an agent reads main only on the whole shape the V1o and
/// V1k K10 captures recorded (`showsWholeMainShape`, lane-anyver A1, review F2): `⏺ main` alone on the list's first
/// row; at least one row under it, none of them named `main`; each of those a name, a description and a recorded
/// status at its end (`recordedStatusPattern`: `idle`, or a ticker such as `12s` or `1m 0s · ↓ 67.6k tokens`, with
/// `· N queued` after it or not); no row anywhere on screen that says `Viewing @` (any case); no row from the box's
/// top rule down that names a listed agent with `@`; and no listed agent's name, bare, as the top rule's label (a named
/// session's own name sits there; review-anyver delta LOW-D1). The lead's own flow above the box names teammates so in its main
/// view ("Teammate @v1o-mate finished", "Message from @v1o-mate", `├ @v1o-mate`: V1o, K10). Anything else is unclear.
/// A proven version reads the list as it shows, as before.
public enum ClaudeViewReader {
  static let shownDot: Character = "⏺"
  static let otherDot: Character = "◯"
  /// The agent list's first row: the lead's own conversation.
  static let mainName = "main"
  /// A teammate's name in the box's top rule starts with this.
  static let teammateLabelMark: Character = "@"
  /// The selected row of a focused list.
  static let focusedRowStart = "❯ "
  /// Any other list row's indent.
  static let rowIndent = "  "

  /// What `screen` shows in the pane of `signals`: whether the session has an agent with a conversation of its own
  /// (`SessionDependents.hasAgentConversations`, stale means held), and whether the version the pane itself reported
  /// has a proven team footer layout (`SignalSupport.provenLayoutVersions`) — never the launch's cached `--version`,
  /// which a Claude update leaves stale; none reported yet is unproven (corc's A2). The one reading both verdict paths
  /// make.
  public static func read(_ screen: PaneScreen?, of signals: AgentPaneSignals) -> ClaudeViewReading {
    read(
      screen, hasAgents: signals.machine.dependents.hasAgentConversations,
      isProvenLayout: SignalSupport.isProvenLayout(signals.reportedVersion))
  }

  /// What `screen` shows; nil: the pane has no view. `hasAgents`: the session has a teammate or a background
  /// sub-agent. `isProvenLayout`: its version's team footer is proven, and the list reads as it shows (review-cl5d
  /// LOW-3). Else, with an agent alive, no list is unclear, and so is `⏺ main` with no teammate row under it.
  public static func read(_ screen: PaneScreen?, hasAgents: Bool, isProvenLayout: Bool) -> ClaudeViewReading {
    guard let screen else { return .main }
    // A half-drawn frame first, whatever screen it is on: one that switches screens is half drawn too (review-cl5d LOW-b).
    guard !screen.isRedrawing else { return .unclear }
    guard screen.isAlternateScreen else { return hasAgents ? .notFullScreen : .noList }
    let rows = screen.rows
    // Claude draws its input box at its prompt, mid-turn too: with none, a dialog or a passing frame shows.
    guard let box = inputBox(rows) else { return .unclear }
    if let label = topRuleLabel(rows[box.top]), label.first == teammateLabelMark {
      return .teammate(name: String(label.dropFirst()))
    }
    let list = agentList(rows[(box.bottom + 1)...])
    let reading = listReading(list)
    guard !isProvenLayout, hasAgents else { return reading }
    // Off the proven list, with an agent alive: absence proves nothing, and main needs the whole recorded shape
    // (lane-anyver A1, review F2).
    switch reading {
    case .main: return list.map { showsWholeMainShape(rows, boxTop: box.top, list: $0) } == true ? .main : .unclear
    case .noList: return .unclear
    case .teammate, .unclear, .notFullScreen: return reading
    }
  }

  /// A list row's end the captures recorded under a name and its description (V1o, V1k K10 2.1.303 and 2.1.308): the
  /// teammate's `idle`, or its ticker — `0s`, `12s`, `1m 0s`, then ` · ↓ 67.6k tokens` or not — then ` · 1 queued` or
  /// not. The ticker sits apart from the description by two blanks or more.
  static let recordedStatusPattern =
    #"^\s+\S.*?\s{2,}(idle|(\d+h )?(\d+m )?\d+s( · ↓ \d+(\.\d+)?[kM]? tokens)?( · \d+ queued)?)\s*$"#

  /// The main view's whole recorded shape, on a version whose layout no probe proved (`read`'s off-list path).
  /// `boxTop`: the input box's top rule.
  static func showsWholeMainShape(_ rows: [String], boxTop: Int, list: [ListRow]) -> Bool {
    let teammates = list.dropFirst()
    guard let main = list.first, main.tail.allSatisfy(\.isWhitespace), !teammates.isEmpty,
      !teammates.contains(where: { $0.name == mainName }),
      teammates.allSatisfy({ $0.tail.range(of: recordedStatusPattern, options: .regularExpression) != nil })
    else { return false }
    guard !rows.contains(where: { $0.range(of: "Viewing @", options: .caseInsensitive) != nil }) else { return false }
    if let label = topRuleLabel(rows[boxTop]), teammates.contains(where: { $0.name == label }) { return false }
    let labels = teammates.map { String(teammateLabelMark) + $0.name }
    return !rows[boxTop...].contains { row in labels.contains { row.contains($0) } }
  }

  /// What the agent list says: no list, the main conversation, a teammate's, or nothing Corc can place (nil: a
  /// list row it can't read, `agentList`).
  private static func listReading(_ list: [ListRow]?) -> ClaudeViewReading {
    guard let list else { return .unclear }
    guard !list.isEmpty else { return .noList }
    let shown = list.indices.filter { list[$0].isShown }
    guard !list.contains(where: \.isFocused), shown.count == 1, let index = shown.first else { return .unclear }
    if index > 0 { return .teammate(name: list[index].name) }
    return list[index].name == mainName ? .main : .unclear
  }

  /// Claude's input box: its bottom rule the lowest row of `─` alone, its top rule the nearest one above it, and the
  /// row right under that a prompt mark (`❯`, or another mode's: never a letter or a digit). Nil for any other shape
  /// (review-cl5d S1, SHOULD-2).
  static func inputBox(_ rows: [String]) -> (top: Int, bottom: Int)? {
    guard let bottom = rows.lastIndex(where: ScreenEcho.isBottomRule),
      let top = rows[..<bottom].lastIndex(where: ScreenEcho.isTopRule), top + 1 < bottom,
      let mark = rows[top + 1].first, !mark.isWhitespace, !mark.isLetter, !mark.isNumber
    else { return nil }
    return (top, bottom)
  }

  /// The verdict's hold for `reading` at `checkpoint` (cl5a, review-cl5d M1). A teammate's view holds every write at
  /// every check. A screen Corc can't read holds only before the first byte: once a paste is in, Corc's
  /// own hint replaces the mode line and the box grows, and any hold after the first byte is final (the breaker
  /// opens) — so after it only positive evidence of a teammate's view holds. A pane off the full-screen view in a
  /// session with an agent holds at every check too: Corc's own paste never takes Claude off it, and leaving it
  /// mid-write (a suspended Claude) means the write no longer goes where it was checked.
  static func hold(for reading: ClaudeViewReading?, checkpoint: VerdictCheckpoint) -> InjectionHold? {
    switch reading {
    case .teammate?: .claudeTeammateViewShown
    case .notFullScreen?: .claudeNotFullScreen
    case .unclear?: checkpoint == .beforePaste ? .claudeScreenUnclear : nil
    case .main?, .noList?, nil: nil
    }
  }

  /// One row of Claude's agent list.
  struct ListRow: Equatable {
    /// The filled dot: this conversation is on screen.
    let isShown: Bool
    /// The row is selected in a focused list.
    let isFocused: Bool
    let name: String
    /// The row after the name: a teammate's description and its status (`recordedStatusPattern`); nothing for `main`.
    let tail: String
  }

  /// The agent list: the run of list rows that ends at the last row with text under the bottom rule. Empty when
  /// that row is no list row. Nil when that row starts as a list row does (`listRowStarts`) but does not read as one
  /// (V1r, review-graph LOW-1): SwiftTerm merges a combining scalar into the cell before it, so a teammate named
  /// "🏽x" has no blank after its dot. Read as no list, that teammate's view held no write.
  static func agentList(_ rows: ArraySlice<String>) -> [ListRow]? {
    guard let last = rows.lastIndex(where: { !$0.isEmpty }) else { return [] }
    var list: [ListRow] = []
    for row in rows[...last].reversed() {
      guard let parsed = listRow(row) else {
        if list.isEmpty, startsAsAListRow(row) { return nil }
        break
      }
      list.insert(parsed, at: 0)
    }
    return list
  }

  /// How every list row starts: `❯ ` or two blanks, then a dot.
  static let listRowStarts: Set<String> = Set(
    [focusedRowStart, rowIndent].flatMap { lead in [shownDot, otherDot].map { lead + String($0) } })

  /// `row`'s first three scalars are a list row's start. Scalars, not characters: a mark merged into the cell after
  /// the dot leaves them as they are.
  static func startsAsAListRow(_ row: String) -> Bool {
    listRowStarts.contains(String(String.UnicodeScalarView(row.unicodeScalars.prefix(3))))
  }

  /// `❯ ` or two blanks, a dot, a blank, then the agent's name (up to the next blank).
  static func listRow(_ row: String) -> ListRow? {
    let isFocused = row.hasPrefix(focusedRowStart)
    guard isFocused || row.hasPrefix(rowIndent) else { return nil }
    let rest = row.dropFirst(2)
    guard let dot = rest.first, dot == shownDot || dot == otherDot, rest.dropFirst().first == " " else { return nil }
    let afterDot = rest.dropFirst(2)
    let name = afterDot.prefix { !$0.isWhitespace }
    guard !name.isEmpty else { return nil }
    return ListRow(
      isShown: dot == shownDot, isFocused: isFocused, name: String(name), tail: String(afterDot.dropFirst(name.count)))
  }

  /// The label in the box's top rule, trimmed; nil when it has none.
  static func topRuleLabel(_ top: String) -> String? {
    var label = Substring(top).drop { $0 == ScreenEcho.ruleCharacter }
    while label.last == ScreenEcho.ruleCharacter { label = label.dropLast() }
    let trimmed = label.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
  }
}
