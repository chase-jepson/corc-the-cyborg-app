import Foundation

/// A terminal's default text and background colors, as 16-bit-per-channel RGB — the form an
/// `OSC 10/11` color report uses (`rgb:rrrr/gggg/bbbb`).
public struct TerminalColors: Sendable, Equatable {
  public struct RGB: Sendable, Equatable {
    public let red: UInt16
    public let green: UInt16
    public let blue: UInt16

    public init(red: UInt16, green: UInt16, blue: UInt16) {
      self.red = red
      self.green = green
      self.blue = blue
    }

    var report: String {
      String(format: "rgb:%04x/%04x/%04x", red, green, blue)
    }
  }

  public let foreground: RGB
  public let background: RGB

  public init(foreground: RGB, background: RGB) {
    self.foreground = foreground
    self.background = background
  }

  /// What a Corc pane's terminal view shows and reports: SwiftTerm 1.18.0's
  /// `Color.defaultForeground` / `defaultBackground` (gray `8a3d` on black). The app never changes
  /// them, in light or dark appearance. Pinned against a real `TerminalView` in SwiftTermContract.
  public static let swiftTermDefaults = TerminalColors(
    foreground: RGB(red: 0x8A3D, green: 0x8A3D, blue: 0x8A3D),
    background: RGB(red: 0x0000, green: 0x0000, blue: 0x0000))

  /// A 0...1 color component as 16 bits (out-of-range values are clamped).
  public static func component16(unit: Double) -> UInt16 {
    UInt16((min(max(unit, 0), 1) * Double(UInt16.max)).rounded())
  }
}

/// Answers a program's "what are your colors?" queries — `OSC 10 ; ?` (text) and `OSC 11 ; ?`
/// (background) — straight from the PTY read loop, whether or not a terminal view exists yet.
///
/// Why: codex-cli 0.157.1 asks at start and never draws when the answers come later than ~0.3 s
/// (measured 2026-09-27: answered within 0.2 s it draws; at 0.5 s or later it stays blank, ignoring
/// Ctrl-C). A pane's view is built and fed on the main thread, often later than that. The view may
/// answer again once it sees the query; codex ignores the repeat (verified live).
///
/// Reads the output stream only — it never changes what the view receives. State carries across
/// reads, so a query split between two reads is answered once, when it completes — with the colors the
/// source holds at that moment (a theme switch reaches panes that are already running).
public struct TerminalColorQueryResponder: Sendable {
  private enum State: Sendable {
    case ground
    case escape
    /// Inside `ESC ]`, reading the numeric code.
    case code
    /// After `ESC ] <code> ;`, reading the payload.
    case payload
    /// An ESC inside an OSC: `\` ends it (ST); anything else aborts it.
    case stringEscape
  }

  private static let escape: UInt8 = 0x1B
  private static let bell: UInt8 = 0x07
  /// Longer codes are not 10 or 11; longer payloads are not `?`. Only this much is ever kept.
  private static let maxCodeDigits = 3
  private static let maxPayloadBytes = 2

  private let source: LiveTerminalColors
  private var state = State.ground
  private var code: [UInt8] = []
  private var payload: [UInt8] = []
  private var isOverlong = false

  /// Always answers `colors`.
  public init(colors: TerminalColors) {
    source = LiveTerminalColors(colors)
  }

  /// Answers whatever `source` holds when a query completes.
  public init(source: LiveTerminalColors) {
    self.source = source
  }

  /// The replies to every color query that completes in `bytes`, in order (empty when none).
  public mutating func replies(to bytes: Data) -> Data {
    var replies = Data()
    for byte in bytes {
      if let reply = consume(byte) { replies.append(reply) }
    }
    return replies
  }

  private mutating func consume(_ byte: UInt8) -> Data? {
    switch state {
    case .ground:
      if byte == Self.escape { state = .escape }
    case .escape:
      if byte == UInt8(ascii: "]") {
        beginOSC()
      } else if byte != Self.escape {
        state = .ground
      }
    case .code:
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"):
        if code.count < Self.maxCodeDigits { code.append(byte) } else { isOverlong = true }
      case UInt8(ascii: ";"): state = .payload
      case Self.bell: return finishOSC(terminator: [Self.bell])
      case Self.escape: state = .stringEscape
      default: isOverlong = true
      }
    case .payload:
      switch byte {
      case Self.bell: return finishOSC(terminator: [Self.bell])
      case Self.escape: state = .stringEscape
      default:
        if payload.count < Self.maxPayloadBytes { payload.append(byte) } else { isOverlong = true }
      }
    case .stringEscape:
      if byte == UInt8(ascii: "\\") { return finishOSC(terminator: [Self.escape, byte]) }
      if byte == UInt8(ascii: "]") {
        beginOSC()
      } else {
        state = byte == Self.escape ? .escape : .ground
      }
    }
    return nil
  }

  private mutating func beginOSC() {
    state = .code
    code = []
    payload = []
    isOverlong = false
  }

  /// The report for a complete `OSC 10;?` or `OSC 11;?`, ended the way the query was.
  private mutating func finishOSC(terminator: [UInt8]) -> Data? {
    state = .ground
    guard !isOverlong, payload == [UInt8(ascii: "?")] else { return nil }
    let color: TerminalColors.RGB
    let colors = source.colors
    switch String(decoding: code, as: UTF8.self) {
    case "10": color = colors.foreground
    case "11": color = colors.background
    default: return nil
    }
    var reply = Data([Self.escape, UInt8(ascii: "]")])
    reply.append(contentsOf: Array("\(String(decoding: code, as: UTF8.self));\(color.report)".utf8))
    reply.append(contentsOf: terminator)
    return reply
  }
}
