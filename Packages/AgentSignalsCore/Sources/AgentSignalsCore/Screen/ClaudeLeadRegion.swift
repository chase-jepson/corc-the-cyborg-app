import Foundation

/// The lead rows of a Claude pane's screen (cl5b, the region rule): the rows from the top through the input box's
/// bottom rule — the lead's own flow, its spinner, its notice row and its box. The rows under the bottom rule (the
/// status line, the mode line, the agent list with its teammates' 1 Hz tickers) are never lead rows (V1o F1). Read on
/// Claude's fullscreen layout as lane-v1o and lane-v1p captured it (2.1.302, 2.1.303; `SignalSupport
/// .provenLayoutVersions`), structurally, never by footer text (review-cl5d S1):
///
/// - the box is `ClaudeViewReader.inputBox`'s: its bottom rule the lowest row of `─` alone, its top rule the nearest
///   one above, the row after that a prompt mark — and the cursor on one of its rows (Claude parks it at the caret
///   between frames, V1o F4/V9), at most `maxRowsUnderBox` rows under it, and the view the PTY's own size (a stuck
///   resize draws wide rules into a narrow view, whose wrapped tails read as rules);
/// - anything else — a dialog in place of the box, the focused agent list, the transcript view, a frame half drawn —
///   gives no lead rows.
///
/// One look also says whether it proves the flow sits at its bottom (review-cl5d M2): Claude's spinner is the flow's
/// last element, drawn on its last row (top rule − 2, above the pinned notice row) or above a `⎿ Tip:` block that ends
/// there; scrolled even one row, Claude draws its scrolled marker on that row (V1o V1, lane-v1p Z6) — `Jump to bottom
/// (click) ↓` or `N new message(s) (click) ↓` by default, other endings with other settings (review-cl5b SHOULD-1). So
/// a whole look of the main conversation with the spinner there and no scrolled marker anywhere proves it. An idle lead
/// draws no spinner: the proof comes from its turns. A whole look that shows the marker, or another conversation, says
/// the flow may be off its bottom (`showsOffBottom`, review-cl5b MUST-1).
public enum ClaudeLeadRegion {
  /// What one look says.
  public enum Reading: Sendable, Equatable {
    /// Claude is mid-frame: no reading at all (review-cl5d S3).
    case redrawing
    /// No input box Corc can vouch for.
    case unusable
    /// The lead rows, and whether the look proves the flow sits at its bottom.
    case lead(rows: [String], showsFlowBottom: Bool)
  }

  /// The most rows under the box's bottom rule: V1o saw 5 at 120x40 (status, mode line, a blank, two agents) and 6
  /// with three agents at 58x24. A box found higher than that is not the one Claude draws at its prompt.
  public static let maxRowsUnderBox = 12
  /// The most continuation rows a tip under the spinner wraps to (V1o 58x24: two).
  static let maxTipContinuationRows = 4
  /// The glyphs Claude's spinner turns through (V1o, V1p).
  static let spinnerGlyphs: Set<Character> = ["·", "✢", "✳", "✶", "✻", "✽", "*"]
  /// A tip's first row under the spinner starts with this, then blanks (a no-break space among them), then `Tip:`.
  static let tipBranch = "  ⎿"
  /// A tip's wrapped rows start with exactly this indent, then text.
  static let tipIndent = "     "
  /// The scrolled marker's words in every form Claude 2.1.303 draws: `Jump to bottom (click) ↓` (macOS, the default
  /// `scroll:bottom` binding, mouse clicks on, a mouse event seen), `Jump to bottom: fn+↓ to scroll`, `Jump to bottom
  /// (<binding>) ↓`, `Jump to bottom ↓`, the words alone in a narrow pane, and the same forms of `N new message(s)`
  /// (review-cl5b SHOULD-1). A reply that says "3 new messages" reads as the marker too: fail closed.
  static let scrolledMarkerWords = "Jump to bottom"
  static let newMessagesPattern = #"\b\d+ new messages?\b"#

  public static func read(_ screen: PaneScreen) -> Reading {
    guard !screen.isRedrawing else { return .redrawing }
    guard screen.isAlternateScreen, let view = screen.view, view.ptyColumns == view.columns, view.ptyRows == view.rows,
      screen.rows.count == view.rows
    else { return .unusable }
    let rows = screen.rows
    guard let box = ClaudeViewReader.inputBox(rows), box.top < screen.cursorRow, screen.cursorRow < box.bottom,
      rows.count - 1 - box.bottom <= maxRowsUnderBox
    else { return .unusable }
    return .lead(rows: Array(rows[...box.bottom]), showsFlowBottom: showsFlowBottom(screen, top: box.top))
  }

  /// The whole look shows the main conversation (no `@name` label, `⏺ main` or no list), no scrolled marker, and the
  /// lead's spinner on the flow's last row or right above a tip block that ends there.
  static func showsFlowBottom(_ screen: PaneScreen, top: Int) -> Bool {
    let rows = screen.rows
    guard !showsOffBottom(screen) else { return false }
    var index = top - 2
    var continuations = 0
    while index >= 0, isTipContinuation(rows[index]), continuations < maxTipContinuationRows {
      index -= 1
      continuations += 1
    }
    if index >= 0, isTipStart(rows[index]) {
      index -= 1
    } else if continuations > 0 {
      return false
    }
    return index >= 0 && isSpinner(rows[index])
  }

  /// A whole look that says the flow may be off its bottom, or another conversation shows: Claude's scrolled marker
  /// anywhere, or a view that is not the main conversation (a teammate's, or one Corc can't place). Such a look
  /// ends the proof of the bottom (review-cl5b MUST-1): Claude may not follow its output back down on its own — with
  /// auto-scroll off, after a starved read, after a round trip through a teammate's view by keys proven harmless.
  static func showsOffBottom(_ screen: PaneScreen) -> Bool {
    guard !showsScrolledMarker(screen.rows) else { return true }
    switch ClaudeViewReader.read(screen, hasAgents: false, isProvenLayout: true) {
    case .main, .noList: return false
    case .teammate, .unclear, .notFullScreen: return true
    }
  }

  /// Claude's scrolled marker shows on the row Claude draws it on: the flow's last row, two above the box's top rule
  /// (V1o V1, lane-v1p Z6). Text of a reply or an agent's description that reads like the marker, on any other row,
  /// is none (CT-176: the words say the owner scrolled).
  static func showsScrolledMarkerOnFlowRow(_ screen: PaneScreen) -> Bool {
    guard let box = ClaudeViewReader.inputBox(screen.rows), box.top >= 2 else { return false }
    return showsScrolledMarker([screen.rows[box.top - 2]])
  }

  /// The owner scrolled the main conversation: the marker on its own row, on a look of the main view. A teammate's
  /// view that shows the marker is none (its scroll is not the lead's); that view has its own hold.
  static func showsScrolledMainView(_ screen: PaneScreen) -> Bool {
    guard showsScrolledMarkerOnFlowRow(screen) else { return false }
    switch ClaudeViewReader.read(screen, hasAgents: false, isProvenLayout: true) {
    case .main, .noList: return true
    case .teammate, .unclear, .notFullScreen: return false
    }
  }

  /// Claude's scrolled marker shows on a row, in any of its forms (`scrolledMarkerWords`, `newMessagesPattern`).
  static func showsScrolledMarker(_ rows: [String]) -> Bool {
    rows.contains { row in
      row.contains(scrolledMarkerWords) || row.range(of: newMessagesPattern, options: .regularExpression) != nil
    }
  }

  /// A tip's wrapped row: exactly `tipIndent` (five blanks), then text — never a centered marker's long indent.
  static func isTipContinuation(_ row: String) -> Bool {
    row.hasPrefix(tipIndent) && row.dropFirst(tipIndent.count).first.map { !$0.isWhitespace } == true
  }

  /// A tip's first row: `  ⎿`, blanks, `Tip:` (`  ⎿ \u{00A0}Tip: Start with small features…`, V1o, V1p).
  static func isTipStart(_ row: String) -> Bool {
    guard row.hasPrefix(tipBranch) else { return false }
    let rest = row.dropFirst(tipBranch.count)
    return rest.first?.isWhitespace == true && rest.drop(while: \.isWhitespace).hasPrefix("Tip:")
  }

  /// Claude's spinner row: a spinner glyph, a blank, one word, `…`, then nothing or ` (…)` — `✢ Slithering… (1s · ↓ 83
  /// tokens)`, `✻ Enchanting…`. A finished turn's line (`✻ Worked for 1m 3s`) and a tool row are not it.
  static func isSpinner(_ row: String) -> Bool {
    guard let glyph = row.first, spinnerGlyphs.contains(glyph) else { return false }
    let afterGlyph = row.dropFirst()
    guard afterGlyph.first == " " else { return false }
    let word = afterGlyph.dropFirst().prefix { $0.isLetter }
    guard !word.isEmpty else { return false }
    let rest = afterGlyph.dropFirst(1 + word.count)
    guard rest.first == "…" else { return false }
    let tail = rest.dropFirst()
    return tail.isEmpty || (tail.hasPrefix(" (") && tail.hasSuffix(")"))
  }

  /// What a verdict reads of the lead region of `signals`' pane, from `screen` (its view's snapshot): a Claude pane
  /// whose own reported version has a proven layout, resolved for whether that version's scroll inputs are measured
  /// (`SignalSupport.provenScrollInputVersions`). Nil anywhere else — every other Claude version, and a pane that has
  /// reported none yet (the launch's cached `--version` never counts, corc's A2): the byte rule. The bottom proof rests on
  /// where Claude draws its scrolled marker, which no shape on screen can vouch for (lane-anyver P3). Nil too when the
  /// pane's launch registered no team hooks (`Configuration.hasTeamHooks`, the launch's own fact — its `--version`
  /// cache may have read below 2.1.302, stale after an update): the region rule leans on their report hold for a
  /// teammate's notice turn. The one reading both verdict paths make.
  public static func reading(on screen: PaneScreen?, of signals: AgentPaneSignals) -> LeadRegionReading? {
    let version = signals.reportedVersion
    guard signals.provider == .claude, SignalSupport.isProvenLayout(version),
      signals.configuration.hasTeamHooks, let snapshot = screen?.leadRegion
    else { return nil }
    return snapshot.reading(isScrollInputProven: SignalSupport.isProvenScrollInputs(version))
  }
}

/// What a verdict reads of a Claude pane's lead region (cl5b), resolved for its version: the last frame its view drew
/// whole, since when its lead rows stood still, and whether its flow is known to sit at its bottom.
public struct LeadRegionReading: Sendable, Equatable {
  public let drawnThrough: UInt64
  /// When the lead rows last changed; nil when the newest whole look had no box Corc could vouch for.
  public let quietSince: Date?
  public let isAtBottom: Bool
  /// Claude's scrolled marker, on its own row, dropped the proof of the bottom, and no look proved it again since: the
  /// owner scrolled this pane up (CT-176). It changes the words of rule 4's hold, never whether the write holds.
  public let isScrolledUp: Bool

  public init(drawnThrough: UInt64, quietSince: Date?, isAtBottom: Bool, isScrolledUp: Bool = false) {
    self.drawnThrough = drawnThrough
    self.quietSince = quietSince
    self.isAtBottom = isAtBottom
    self.isScrolledUp = isScrolledUp
  }

  /// The lead rows stood still `quiet` seconds at `now`, at a proven bottom, and the view drew every frame the monitor
  /// read (`readThrough`: `TerminalModeTracker.lastFrameSequence`; nil when it read none yet, which never reads quiet).
  public func isQuiet(for quiet: TimeInterval, now: Date, readThrough: UInt64?) -> Bool {
    guard isAtBottom, let quietSince else { return false }
    // No frame read yet says nothing of what the view drew: fail closed (review-cl5b MUST-2).
    guard let readThrough, drawnThrough >= readThrough else { return false }
    return now.timeIntervalSince(quietSince) >= quiet
  }
}
