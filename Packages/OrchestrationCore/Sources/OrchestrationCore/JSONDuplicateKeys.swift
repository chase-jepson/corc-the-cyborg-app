import Foundation

/// Whether a JSON text writes one key twice in any object (review-f3b SHOULD-3). Foundation's parser keeps
/// one of the two values and JavaScript's `JSON.parse` the last, so a trust read from such a file may not
/// be Claude's. Keys compare as JavaScript compares them: decoded UTF-16, escapes included (`"P"` is
/// `"P"`), no Unicode normalization.
enum JSONDuplicateKeys {
  /// nil when the text is not JSON this scanner can follow (or nests deeper than `depthLimit`).
  static func hasDuplicate(_ data: Data) -> Bool? {
    var scanner = Scanner(bytes: Array(data))
    scanner.skipSpace()
    guard scanner.value(depth: 0) else { return scanner.found ? true : nil }
    scanner.skipSpace()
    return scanner.index == scanner.bytes.count ? scanner.found : nil
  }

  static let depthLimit = 512

  private struct Scanner {
    let bytes: [UInt8]
    var index = 0
    var found = false

    init(bytes: [UInt8]) { self.bytes = bytes }

    var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func skipSpace() {
      while let byte = current, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { index += 1 }
    }

    /// False when malformed, or when a duplicate was found (scanning stops there).
    mutating func value(depth: Int) -> Bool {
      guard depth < JSONDuplicateKeys.depthLimit, let byte = current else { return false }
      switch byte {
      case UInt8(ascii: "{"): return object(depth: depth)
      case UInt8(ascii: "["): return array(depth: depth)
      case UInt8(ascii: "\""): return string() != nil
      default: return scalar()
      }
    }

    mutating func object(depth: Int) -> Bool {
      index += 1
      var keys = Set<[UInt16]>()
      skipSpace()
      if current == UInt8(ascii: "}") {
        index += 1
        return true
      }
      while true {
        skipSpace()
        guard current == UInt8(ascii: "\""), let key = string() else { return false }
        guard keys.insert(key).inserted else {
          found = true
          return false
        }
        skipSpace()
        guard current == UInt8(ascii: ":") else { return false }
        index += 1
        skipSpace()
        guard value(depth: depth + 1) else { return false }
        skipSpace()
        switch current {
        case UInt8(ascii: ","): index += 1
        case UInt8(ascii: "}"):
          index += 1
          return true
        default: return false
        }
      }
    }

    mutating func array(depth: Int) -> Bool {
      index += 1
      skipSpace()
      if current == UInt8(ascii: "]") {
        index += 1
        return true
      }
      while true {
        skipSpace()
        guard value(depth: depth + 1) else { return false }
        skipSpace()
        switch current {
        case UInt8(ascii: ","): index += 1
        case UInt8(ascii: "]"):
          index += 1
          return true
        default: return false
        }
      }
    }

    /// A string's UTF-16 units, decoded; nil when malformed.
    mutating func string() -> [UInt16]? {
      index += 1
      var units: [UInt16] = []
      var raw: [UInt8] = []
      func flush() {
        units.append(contentsOf: String(decoding: raw, as: UTF8.self).utf16)
        raw.removeAll()
      }
      while let byte = current {
        index += 1
        switch byte {
        case UInt8(ascii: "\""):
          flush()
          return units
        case UInt8(ascii: "\\"):
          flush()
          guard let escaped = current else { return nil }
          index += 1
          switch escaped {
          case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): units.append(UInt16(escaped))
          case UInt8(ascii: "b"): units.append(0x08)
          case UInt8(ascii: "f"): units.append(0x0C)
          case UInt8(ascii: "n"): units.append(0x0A)
          case UInt8(ascii: "r"): units.append(0x0D)
          case UInt8(ascii: "t"): units.append(0x09)
          case UInt8(ascii: "u"):
            guard index + 4 <= bytes.count,
              let unit = UInt16(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
            else { return nil }
            units.append(unit)
            index += 4
          default: return nil
          }
        default:
          guard byte >= 0x20 else { return nil }
          raw.append(byte)
        }
      }
      return nil
    }

    /// A number, `true`, `false` or `null`.
    mutating func scalar() -> Bool {
      let start = index
      while let byte = current, !(byte == UInt8(ascii: ",") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]")
        || byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D)
      {
        index += 1
      }
      let text = String(decoding: bytes[start..<index], as: UTF8.self)
      if ["true", "false", "null"].contains(text) { return true }
      return !text.isEmpty && Double(text) != nil
    }
  }
}
