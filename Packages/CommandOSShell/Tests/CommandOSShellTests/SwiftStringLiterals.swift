import Foundation

/// The string literals of Swift source, read as their text (review-f1 B11), for scans of what the App
/// writes. Each literal is read whole, from its opening quote to its closing one: single-line, multi-line
/// (`"""`) and raw (`#"…"#`). Escapes are read (`\u{00A0}` is that character), and each interpolation
/// `\(…)` reads as one `placeholder`, however deep its parentheses and whatever strings it holds, so a `%`
/// modulo inside one is never text. Literals joined by `+`, or as `Text("…") + Text("…")`, read as one
/// text. Code outside literals — a `%` modulo after a string, a comment, a regex literal — is never text,
/// and a quote inside a regex literal opens no string (review-hyg8). Works on Unicode scalars, so a quote
/// followed by a combining mark is still a quote.
enum SwiftStringLiterals {
  /// What an interpolation reads as: it stands for a value — a number, or a word.
  static let placeholder = Unicode.Scalar(0xFFFC)!

  /// Every literal's text in `source`, joined literals as one, in order.
  static func texts(in source: String) -> [String] {
    var scanner = Scanner(Array(source.unicodeScalars))
    return scanner.texts()
  }

  private struct Scanner {
    let source: [Unicode.Scalar]
    var index = 0

    init(_ source: [Unicode.Scalar]) {
      self.source = source
    }

    mutating func texts() -> [String] {
      var texts: [String] = []
      while index < source.count {
        if skipComment() || skipRegexLiteral() { continue }
        guard let hashes = literalStart(at: index) else {
          index += 1
          continue
        }
        var text = literal(hashes: hashes)
        while let next = joinedLiteral() { text.unicodeScalars.append(contentsOf: next.unicodeScalars) }
        texts.append(text)
      }
      return texts
    }

    private func scalar(_ offset: Int) -> Unicode.Scalar? {
      index + offset < source.count ? source[index + offset] : nil
    }

    private func starts(_ text: String, at position: Int) -> Bool {
      let scalars = Array(text.unicodeScalars)
      guard position + scalars.count <= source.count else { return false }
      return Array(source[position..<position + scalars.count]) == scalars
    }

    /// The number of `#`s of a literal that opens at `position`, or nil when none opens there.
    private func literalStart(at position: Int) -> Int? {
      var hashes = 0
      while position + hashes < source.count, source[position + hashes] == "#" { hashes += 1 }
      return position + hashes < source.count && source[position + hashes] == "\"" ? hashes : nil
    }

    /// Skips a `//` or a (nested) `/* */` comment at `index`; false when none starts there.
    private mutating func skipComment() -> Bool {
      if starts("//", at: index) {
        while index < source.count, source[index] != "\n" { index += 1 }
        return true
      }
      guard starts("/*", at: index) else { return false }
      var depth = 0
      repeat {
        if starts("/*", at: index) {
          depth += 1
          index += 2
        } else if starts("*/", at: index) {
          depth -= 1
          index += 2
        } else {
          index += 1
        }
      } while depth > 0 && index < source.count
      return true
    }

    /// After a literal: `+` and another literal (spaces, line breaks and comments between them), or
    /// `) + Text(` and one: `Text("72 ") + Text("%")` writes "72 %".
    private mutating func joinedLiteral() -> String? {
      let start = index
      skipSpace()
      let isText = skip(")")
      guard skip("+") else {
        index = start
        return nil
      }
      if isText {
        guard skip("Text"), skip("(") else {
          index = start
          return nil
        }
        _ = skip("verbatim:")
      }
      skipSpace()
      guard let hashes = literalStart(at: index) else {
        index = start
        return nil
      }
      return literal(hashes: hashes)
    }

    /// Past `token` and the space after it; false, and nothing skipped, when `token` is not at `index`.
    private mutating func skip(_ token: String) -> Bool {
      guard starts(token, at: index) else { return false }
      index += token.unicodeScalars.count
      skipSpace()
      return true
    }

    /// Skips a regex literal at `index`: `#/…/#` (any number of `#`s, over lines), or `/…/` on one line
    /// where an operand cannot end (Swift's rule: not after a value, and no space after the opening `/`).
    /// False when none starts there: a `/` after a value is a division.
    private mutating func skipRegexLiteral() -> Bool {
      var hashes = 0
      while index + hashes < source.count, source[index + hashes] == "#" { hashes += 1 }
      guard index + hashes < source.count, source[index + hashes] == "/" else { return false }
      let closing = "/" + String(repeating: "#", count: hashes)
      var end = index + hashes + 1
      if hashes == 0 {
        guard let next = scalar(1), !" \t\n/*=".unicodeScalars.contains(next), isOperandExpected() else { return false }
      }
      while end < source.count {
        if hashes == 0, source[end] == "\n" { return false }
        if starts(closing, at: end) {
          index = end + closing.unicodeScalars.count
          return true
        }
        end += source[end] == "\\" ? 2 : 1
      }
      return false
    }

    /// Whether a value may start at `index`: nothing but space before it, an opening bracket, a comma, an
    /// operator, or a keyword such as `return` — not a name, a number or a closing bracket.
    private func isOperandExpected() -> Bool {
      var position = index - 1
      while position >= 0, source[position].properties.isWhitespace { position -= 1 }
      guard position >= 0 else { return true }
      let last = source[position]
      if "([{,=:;&|^~<>+-*%?".unicodeScalars.contains(last) { return true }
      guard last.properties.isAlphabetic || last == "_" else { return false }
      var word = String.UnicodeScalarView()
      while position >= 0, source[position].properties.isAlphabetic || source[position] == "_" {
        word.insert(source[position], at: word.startIndex)
        position -= 1
      }
      return Self.keywordsBeforeAValue.contains(String(word))
    }

    private static let keywordsBeforeAValue: Set<String> = [
      "return", "case", "in", "try", "await", "throw", "where", "if", "guard", "while", "else",
    ]

    private mutating func skipSpace() {
      while index < source.count {
        if skipComment() { continue }
        guard source[index].properties.isWhitespace else { return }
        index += 1
      }
    }

    /// The literal at `index` (its `#`s counted), read to its closing delimiter; `index` ends past it.
    private mutating func literal(hashes: Int) -> String {
      index += hashes
      let isMultiLine = starts("\"\"\"", at: index)
      index += isMultiLine ? 3 : 1
      let closing = String(repeating: "\"", count: isMultiLine ? 3 : 1) + String(repeating: "#", count: hashes)
      let escape = "\\" + String(repeating: "#", count: hashes)
      var text = String.UnicodeScalarView()
      while index < source.count {
        if starts(closing, at: index) {
          index += closing.unicodeScalars.count
          break
        }
        if starts(escape, at: index) {
          index += escape.unicodeScalars.count
          text.append(contentsOf: escaped().unicodeScalars)
          continue
        }
        // An unclosed single-line literal ends at the line's end.
        if !isMultiLine, source[index] == "\n" { break }
        text.append(source[index])
        index += 1
      }
      return String(text)
    }

    /// The escape after its backslash (and `#`s): an interpolation reads as the placeholder.
    private mutating func escaped() -> String {
      guard let character = scalar(0) else { return "" }
      index += 1
      switch character {
      case "(":
        skipInterpolation()
        return String(SwiftStringLiterals.placeholder)
      case "n": return "\n"
      case "t": return "\t"
      case "r": return "\r"
      case "0": return "\0"
      case "u":
        guard scalar(0) == "{", let end = source[index...].firstIndex(of: "}"),
          let value = UInt32(String(String.UnicodeScalarView(source[(index + 1)..<end])), radix: 16),
          let decoded = Unicode.Scalar(value)
        else { return "u" }
        index = end + 1
        return String(decoded)
      case "\n":
        // A multi-line literal's line continuation.
        return ""
      default:
        return String(character)
      }
    }

    /// Past the `)` that closes an interpolation, skipping the literals and comments inside it.
    private mutating func skipInterpolation() {
      var depth = 1
      while index < source.count, depth > 0 {
        if skipComment() { continue }
        if let hashes = literalStart(at: index) {
          _ = literal(hashes: hashes)
          continue
        }
        if source[index] == "(" { depth += 1 }
        if source[index] == ")" { depth -= 1 }
        index += 1
      }
    }
  }
}

/// "72 %" in what the App writes (corc4, F1: "Context 72%", never "Context 72 %"), in one literal's text:
/// a digit or an interpolation, then any Unicode space or a tab, then %; a format specifier, a space and
/// `%%` (`String(format: "%d %%")`); or a text that starts with the space, appended to a number
/// (`s += " %"`, `Text(n) + Text(" %")`) — unless a format specifier follows (" %d items").
enum PercentSpacing {
  private static let patterns = [
    #"[0-9\x{FFFC}][\p{Zs}\t]+%"#,
    #"%(?:\d+\$)?[-+ 0#']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGaAcCsSp][\p{Zs}\t]+%%"#,
    #"^[\p{Zs}\t]+%(?:%|(?![-+0#']*(?:\d+\$)?[0-9.*]*(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGaAcCsSp]))"#,
  ].map { try! NSRegularExpression(pattern: $0) }

  /// The texts of `source`'s literals that write a space before a %.
  static func spacedPercents(in source: String) -> [String] {
    SwiftStringLiterals.texts(in: source).filter { text in
      patterns.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }
  }
}
