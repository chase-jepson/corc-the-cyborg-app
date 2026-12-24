import Foundation

/// Text clean-up for what goes in (the question) and what comes back (the reply).
enum CorcText {
  /// `text` with every control, format (bidi, zero-width, joiner, BOM), private-use or unassigned
  /// character and U+FFFD removed. A tab becomes a space; with `keepingNewlines`, a line break (also
  /// `\r\n`, `\r`, U+2028, U+2029) becomes `\n`, else a space.
  static func withoutControlCharacters(_ text: String, keepingNewlines: Bool) -> String {
    let lineBreak: Unicode.Scalar = keepingNewlines ? "\n" : " "
    var out = String.UnicodeScalarView()
    var previousWasCR = false
    for scalar in text.unicodeScalars {
      defer { previousWasCR = scalar == "\r" }
      switch scalar {
      case "\n":
        if !previousWasCR { out.append(lineBreak) }
      case "\r", "\u{2028}", "\u{2029}":
        out.append(lineBreak)
      case "\t":
        out.append(" ")
      default:
        if !isDropped(scalar) { out.append(scalar) }
      }
    }
    return String(out)
  }

  private static func isDropped(_ scalar: Unicode.Scalar) -> Bool {
    if scalar == "\u{FFFD}" { return true }
    switch scalar.properties.generalCategory {
    case .control, .format, .privateUse, .surrogate, .unassigned: return true
    default: return false
    }
  }
}
