import Foundation

/// What a pane's terminal shows right now (CT-122): the rows of its screen, top first, as plain text; the
/// cursor's zero-based row and column; whether the CLI shows the cursor; and whether it draws on the
/// alternate (full) screen. The App reads it from the pane's SwiftTerm view, which draws exactly what the
/// owner sees, and its `CursorVisibilityTracker`, fed the same bytes in the same order.
public struct PaneScreen: Sendable, Equatable {
  /// Each row's text up to the terminal's width (the App reads it with TerminalTheming's
  /// `TerminalScreenRows`: a narrowed alternate screen keeps old cells past its edge): a cell nothing was
  /// written to (NUL in SwiftTerm) reads as a space, and trailing spaces are trimmed.
  public let rows: [String]
  public let cursorRow: Int
  public let cursorColumn: Int
  public let isCursorVisible: Bool
  /// The CLI draws on the alternate screen: the rows are its live screen, never scrollback.
  public let isAlternateScreen: Bool
  /// The CLI is in the middle of a frame: synchronized output (`ESC[?2026h`) is on, so the rows may be
  /// half old, half new.
  public let isRedrawing: Bool
  /// The view the rows were read from, for the record of a held write (`ScreenLook`); nil when the reader
  /// has none to give. One rule reads it: a Codex pane's frames in flight (`CodexOverlayLook`, CX3).
  public let view: ViewFacts?
  /// The view's lead region as of this read (cl5b, `ClaudeLeadRegionWatch`), folded in the same main-actor hop that
  /// read these rows; nil when the reader keeps none. The region rule reads it (`ClaudeLeadRegion.reading(on:of:)`).
  public let leadRegion: ClaudeLeadRegionWatch.Snapshot?

  public init(
    rows: [String], cursorRow: Int, cursorColumn: Int, isCursorVisible: Bool, isAlternateScreen: Bool,
    isRedrawing: Bool = false, view: ViewFacts? = nil, leadRegion: ClaudeLeadRegionWatch.Snapshot? = nil
  ) {
    self.rows = rows.map(Self.plainRow)
    self.cursorRow = cursorRow
    self.cursorColumn = cursorColumn
    self.isCursorVisible = isCursorVisible
    self.isAlternateScreen = isAlternateScreen
    self.isRedrawing = isRedrawing
    self.view = view
    self.leadRegion = leadRegion
  }

  /// The same screen with `leadRegion` as its lead region.
  public func with(leadRegion: ClaudeLeadRegionWatch.Snapshot?) -> PaneScreen {
    PaneScreen(
      rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn, isCursorVisible: isCursorVisible,
      isAlternateScreen: isAlternateScreen, isRedrawing: isRedrawing, view: view, leadRegion: leadRegion)
  }

  private static func plainRow(_ text: String) -> String {
    var row = text.replacingOccurrences(of: "\u{0}", with: " ")
    while row.last == " " { row.removeLast() }
    return row
  }
}

/// Whether a CLI shows its text cursor, from its PTY output: the last `ESC[?25h` (show) or `ESC[?25l`
/// (hide) wins, and a full reset (`ESC c`) shows it. Escape sequences can split across reads; the parser
/// state carries over. Codex hides the cursor while a list or a dialog covers its input box (CT-122).
/// The same frames say whether the CLI asked for focus reports (DECSET 1004), for the record of a held
/// write (lane-prec review SHOULD-3); a full reset turns them off.
public struct CursorVisibilityTracker: Sendable, Equatable {
  /// A terminal starts with its cursor shown.
  public private(set) var isCursorVisible = true
  /// A terminal starts with focus reports off.
  public private(set) var isFocusReporting = false
  private var parser = Parser.ground
  private var parameters: [UInt8] = []

  /// The longest CSI parameter string kept; a longer one is not a cursor mode.
  static let maxParameterBytes = 32

  public init() {}

  public func feeding(_ bytes: some Sequence<UInt8>) -> CursorVisibilityTracker {
    var next = self
    for byte in bytes { next.consume(byte) }
    return next
  }

  private enum Parser: Sendable, Equatable {
    case ground
    case escape
    case csi
    /// OSC, DCS, APC, PM, SOS: a string ended by BEL or ESC `\`.
    case string
    case stringEscape
  }

  private mutating func consume(_ byte: UInt8) {
    // CAN and SUB abort any sequence (ECMA-48).
    if parser != .ground, byte == 0x18 || byte == 0x1A {
      parser = .ground
      return
    }
    switch parser {
    case .ground:
      if byte == 0x1B { parser = .escape }
    case .escape:
      switch byte {
      case UInt8(ascii: "["):
        parser = .csi
        parameters = []
      case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
        parser = .string
      case UInt8(ascii: "c"):
        isCursorVisible = true
        isFocusReporting = false
        parser = .ground
      case 0x20...0x2F, 0x1B:
        break  // an intermediate byte: the sequence goes on; a second ESC starts it over
      default:
        parser = .ground
      }
    case .csi:
      if byte == 0x1B {
        parser = .escape
      } else if (0x40...0x7E).contains(byte) {
        parser = .ground
        finishCSI(final: byte)
      } else if parameters.count < Self.maxParameterBytes {
        parameters.append(byte)
      }
    case .string:
      if byte == 0x07 { parser = .ground } else if byte == 0x1B { parser = .stringEscape }
    case .stringEscape:
      if byte == UInt8(ascii: "\\") {
        parser = .ground
      } else {
        parser = .escape
        consume(byte)
      }
    }
  }

  private mutating func finishCSI(final: UInt8) {
    guard parameters.first == UInt8(ascii: "?"), final == UInt8(ascii: "h") || final == UInt8(ascii: "l") else {
      return
    }
    let modes = String(decoding: parameters.dropFirst(), as: UTF8.self).split(separator: ";")
    if modes.contains("25") { isCursorVisible = final == UInt8(ascii: "h") }
    if modes.contains("1004") { isFocusReporting = final == UInt8(ascii: "h") }
  }
}
