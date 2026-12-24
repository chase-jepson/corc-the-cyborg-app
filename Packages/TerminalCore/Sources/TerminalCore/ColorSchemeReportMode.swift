import Foundation

/// Whether the program in a pane asked for color-scheme reports (DEC private mode 2031): `CSI ? 2031 h`
/// turns them on, `CSI ? 2031 l` or a full reset (`ESC c`) off. While on, the pane is sent
/// `report(isDark:)` when its terminal's colors switch between dark and light; Claude Code then asks for
/// the background again and re-themes live (themes plan §7, TH4a evidence).
///
/// Reads the output stream only, beside `TerminalColorQueryResponder`. State carries across reads, and
/// only a short parameter list is ever kept.
public struct ColorSchemeReportMode: Sendable {
  private enum State: Sendable {
    case ground
    case escape
    /// After `ESC [`: a `?` makes it DEC private.
    case csiStart
    /// Inside `ESC [ ?`, reading parameters.
    case privateParameters
    /// A sequence this scanner does not track: skip to its final byte.
    case skipping
  }

  private static let escape: UInt8 = 0x1B
  private static let mode = "2031"
  /// Longer parameter lists are not kept (the sequence is ignored).
  private static let maxParameterBytes = 64

  public private(set) var isEnabled = false
  /// How many times a program turned the mode on — a new one after a program that never turned it off
  /// still counts, so the pane can re-note which program asked.
  public private(set) var enableCount = 0
  private var state = State.ground
  private var parameters: [UInt8] = []
  private var isOverlong = false

  public init() {}

  /// `CSI ? 997 ; 1 n` for a dark terminal, `CSI ? 997 ; 2 n` for a light one.
  public static func report(isDark: Bool) -> Data {
    Data("\u{1B}[?997;\(isDark ? 1 : 2)n".utf8)
  }

  public mutating func consume(_ bytes: Data) {
    for byte in bytes { consume(byte) }
  }

  private mutating func consume(_ byte: UInt8) {
    switch state {
    case .ground:
      if byte == Self.escape { state = .escape }
    case .escape:
      switch byte {
      case UInt8(ascii: "["): state = .csiStart
      case UInt8(ascii: "c"):
        isEnabled = false
        state = .ground
      case Self.escape: state = .escape
      default: state = .ground
      }
    case .csiStart:
      if byte == UInt8(ascii: "?") {
        parameters = []
        isOverlong = false
        state = .privateParameters
      } else {
        skip(byte)
      }
    case .privateParameters:
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: ";"):
        if parameters.count < Self.maxParameterBytes { parameters.append(byte) } else { isOverlong = true }
      case UInt8(ascii: "h"), UInt8(ascii: "l"):
        if !isOverlong, names2031 {
          isEnabled = byte == UInt8(ascii: "h")
          if isEnabled { enableCount += 1 }
        }
        state = .ground
      default:
        skip(byte)
      }
    case .skipping:
      skip(byte)
    }
  }

  /// Whether the parameter list names mode 2031.
  private var names2031: Bool {
    String(decoding: parameters, as: UTF8.self).split(separator: ";").contains { $0 == Self.mode }
  }

  /// Stays in `.skipping` until a CSI final byte (0x40–0x7E); an ESC starts over.
  private mutating func skip(_ byte: UInt8) {
    if byte == Self.escape {
      state = .escape
    } else if (0x40...0x7E).contains(byte) {
      state = .ground
    } else {
      state = .skipping
    }
  }
}
