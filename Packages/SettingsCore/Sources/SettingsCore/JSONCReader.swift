import Foundation

/// One top-level value of a VS Code `settings.json`. Arrays and objects are skipped whole: only their
/// presence is kept, never their content (language blocks and profiles can hold commands and secrets).
public enum JSONCValue: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
  /// An array or an object, skipped whole.
  case skipped
}

/// Why a settings file could not be read. The words are the same for every cause: the cause is not
/// the user's to fix.
public enum JSONCReadError: Error, Equatable, Sendable {
  case tooLarge
  case malformed

  public var message: String { "Corc could not read this settings file." }
}

/// Reads the top-level object of a JSONC file (JSON with `//` and `/* */` comments and trailing
/// commas) — what VS Code writes. Nested values are skipped, not parsed. Later duplicate keys win.
public enum JSONCReader {
  public static let maxBytes = 1_048_576

  public static func read(_ data: Data) -> Result<[String: JSONCValue], JSONCReadError> {
    guard data.count <= maxBytes else { return .failure(.tooLarge) }
    guard let text = String(data: data, encoding: .utf8) else { return .failure(.malformed) }
    var scanner = Scanner(scalars: Array(text.unicodeScalars))
    do {
      return .success(try scanner.readObject())
    } catch {
      return .failure(.malformed)
    }
  }

  private struct Failure: Error {}

  private struct Scanner {
    let scalars: [Unicode.Scalar]
    var index = 0

    init(scalars: [Unicode.Scalar]) {
      var body = scalars
      if body.first == "\u{FEFF}" { body.removeFirst() }
      self.scalars = body
    }

    mutating func readObject() throws -> [String: JSONCValue] {
      try skipTrivia()
      try expect("{")
      var result: [String: JSONCValue] = [:]
      while true {
        try skipTrivia()
        if peek == "}" { index += 1; break }
        let key = try readString()
        try skipTrivia()
        try expect(":")
        try skipTrivia()
        result[key] = try readValue()
        try skipTrivia()
        if peek == "," { index += 1; continue }
        try skipTrivia()
        try expect("}")
        break
      }
      try skipTrivia()
      guard index == scalars.count else { throw Failure() }
      return result
    }

    var peek: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

    mutating func expect(_ scalar: Unicode.Scalar) throws {
      guard peek == scalar else { throw Failure() }
      index += 1
    }

    mutating func skipTrivia() throws {
      while let c = peek {
        if c == " " || c == "\t" || c == "\n" || c == "\r" {
          index += 1
        } else if c == "/", index + 1 < scalars.count, scalars[index + 1] == "/" {
          while let d = peek, d != "\n", d != "\r" { index += 1 }
        } else if c == "/", index + 1 < scalars.count, scalars[index + 1] == "*" {
          index += 2
          while !(peek == "*" && index + 1 < scalars.count && scalars[index + 1] == "/") {
            guard peek != nil else { throw Failure() }
            index += 1
          }
          index += 2
        } else {
          return
        }
      }
    }

    mutating func readValue() throws -> JSONCValue {
      guard let c = peek else { throw Failure() }
      switch c {
      case "\"": return .string(try readString())
      case "{", "[":
        try skipNested()
        return .skipped
      case "t": try literal("true"); return .bool(true)
      case "f": try literal("false"); return .bool(false)
      case "n": try literal("null"); return .null
      default:
        let value = try readNumber()
        // A number too big for a Double (1e400) is one unusable value, not a bad file.
        return value.isFinite ? .number(value) : .skipped
      }
    }

    mutating func literal(_ word: String) throws {
      for expected in word.unicodeScalars { try expect(expected) }
    }

    mutating func readNumber() throws -> Double {
      let start = index
      while let c = peek, "+-0123456789.eE".unicodeScalars.contains(c) { index += 1 }
      var text = ""
      text.unicodeScalars.append(contentsOf: scalars[start..<index])
      guard let value = Double(text) else { throw Failure() }
      return value
    }

    mutating func readString() throws -> String {
      try expect("\"")
      var out = String.UnicodeScalarView()
      while true {
        guard let c = peek else { throw Failure() }
        index += 1
        if c == "\"" { break }
        guard c == "\\" else {
          guard c.value >= 0x20 || c == "\t" else { throw Failure() }
          out.append(c)
          continue
        }
        guard let e = peek else { throw Failure() }
        index += 1
        switch e {
        case "\"", "\\", "/": out.append(e)
        case "n": out.append("\n")
        case "t": out.append("\t")
        case "r": out.append("\r")
        case "b": out.append("\u{8}")
        case "f": out.append("\u{C}")
        case "u": out.append(try readUnicodeEscape())
        default: throw Failure()
        }
      }
      return String(out)
    }

    mutating func readUnicodeEscape() throws -> Unicode.Scalar {
      var code: UInt32 = 0
      for _ in 0..<4 {
        guard let c = peek, let digit = Character(c).hexDigitValue else { throw Failure() }
        code = code * 16 + UInt32(digit)
        index += 1
      }
      if (0xD800...0xDBFF).contains(code), let low = readLowSurrogateEscape() {
        let joined = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
        return Unicode.Scalar(joined) ?? "\u{FFFD}"
      }
      // A lone surrogate half is not a scalar: read it as the replacement character.
      return Unicode.Scalar(code) ?? "\u{FFFD}"
    }

    /// The `\uDC00`–`\uDFFF` escape that follows, consumed only when it is there.
    mutating func readLowSurrogateEscape() -> UInt32? {
      guard index + 5 < scalars.count, scalars[index] == "\\", scalars[index + 1] == "u" else { return nil }
      var code: UInt32 = 0
      for offset in 2..<6 {
        guard let digit = Character(scalars[index + offset]).hexDigitValue else { return nil }
        code = code * 16 + UInt32(digit)
      }
      guard (0xDC00...0xDFFF).contains(code) else { return nil }
      index += 6
      return code
    }

    /// Skips one balanced `{…}` or `[…]`, aware of strings and comments. Closers must match their
    /// openers, and only JSON tokens may appear inside. Iterative: depth costs heap, not stack.
    mutating func skipNested() throws {
      var closers: [Unicode.Scalar] = []
      repeat {
        try skipTrivia()
        guard let c = peek else { throw Failure() }
        switch c {
        case "{": closers.append("}"); index += 1
        case "[": closers.append("]"); index += 1
        case "}", "]":
          guard closers.popLast() == c else { throw Failure() }
          index += 1
        case "\"": _ = try readString()
        case ",", ":": index += 1
        case "t": try literal("true")
        case "f": try literal("false")
        case "n": try literal("null")
        default: _ = try readNumber()
        }
      } while !closers.isEmpty
    }
  }
}
