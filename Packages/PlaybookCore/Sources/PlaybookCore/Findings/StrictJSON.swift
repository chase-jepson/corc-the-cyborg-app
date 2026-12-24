import Foundation

/// RFC 8259 JSON with no leniency, plus no duplicate key in an object. Foundation's parsers accept a
/// trailing comma and a repeated key (`{"status":"open","status":"resolved"}` keeps one silently), so
/// the findings block is checked here first (plan §3.7 "strict JSON").
enum StrictJSON {
  /// Nesting deeper than this is refused: the findings shape is 3 levels deep.
  static let maximumDepth = 32

  static func isValid(_ text: String) -> Bool {
    var scanner = Scanner(bytes: Array(text.utf8))
    scanner.skipWhitespace()
    guard scanner.value(depth: 0) else { return false }
    scanner.skipWhitespace()
    return scanner.isAtEnd
  }

  private struct Scanner {
    let bytes: [UInt8]
    var index = 0

    init(bytes: [UInt8]) {
      self.bytes = bytes
    }

    var isAtEnd: Bool { index == bytes.count }

    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func skipWhitespace() {
      while let byte = current, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { index += 1 }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
      guard current == byte else { return false }
      index += 1
      return true
    }

    mutating func value(depth: Int) -> Bool {
      guard depth <= StrictJSON.maximumDepth, let byte = current else { return false }
      switch byte {
      case UInt8(ascii: "{"): return object(depth: depth + 1)
      case UInt8(ascii: "["): return array(depth: depth + 1)
      case UInt8(ascii: "\""): return string() != nil
      case UInt8(ascii: "t"): return literal("true")
      case UInt8(ascii: "f"): return literal("false")
      case UInt8(ascii: "n"): return literal("null")
      default: return number()
      }
    }

    private mutating func object(depth: Int) -> Bool {
      index += 1
      skipWhitespace()
      if take(UInt8(ascii: "}")) { return true }
      var keys = Set<String>()
      repeat {
        skipWhitespace()
        guard let key = string(), keys.insert(key).inserted else { return false }
        skipWhitespace()
        guard take(UInt8(ascii: ":")) else { return false }
        skipWhitespace()
        guard value(depth: depth) else { return false }
        skipWhitespace()
      } while take(UInt8(ascii: ","))
      return take(UInt8(ascii: "}"))
    }

    private mutating func array(depth: Int) -> Bool {
      index += 1
      skipWhitespace()
      if take(UInt8(ascii: "]")) { return true }
      repeat {
        skipWhitespace()
        guard value(depth: depth) else { return false }
        skipWhitespace()
      } while take(UInt8(ascii: ","))
      return take(UInt8(ascii: "]"))
    }

    private mutating func literal(_ word: String) -> Bool {
      let expected = Array(word.utf8)
      guard bytes.count - index >= expected.count, Array(bytes[index..<(index + expected.count)]) == expected else {
        return false
      }
      index += expected.count
      return true
    }

    /// `-? (0 | [1-9][0-9]*) (. [0-9]+)? ([eE] [+-]? [0-9]+)?`
    private mutating func number() -> Bool {
      _ = take(UInt8(ascii: "-"))
      if take(UInt8(ascii: "0")) {
        if let byte = current, isDigit(byte) { return false }
      } else if !digits() {
        return false
      }
      if take(UInt8(ascii: ".")), !digits() { return false }
      if take(UInt8(ascii: "e")) || take(UInt8(ascii: "E")) {
        _ = take(UInt8(ascii: "+")) || take(UInt8(ascii: "-"))
        return digits()
      }
      return true
    }

    private mutating func digits() -> Bool {
      let start = index
      while let byte = current, isDigit(byte) { index += 1 }
      return index > start
    }

    private func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }

    /// The decoded string, or nil when it is not a valid JSON string (a raw control character, a bad
    /// escape, a lone surrogate).
    private mutating func string() -> String? {
      guard take(UInt8(ascii: "\"")) else { return nil }
      var decoded: [UInt8] = []
      while let byte = current {
        index += 1
        switch byte {
        case UInt8(ascii: "\""): return String(decoding: decoded, as: UTF8.self)
        case ..<0x20: return nil
        case UInt8(ascii: "\\"):
          guard let escaped = escape() else { return nil }
          decoded.append(contentsOf: escaped)
        default: decoded.append(byte)
        }
      }
      return nil
    }

    private mutating func escape() -> [UInt8]? {
      guard let byte = current else { return nil }
      index += 1
      switch byte {
      case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return [byte]
      case UInt8(ascii: "b"): return [0x08]
      case UInt8(ascii: "f"): return [0x0C]
      case UInt8(ascii: "n"): return [0x0A]
      case UInt8(ascii: "r"): return [0x0D]
      case UInt8(ascii: "t"): return [0x09]
      case UInt8(ascii: "u"): return unicodeEscape()
      default: return nil
      }
    }

    /// `\uXXXX`, a surrogate pair written as two escapes, never a lone surrogate.
    private mutating func unicodeEscape() -> [UInt8]? {
      guard let high = hex4() else { return nil }
      var scalarValue = high
      if (0xD800...0xDBFF).contains(high) {
        guard take(UInt8(ascii: "\\")), take(UInt8(ascii: "u")), let low = hex4(), (0xDC00...0xDFFF).contains(low) else {
          return nil
        }
        scalarValue = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
      }
      guard let scalar = Unicode.Scalar(scalarValue) else { return nil }
      return Array(String(Character(scalar)).utf8)
    }

    private mutating func hex4() -> UInt32? {
      guard bytes.count - index >= 4,
        let value = UInt32(String(decoding: bytes[index..<(index + 4)], as: UTF8.self), radix: 16),
        bytes[index..<(index + 4)].allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x66) })
      else { return nil }
      index += 4
      return value
    }
  }
}
