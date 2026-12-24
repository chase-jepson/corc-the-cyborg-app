import Foundation

/// The few TOML pieces a Codex trust entry needs (`CodexProjectTrust`), read on Unicode scalars (a quote
/// followed by a combining mark is still a quote):
/// - the config's top-level lines — every line that does not start inside a multi-line string, a
///   multi-line array or a multi-line inline table (TOML 1.1, which Codex parses);
/// - a dotted key of bare, basic ("…") and literal ('…') parts;
/// - a basic or literal string value. Any escape but `\"`, `\\`, `\t`, `\n`, `\r`, `\b`, `\f`, `\uXXXX`
///   and `\UXXXXXXXX` is refused.
/// Anything it can't read for sure gives nil: the caller counts that as untrusted.
enum TrustTOML {
  typealias Scalars = ArraySlice<Unicode.Scalar>

  private enum Mode {
    case none
    case basic
    case literal
    case multiBasic
    case multiLiteral
  }

  /// The top-level lines of `text`, comments and line ends included. nil when a string or a bracket is
  /// left open, or a one-line string runs past its line.
  static func topLevelLines(_ text: String) -> [Scalars]? {
    let scalars = Array(text.unicodeScalars)
    var lines: [Scalars] = []
    var mode = Mode.none
    var depth = 0
    var index = 0
    var lineStart = 0
    var isTopLevel = true
    var isHeader = startsWithBracket(scalars, from: 0)
    var isComment = false
    while index < scalars.count {
      let scalar = scalars[index]
      if scalar == "\n" {
        if mode == .basic || mode == .literal { return nil }
        if isTopLevel { lines.append(scalars[lineStart..<index]) }
        index += 1
        lineStart = index
        isComment = false
        isTopLevel = mode == .none && depth == 0
        isHeader = isTopLevel && startsWithBracket(scalars, from: index)
        continue
      }
      if isComment {
        index += 1
        continue
      }
      switch mode {
      case .none:
        if scalar == "#" {
          isComment = true
        } else if scalar == "\"" || scalar == "'" {
          let run = quoteRun(scalars, at: index)
          if run >= 3 {
            mode = scalar == "\"" ? .multiBasic : .multiLiteral
            index += 3
            continue
          }
          if run == 2 {
            index += 2  // an empty string
            continue
          }
          mode = scalar == "\"" ? .basic : .literal
        } else if !isHeader, scalar == "[" || scalar == "{" {
          depth += 1
        } else if !isHeader, scalar == "]" || scalar == "}" {
          depth -= 1
          if depth < 0 { return nil }
        }
      case .basic:
        if scalar == "\\" {
          guard index + 1 < scalars.count, scalars[index + 1] != "\n" else { return nil }
          index += 2
          continue
        }
        if scalar == "\"" { mode = .none }
      case .literal:
        if scalar == "'" { mode = .none }
      case .multiBasic, .multiLiteral:
        let quote: Unicode.Scalar = mode == .multiBasic ? "\"" : "'"
        if mode == .multiBasic, scalar == "\\" {
          index += 2
          continue
        }
        if scalar == quote {
          let run = quoteRun(scalars, at: index)
          if run >= 3 {
            // Up to two quotes before the closing three belong to the string.
            mode = .none
            index += run
            continue
          }
        }
      }
      index += 1
    }
    guard mode == .none, depth == 0 else { return nil }
    if isTopLevel, lineStart < scalars.count { lines.append(scalars[lineStart..<scalars.count]) }
    return lines
  }

  /// `text` without the spaces, tabs and carriage returns around it.
  static func trimmed(_ text: Scalars) -> Scalars {
    let isBlank = { (scalar: Unicode.Scalar) in scalar == " " || scalar == "\t" || scalar == "\r" }
    guard let first = text.firstIndex(where: { !isBlank($0) }), let last = text.lastIndex(where: { !isBlank($0) })
    else { return text[text.endIndex...] }
    return text[first...last]
  }

  /// Nothing but a comment (or nothing) is left.
  static func isEnd(_ text: Scalars) -> Bool {
    let rest = trimmed(text)
    return rest.isEmpty || rest.first == "#"
  }

  static func keyPath(_ text: Scalars) -> (path: [String], rest: Scalars)? {
    var rest = text.drop { $0 == " " || $0 == "\t" }
    var path: [String] = []
    while true {
      if rest.first == "\"" || rest.first == "'" {
        guard let part = string(rest) else { return nil }
        path.append(part.text)
        rest = part.rest
      } else {
        let bare = rest.prefix { $0.isASCII && (isLetterOrDigit($0) || $0 == "_" || $0 == "-") }
        guard !bare.isEmpty else { return nil }
        path.append(String(String.UnicodeScalarView(bare)))
        rest = rest.dropFirst(bare.count)
      }
      rest = rest.drop { $0 == " " || $0 == "\t" }
      guard rest.first == "." else { return (path, rest) }
      rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" }
    }
  }

  static func string(_ text: Scalars) -> (text: String, rest: Scalars)? {
    guard let quote = text.first, quote == "\"" || quote == "'" else { return nil }
    var result = String.UnicodeScalarView()
    var index = text.index(after: text.startIndex)
    while index < text.endIndex {
      let scalar = text[index]
      if scalar == quote { return (String(result), text[text.index(after: index)...]) }
      if quote == "\"", scalar == "\\" {
        guard let (decoded, next) = escape(text, after: index) else { return nil }
        result.append(decoded)
        index = next
        continue
      }
      result.append(scalar)
      index = text.index(after: index)
    }
    return nil
  }

  private static func escape(_ text: Scalars, after backslash: Int) -> (Unicode.Scalar, Int)? {
    let start = backslash + 1
    guard start < text.endIndex else { return nil }
    let simple: [Unicode.Scalar: Unicode.Scalar] = [
      "\"": "\"", "\\": "\\", "t": "\t", "n": "\n", "r": "\r", "b": "\u{08}", "f": "\u{0C}",
    ]
    if let decoded = simple[text[start]] { return (decoded, start + 1) }
    let width = text[start] == "u" ? 4 : text[start] == "U" ? 8 : 0
    let end = start + 1 + width
    guard width > 0, end <= text.endIndex else { return nil }
    let hex = String(String.UnicodeScalarView(text[(start + 1)..<end]))
    guard hex.count == width, let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else { return nil }
    return (scalar, end)
  }

  private static func quoteRun(_ scalars: [Unicode.Scalar], at index: Int) -> Int {
    var end = index
    while end < scalars.count, scalars[end] == scalars[index] { end += 1 }
    return end - index
  }

  private static func startsWithBracket(_ scalars: [Unicode.Scalar], from index: Int) -> Bool {
    scalars[index...].first { $0 != " " && $0 != "\t" } == "["
  }

  private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
    ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
  }
}
