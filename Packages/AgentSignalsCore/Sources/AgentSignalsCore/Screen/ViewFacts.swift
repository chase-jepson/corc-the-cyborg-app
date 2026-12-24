import Foundation

/// A pane's terminal view at the moment its rows were read (lane-prec, blocker 4): its size and its PTY's,
/// where the rows and the cursor stand in SwiftTerm's buffer, and what was last fed to it. Counts and
/// geometry only. It goes into the record of a held write (`ScreenLook`), so one more live miss can name its
/// cause. One rule reads its feed: a Codex pane's frames at a look (`CodexOverlayLook`, CX3).
///
/// SwiftTerm reads a screen row at `yDisp + row` (`getLine(row:)`) and puts the cursor's row at
/// `yBase + y` (`getCursorLocation()`): the two agree only while `topVisibleRow == bufferBase`. On the
/// alternate screen, which has no scrollback, both stay 0 (`ScreenOriginTests` in SwiftTermContract).
public struct ViewFacts: Sendable, Equatable {
  public let columns: Int
  public let rows: Int
  /// The PTY's size as the child sees it (`TIOCGWINSZ`); nil when it could not be read. It follows the
  /// view's after a short quiet period, so the two can differ during a resize.
  public let ptyColumns: Int?
  public let ptyRows: Int?
  /// SwiftTerm's `yDisp` (`getTopVisibleRow()`): the buffer row shown at the top of the view.
  public let topVisibleRow: Int
  /// SwiftTerm's `yBase`: the buffer row the cursor's row counts from. SwiftTerm keeps it private; it is
  /// read as the buffer's line count less the view's rows (`lineCount(atLeast:exists:)`).
  public let bufferBase: Int
  /// The frames the view was handed and took, read with the rows (`ViewFeed`).
  public let feed: ViewFeed.Snapshot
  public let focus: Focus
  /// Seconds from the view's last size change to this look; nil when it never changed, or the reader doesn't know.
  public let secondsSinceSizeChange: TimeInterval?

  /// How long a look after a size change doesn't count (CX8d). The local buffer takes the new height at once, and the CLI redraws only after the PTY hears it, a 0.12 s debounce on: its rows under
  /// the cursor are gone or shifted until then (`LookAcrossResizeTests`). Measured on Codex 0.166.0's own bytes, 87 columns (the first real rotation's PTY tap): the idle box reads again 0.12 s after
  /// the last change, and its last frame comes 0.20 s after. The look's own 1 s quiet rule then runs from that frame: 1.2 s, and 0.3 s to spare.
  public static let redrawSeconds: TimeInterval = 1.5

  /// The look read across a size change, so what it could not read says nothing yet.
  public var isAcrossResize: Bool {
    secondsSinceSizeChange.map { $0 < Self.redrawSeconds } ?? false
  }

  /// Whether the view has the keyboard, and whether the CLI asked to hear it (review SHOULD-3).
  public struct Focus: Sendable, Equatable {
    public let isFirstResponder: Bool
    public let isWindowKey: Bool
    public let isAppActive: Bool
    /// The CLI turned focus reports on (DECSET 1004), as the view's own frames say (`CursorVisibilityTracker`).
    public let isFocusReporting: Bool

    public init(isFirstResponder: Bool, isWindowKey: Bool, isAppActive: Bool, isFocusReporting: Bool) {
      self.isFirstResponder = isFirstResponder
      self.isWindowKey = isWindowKey
      self.isAppActive = isAppActive
      self.isFocusReporting = isFocusReporting
    }
  }

  public init(
    columns: Int, rows: Int, ptyColumns: Int?, ptyRows: Int?, topVisibleRow: Int, bufferBase: Int,
    feed: ViewFeed.Snapshot, focus: Focus, secondsSinceSizeChange: TimeInterval? = nil
  ) {
    self.columns = columns
    self.rows = rows
    self.ptyColumns = ptyColumns
    self.ptyRows = ptyRows
    self.topVisibleRow = topVisibleRow
    self.bufferBase = bufferBase
    self.feed = feed
    self.focus = focus
    self.secondsSinceSizeChange = secondsSinceSizeChange
  }

  /// Every byte fed to the view since it was made.
  public var fedBytes: UInt64 { feed.fedBytes }
  /// Seconds from the view's last feed to this look; nil when nothing was fed yet.
  public var secondsSinceFed: TimeInterval? { feed.secondsSinceFed }

  /// The most rows `lineCount` looks for: far past any scrollback setting.
  static let maxLineCount = 1 << 32

  /// A buffer's line count from a probe that says whether a row exists (SwiftTerm's
  /// `bufferLine(atRow:)`): rows `0..<count` exist and none after them. The search starts at `floor` (the
  /// view's rows) and doubles, then halves: a few dozen probes for any scrollback.
  public static func lineCount(atLeast floor: Int, exists: (Int) -> Bool) -> Int {
    var known = 0
    var bound = max(floor, 1)
    while bound < maxLineCount, exists(bound - 1) {
      known = bound
      bound *= 2
    }
    // Rows below `known` exist; row `bound - 1` does not (or is past the cap).
    var low = known
    var high = bound - 1
    while low < high {
      let middle = low + (high - low) / 2
      if exists(middle) { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
