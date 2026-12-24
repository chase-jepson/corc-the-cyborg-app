import Foundation

/// Tracks the terminal facts the at-prompt rule and the guarded Enter need from a pane's PTY output
/// (§3.4 rule 4, §3.5, S1 #6): whether bracketed paste mode is on (`ESC[?2004h` / `ESC[?2004l`),
/// when visible output last came, and the recent visible text (to find a paste's echo). Escape
/// sequences can split across reads; the parser state carries over.
///
/// Visible output = printable text, and erase / insert / delete operations. Mode switches, cursor
/// moves, colors, terminal queries (DA, DSR, kitty keyboard) and OSC strings (titles, color queries)
/// are not visible output. A full reset (`ESC c`) turns paste mode off.
public struct TerminalModeTracker: Sendable, Equatable {
  /// Unknown at start counts as off: a pane that never turned paste mode on gets no paste.
  public private(set) var isBracketedPasteOn: Bool = false
  public private(set) var lastVisibleOutputAt: Date?
  /// Counts every visible output; a mark compares against it.
  public private(set) var visibleOutputCount: UInt64 = 0
  /// Every printable byte seen so far, counted; `recentText` keeps the newest of them.
  public private(set) var visibleTextCount: UInt64 = 0
  /// The PTY frame read last, whatever its bytes — a cursor move or a scroll as much as text: the region rule counts
  /// a Claude pane's lead rows only when its view drew through this frame (cl5b, review-cl5d S2). Nil before a
  /// numbered frame.
  public private(set) var lastFrameSequence: UInt64?
  private var recentText: [UInt8] = []
  private var parser = Parser.ground
  private var sequence: [UInt8] = []

  /// The longest escape sequence kept; anything longer is dropped as not ours to read.
  static let maxSequenceBytes = 256
  /// How much recent visible text is kept for echo checks.
  static let maxRecentTextBytes = 64 * 1024

  public init() {}

  /// A point in the output stream: "has anything visible shown since here?"
  public struct Mark: Sendable, Equatable {
    let count: UInt64
    let textCount: UInt64
  }

  public var mark: Mark { Mark(count: visibleOutputCount, textCount: visibleTextCount) }

  /// The printable text shown since `mark` (escape sequences and control bytes removed). Nil when
  /// more text than `maxRecentTextBytes` came since: Corc cannot tell what showed.
  public func visibleText(since mark: Mark) -> String? {
    let oldest = visibleTextCount - UInt64(recentText.count)
    guard mark.textCount >= oldest, mark.textCount <= visibleTextCount else { return nil }
    return String(decoding: recentText[Int(mark.textCount - oldest)...], as: UTF8.self)
  }

  public func hasVisibleOutput(since mark: Mark) -> Bool {
    visibleOutputCount > mark.count
  }

  /// True when no visible output came in the `quiet` seconds before `now`.
  public func isQuiet(for quiet: TimeInterval, now: Date) -> Bool {
    guard let last = lastVisibleOutputAt else { return true }
    return now.timeIntervalSince(last) >= quiet
  }

  /// `sequence`: the PTY frame these bytes came in, when known (`lastFrameSequence`).
  public func feeding(_ bytes: Data, at time: Date, sequence: UInt64? = nil) -> TerminalModeTracker {
    var next = self
    if let sequence { next.lastFrameSequence = sequence }
    var sawVisible = false
    for byte in bytes {
      if next.consume(byte) { sawVisible = true }
    }
    if sawVisible {
      next.visibleOutputCount += 1
      next.lastVisibleOutputAt = time
    }
    if next.recentText.count > Self.maxRecentTextBytes {
      next.recentText.removeFirst(next.recentText.count - Self.maxRecentTextBytes)
    }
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

  /// Feeds one byte; true when it was visible output.
  private mutating func consume(_ byte: UInt8) -> Bool {
    // CAN and SUB abort any sequence (ECMA-48), as terminals do (review #7).
    if parser != .ground, byte == 0x18 || byte == 0x1A {
      parser = .ground
      return false
    }
    switch parser {
    case .ground:
      if byte == 0x1B {
        parser = .escape
        return false
      }
      guard byte >= 0x20, byte != 0x7F else { return false }
      recentText.append(byte)
      visibleTextCount += 1
      return true
    case .escape:
      switch byte {
      case UInt8(ascii: "["):
        parser = .csi
        sequence = []
      case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
        parser = .string
      case UInt8(ascii: "c"):
        isBracketedPasteOn = false
        parser = .ground
      case 0x20...0x2F, 0x1B:
        break  // an intermediate byte: the sequence goes on; a second ESC starts it over
      default:
        parser = .ground
      }
      return false
    case .csi:
      if byte == 0x1B {
        parser = .escape  // ESC inside a CSI drops it and starts a new sequence
        return false
      }
      if (0x40...0x7E).contains(byte) {
        parser = .ground
        return finishCSI(final: byte)
      }
      if sequence.count < Self.maxSequenceBytes { sequence.append(byte) }
      return false
    case .string:
      if byte == 0x07 { parser = .ground } else if byte == 0x1B { parser = .stringEscape }
      return false
    case .stringEscape:
      if byte == UInt8(ascii: "\\") {
        parser = .ground
        return false
      }
      // ESC + anything but `\` ends the string and starts a new escape sequence (an unterminated
      // OSC or DCS cannot swallow the next real sequence).
      parser = .escape
      return consume(byte)
    }
  }

  /// Applies a finished CSI sequence; true when it changes what is on screen.
  private mutating func finishCSI(final: UInt8) -> Bool {
    let isPrivate = sequence.first == UInt8(ascii: "?")
    if isPrivate, final == UInt8(ascii: "h") || final == UInt8(ascii: "l") {
      let parameters = String(decoding: sequence.dropFirst(), as: UTF8.self).split(separator: ";")
      if parameters.contains("2004") { isBracketedPasteOn = final == UInt8(ascii: "h") }
      return false
    }
    // Erase in display / line, erase / insert / delete characters and lines.
    return !isPrivate && "JKXP@LM".utf8.contains(final)
  }
}
