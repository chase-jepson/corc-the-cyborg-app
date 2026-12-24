import Foundation

/// Tells a pane's output that can change what is on screen from output that cannot: cursor moves,
/// SGR-only bytes, mode set/reset, OSC title/color/hyperlink strings, charset shifts, bells, device
/// queries. Idle TUIs send the second kind on their own — Codex 0.157.1 answers every focus report
/// with `ESC[?2026h ESC[39m ESC[49m ESC[0m ESC[?2026l`, and Claude with charset/paste-mode/OSC 104
/// bytes — and that must not read as Working.
///
/// Conservative — a false Working is harmless, a false Waiting fires an alert: printable text, line
/// feeds (they can scroll), erase / insert / delete / scroll / repeat / rectangle sequences, alternate
/// screen and reverse-video switches, DCS and APC strings (sixel, kitty graphics), and any string too
/// long to be a title all count as visible, even when they happen to redraw the same thing.
///
/// Stateful across frames, because an escape sequence can be split between two PTY reads. Feed one
/// pane's frames in order to one scanner.
public struct VisibleOutputScanner: Sendable {
  /// Every string also ends on the 8-bit ST (0x9C), as in SwiftTerm's parser, unless that byte
  /// continues a UTF-8 character (Claude's title glyph ✳ is E2 9C B3).
  private enum StringKind: Sendable {
    /// OSC: title, colors, hyperlinks. Ends on BEL or ST.
    case command
    /// DCS: may carry sixel graphics. Ends on ST only.
    case graphicsCapable
    /// APC: may carry kitty graphics. Ends on BEL or ST.
    case applicationProgram
    /// SOS or PM. Ends on ST only.
    case privateMessage

    var endsOnBell: Bool { self == .command || self == .applicationProgram }
    /// A string that may have drawn something counts as visible when it ends.
    var isVisible: Bool { self == .graphicsCapable || self == .applicationProgram }
  }

  private enum State: Sendable {
    case ground
    case escape
    case escapeIntermediate(isHash: Bool)
    case csi
    case string(StringKind)
    case stringEscape(StringKind)
  }

  private static let escapeByte: UInt8 = 0x1B
  private static let bell: UInt8 = 0x07
  private static let eightBitStringTerminator: UInt8 = 0x9C
  /// CAN and SUB abort any sequence in progress.
  private static let cancelBytes: Set<UInt8> = [0x18, 0x1A]
  /// LF, VT, FF — each can scroll the screen.
  private static let visibleControls: Set<UInt8> = [0x0A, 0x0B, 0x0C]
  /// ESC-final bytes that change the screen: IND, NEL, RI (scroll), RIS (full reset).
  private static let visibleEscapeFinals: Set<UInt8> = Set("DEMc".utf8)
  /// CSI finals that change the screen: ICH, ED, EL, IL, DL, DCH, SU, SD, ECH, REP.
  private static let visibleCSIFinals: Set<UInt8> = Set("@JKLMPSTXb".utf8)
  /// CSI intermediates of rectangle / column edits (DECFRA, DECERA, DECCRA, DECIC, DECDC).
  private static let visibleCSIIntermediates: Set<UInt8> = Set("$'".utf8)
  /// Private modes whose set/reset repaints the screen: DECCOLM (3, clears it), DECSCNM (5), and the
  /// alternate screens.
  private static let visiblePrivateModes: Set<String> = ["3", "5", "47", "1047", "1049"]
  /// Longer than any title or color string; past this a string is treated as visible and dropped,
  /// so an unterminated one cannot hide output forever.
  private static let maximumStringLength = 8_192
  /// A CSI's parameters are only kept this far (mode numbers are short).
  private static let maximumParameterLength = 64

  private var state: State = .ground
  private var stringLength = 0
  /// UTF-8 continuation bytes still due in the current string's character; kept across frames.
  private var pendingContinuationBytes = 0
  private var csiParameters: [UInt8] = []
  private var csiIntermediates: [UInt8] = []

  public init() {}

  /// True if `bytes` contain anything that can change the visible screen. Always consumes all of
  /// `bytes`, so the parse state stays right for the next frame.
  public mutating func changesVisibleText<Bytes: Sequence>(_ bytes: Bytes) -> Bool where Bytes.Element == UInt8 {
    var isVisible = false
    for byte in bytes where consume(byte) {
      isVisible = true
    }
    return isVisible
  }

  /// Advances the parser by one byte; true if that byte completes something visible.
  private mutating func consume(_ byte: UInt8) -> Bool {
    if Self.cancelBytes.contains(byte) {
      state = .ground
      return false
    }
    switch state {
    case .ground: return consumeGround(byte)
    case .escape: return consumeEscape(byte)
    case .escapeIntermediate(let isHash): return consumeEscapeIntermediate(byte, isHash: isHash)
    case .csi: return consumeCSI(byte)
    case .string(let kind): return consumeString(byte, kind: kind)
    case .stringEscape(let kind):
      if byte == UInt8(ascii: "\\") {
        state = .ground
        return kind.isVisible
      }
      // Not ST: the string ended without a terminator; this ESC starts a new sequence.
      state = .escape
      return consumeEscape(byte)
    }
  }

  private mutating func consumeGround(_ byte: UInt8) -> Bool {
    if byte == Self.escapeByte {
      state = .escape
      return false
    }
    // Printable ASCII and every UTF-8 byte of a non-ASCII character.
    if (0x20...0x7E).contains(byte) || byte >= 0x80 { return true }
    return Self.visibleControls.contains(byte)
  }

  /// A C0 control inside an escape or CSI sequence runs as it would on its own; the sequence goes on.
  private static func isC0(_ byte: UInt8) -> Bool { byte < 0x20 && byte != escapeByte }

  private mutating func consumeEscape(_ byte: UInt8) -> Bool {
    if Self.isC0(byte) { return Self.visibleControls.contains(byte) }
    switch byte {
    case Self.escapeByte:
      return false
    case UInt8(ascii: "["):
      state = .csi
      csiParameters = []
      csiIntermediates = []
      return false
    case UInt8(ascii: "]"):
      return beginString(.command)
    case UInt8(ascii: "P"):
      return beginString(.graphicsCapable)
    case UInt8(ascii: "_"):
      return beginString(.applicationProgram)
    case UInt8(ascii: "X"), UInt8(ascii: "^"):
      return beginString(.privateMessage)
    case 0x20...0x2F:
      state = .escapeIntermediate(isHash: byte == UInt8(ascii: "#"))
      return false
    default:
      state = .ground
      return Self.visibleEscapeFinals.contains(byte)
    }
  }

  private mutating func consumeEscapeIntermediate(_ byte: UInt8, isHash: Bool) -> Bool {
    if Self.isC0(byte) { return Self.visibleControls.contains(byte) }
    if byte == Self.escapeByte {
      state = .escape
      return false
    }
    if (0x20...0x2F).contains(byte) { return false }
    state = .ground
    // `ESC # 8` (DECALN) fills the screen; `ESC ( B` and friends only pick a charset.
    return isHash
  }

  private mutating func consumeCSI(_ byte: UInt8) -> Bool {
    if Self.isC0(byte) { return Self.visibleControls.contains(byte) }
    switch byte {
    case Self.escapeByte:
      state = .escape
      return false
    case 0x30...0x3F:
      if csiParameters.count < Self.maximumParameterLength { csiParameters.append(byte) }
      return false
    case 0x20...0x2F:
      if csiIntermediates.count < Self.maximumParameterLength { csiIntermediates.append(byte) }
      return false
    case 0x40...0x7E:
      state = .ground
      return isVisibleCSI(final: byte)
    default:
      return false
    }
  }

  private func isVisibleCSI(final: UInt8) -> Bool {
    if csiIntermediates.contains(where: Self.visibleCSIIntermediates.contains) { return true }
    // SR (`CSI Ps SP A`) scrolls right; with no intermediate `A` is only a cursor move.
    if csiIntermediates == [UInt8(ascii: " ")], final == UInt8(ascii: "A") { return true }
    if csiParameters.first == UInt8(ascii: "?"), final == UInt8(ascii: "h") || final == UInt8(ascii: "l") {
      let modes = String(decoding: csiParameters.dropFirst(), as: UTF8.self).split(separator: ";")
      return modes.contains { Self.visiblePrivateModes.contains(String($0)) }
    }
    return Self.visibleCSIFinals.contains(final)
  }

  private mutating func beginString(_ kind: StringKind) -> Bool {
    state = .string(kind)
    stringLength = 0
    pendingContinuationBytes = 0
    return false
  }

  /// How many continuation bytes follow a UTF-8 lead byte; 0 for anything else.
  private static func continuationCount(lead byte: UInt8) -> Int {
    switch byte {
    case 0xC2...0xDF: 1
    case 0xE0...0xEF: 2
    case 0xF0...0xF4: 3
    default: 0
    }
  }

  private mutating func consumeString(_ byte: UInt8, kind: StringKind) -> Bool {
    if byte == Self.escapeByte {
      state = .stringEscape(kind)
      return false
    }
    let isContinuation = pendingContinuationBytes > 0 && (0x80...0xBF).contains(byte)
    pendingContinuationBytes = isContinuation ? pendingContinuationBytes - 1 : Self.continuationCount(lead: byte)
    if (byte == Self.eightBitStringTerminator && !isContinuation) || (byte == Self.bell && kind.endsOnBell) {
      state = .ground
      pendingContinuationBytes = 0
      return kind.isVisible
    }
    stringLength += 1
    guard stringLength > Self.maximumStringLength else { return false }
    state = .ground
    return true
  }
}
