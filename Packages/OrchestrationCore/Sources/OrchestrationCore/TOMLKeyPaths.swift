import Foundation

/// The key paths a TOML document defines — table headers (`[a.b]`, `[[a.b]]`), keys and dotted keys, and
/// the keys of inline tables (inside arrays too) — for a check that only asks whether a table is there
/// (the Codex MED-4 check, review-f2 B11). Values are skipped, never kept.
///
/// Keys are read as TOML 1.1 reads them, as codex-cli 0.157.1 does (lane probe, 2026-10-08): quoted keys
/// are decoded, escapes included (`"\u0063ommandos"` and `"\x63ommandos"` are `commandos`), and inline
/// tables may span lines and end with a comma. Anything else this reader does not understand throws
/// `Malformed`: a caller that must fail closed counts that as "may be there". Values are read only far
/// enough to skip them; a document Codex refuses never starts Codex, so only valid ones need exact paths.
enum TOMLKeyPaths {
  struct Malformed: Error, Equatable {
    /// The scalar offset the reader stopped at.
    let offset: Int
  }

  /// The deepest arrays and inline tables nest: codex-cli 0.157.1 reads 80 and refuses 81 (lane probe,
  /// 2026-10-08). Deeper throws, so a crafted config never runs the reader's recursion off a thread's
  /// 512 KB stack (review-cx: 1000 levels was a SIGBUS).
  static let maximumNesting = 80

  /// Every key path `text` defines, in document order: a header's own path, and each key under its table.
  static func paths(in text: String) throws -> [[String]] {
    var reader = Reader(Array(text.unicodeScalars))
    try reader.document()
    return reader.paths
  }

  private struct Reader {
    let scalars: [Unicode.Scalar]
    var index = 0
    var paths: [[String]] = []
    /// The table the last header opened; keys below it are under it.
    var table: [String] = []
    /// The arrays and inline tables open now.
    var nesting = 0

    init(_ scalars: [Unicode.Scalar]) {
      self.scalars = scalars
    }

    var current: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

    func peek(_ offset: Int) -> Unicode.Scalar? {
      index + offset < scalars.count ? scalars[index + offset] : nil
    }

    var malformed: Malformed { Malformed(offset: index) }

    // MARK: Lines

    mutating func document() throws {
      if current == "\u{FEFF}" { index += 1 }
      while current != nil {
        skipBlanks()
        switch current {
        case nil: return
        case "\n", "\r": try newline()
        case "#": skipComment()
        case "[":
          try header()
          try endOfLine()
        default:
          try keyValue(under: table)
          try endOfLine()
        }
      }
    }

    mutating func header() throws {
      index += 1
      let isArrayOfTables = current == "["
      if isArrayOfTables { index += 1 }
      skipBlanks()
      let path = try key()
      skipBlanks()
      try expect("]")
      if isArrayOfTables { try expect("]") }
      table = path
      paths.append(path)
    }

    mutating func keyValue(under prefix: [String]) throws {
      let path = prefix + (try key())
      skipBlanks()
      try expect("=")
      skipBlanks()
      paths.append(path)
      try value(under: path)
    }

    /// Blanks and at most a comment, then a line end or the end of the document.
    mutating func endOfLine() throws {
      skipBlanks()
      if current == "#" { skipComment() }
      guard current == nil || current == "\n" || current == "\r" else { throw malformed }
    }

    // MARK: Keys

    mutating func key() throws -> [String] {
      var parts = [try simpleKey()]
      while true {
        let before = index
        skipBlanks()
        guard current == "." else {
          index = before
          return parts
        }
        index += 1
        skipBlanks()
        parts.append(try simpleKey())
      }
    }

    mutating func simpleKey() throws -> String {
      switch current {
      case "\"":
        // A multi-line string is never a key.
        guard !(peek(1) == "\"" && peek(2) == "\"") else { throw malformed }
        return try basicString()
      case "'":
        guard !(peek(1) == "'" && peek(2) == "'") else { throw malformed }
        return try literalString()
      default:
        let start = index
        while let scalar = current, Self.isBareKeyScalar(scalar) { index += 1 }
        guard index > start else { throw malformed }
        return String(String.UnicodeScalarView(scalars[start..<index]))
      }
    }

    static func isBareKeyScalar(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar {
      case "A"..."Z", "a"..."z", "0"..."9", "_", "-": true
      default: false
      }
    }

    // MARK: Strings

    mutating func basicString() throws -> String {
      index += 1
      var text = String.UnicodeScalarView()
      while let scalar = current {
        index += 1
        switch scalar {
        case "\"": return String(text)
        case "\\": text.append(try escape())
        case "\n", "\r": throw malformed
        default: text.append(scalar)
        }
      }
      throw malformed
    }

    mutating func escape() throws -> Unicode.Scalar {
      guard let scalar = current else { throw malformed }
      index += 1
      switch scalar {
      case "b": return "\u{08}"
      case "t": return "\t"
      case "n": return "\n"
      case "f": return "\u{0C}"
      case "r": return "\r"
      case "e": return "\u{1B}"
      case "\"": return "\""
      case "\\": return "\\"
      case "x": return try hexScalar(digits: 2)
      case "u": return try hexScalar(digits: 4)
      case "U": return try hexScalar(digits: 8)
      default: throw malformed
      }
    }

    mutating func hexScalar(digits: Int) throws -> Unicode.Scalar {
      var value: UInt32 = 0
      for _ in 0..<digits {
        guard let scalar = current, let digit = Self.hexValue(scalar) else { throw malformed }
        value = value * 16 + digit
        index += 1
      }
      guard let scalar = Unicode.Scalar(value) else { throw malformed }
      return scalar
    }

    static func hexValue(_ scalar: Unicode.Scalar) -> UInt32? {
      switch scalar {
      case "0"..."9": scalar.value - 0x30
      case "a"..."f": scalar.value - 0x61 + 10
      case "A"..."F": scalar.value - 0x41 + 10
      default: nil
      }
    }

    mutating func literalString() throws -> String {
      index += 1
      let start = index
      while let scalar = current, scalar != "'" {
        guard scalar != "\n", scalar != "\r" else { throw malformed }
        index += 1
      }
      guard current == "'" else { throw malformed }
      let text = String(String.UnicodeScalarView(scalars[start..<index]))
      index += 1
      return text
    }

    /// `"""…"""`: an escape (a line-ending backslash too) skips the scalar after it; up to two more
    /// quotes after the closing three belong to the string.
    mutating func skipMultilineBasic() throws {
      index += 3
      while let scalar = current {
        if scalar == "\\" {
          index += 2
          continue
        }
        if scalar == "\"", peek(1) == "\"", peek(2) == "\"" {
          index += 3
          skipUpToTwo("\"")
          return
        }
        index += 1
      }
      throw malformed
    }

    /// `'''…'''`: no escapes.
    mutating func skipMultilineLiteral() throws {
      index += 3
      while let scalar = current {
        if scalar == "'", peek(1) == "'", peek(2) == "'" {
          index += 3
          skipUpToTwo("'")
          return
        }
        index += 1
      }
      throw malformed
    }

    mutating func skipUpToTwo(_ quote: Unicode.Scalar) {
      for _ in 0..<2 where current == quote { index += 1 }
    }

    // MARK: Values

    /// Skips one value; an inline table's keys (in an array too) are paths under `path`.
    mutating func value(under path: [String]) throws {
      switch current {
      case "\"":
        if peek(1) == "\"", peek(2) == "\"" { try skipMultilineBasic() } else { _ = try basicString() }
      case "'":
        if peek(1) == "'", peek(2) == "'" { try skipMultilineLiteral() } else { _ = try literalString() }
      case "[": try array(under: path)
      case "{": try inlineTable(under: path)
      default: try scalar()
      }
    }

    /// A number, a boolean or a date and time: up to a line end, a comment or a separator.
    mutating func scalar() throws {
      let start = index
      while let scalar = current, !Self.endsScalar(scalar) { index += 1 }
      guard index > start else { throw malformed }
    }

    static func endsScalar(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar {
      case "\n", "\r", "#", ",", "]", "}", "\"", "'", "[", "{", "=": true
      default: false
      }
    }

    mutating func array(under path: [String]) throws {
      index += 1
      try nest()
      defer { nesting -= 1 }
      while true {
        try skipSpace()
        if current == "]" {
          index += 1
          return
        }
        try value(under: path)
        try skipSpace()
        switch current {
        case ",": index += 1
        case "]":
          index += 1
          return
        default: throw malformed
        }
      }
    }

    /// TOML 1.1: it may span lines and end with a comma.
    mutating func inlineTable(under path: [String]) throws {
      index += 1
      try nest()
      defer { nesting -= 1 }
      while true {
        try skipSpace()
        if current == "}" {
          index += 1
          return
        }
        try keyValue(under: path)
        try skipSpace()
        switch current {
        case ",": index += 1
        case "}":
          index += 1
          return
        default: throw malformed
        }
      }
    }

    /// One more array or inline table open; deeper than `maximumNesting` throws.
    mutating func nest() throws {
      guard nesting < TOMLKeyPaths.maximumNesting else { throw malformed }
      nesting += 1
    }

    // MARK: Space

    mutating func expect(_ scalar: Unicode.Scalar) throws {
      guard current == scalar else { throw malformed }
      index += 1
    }

    mutating func skipBlanks() {
      while current == " " || current == "\t" { index += 1 }
    }

    mutating func skipComment() {
      while let scalar = current, scalar != "\n", scalar != "\r" { index += 1 }
    }

    /// LF or CRLF; a lone CR is not a line end.
    mutating func newline() throws {
      if current == "\r" {
        index += 1
        guard current == "\n" else { throw malformed }
      }
      index += 1
    }

    /// Blanks, line ends and comments, inside an array or an inline table.
    mutating func skipSpace() throws {
      while true {
        skipBlanks()
        switch current {
        case "\n", "\r": try newline()
        case "#": skipComment()
        default: return
        }
      }
    }
  }
}
