import Foundation

/// Any JSON value. Used where a CLI's field has an open or two-way shape (Codex `codex_error_info`
/// is a string in some builds and an object in others), so the record still decodes and the reader
/// decides. It refuses nesting deeper than `maxDepth`: the CLI files hold model-written JSON (a tool
/// call's input), and every failed try at each level would otherwise cost time and stack growing with
/// the square of the depth (review-s5 advisory). A record that deep reads as malformed.
enum JSONValue: Decodable, Sendable, Equatable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  /// Deeper than any record field Corc reads.
  static let maxDepth = 64

  init(from decoder: Decoder) throws {
    guard decoder.codingPath.count <= Self.maxDepth else {
      throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "JSON nested too deep"))
    }
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  var numberValue: Double? {
    if case .number(let value) = self { return value }
    return nil
  }

  subscript(key: String) -> JSONValue? {
    if case .object(let fields) = self { return fields[key] }
    return nil
  }
}

enum SignalTime {
  private static let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let wholeSecondISO = Date.ISO8601FormatStyle()

  /// An ISO-8601 time with or without fractional seconds, as the CLIs write record timestamps.
  static func isoDate(_ text: String?) -> Date? {
    guard let text else { return nil }
    return (try? fractionalISO.parse(text)) ?? (try? wholeSecondISO.parse(text))
  }

  /// Epoch seconds, as both CLIs write reset times.
  static func epochDate(_ seconds: Double?) -> Date? {
    guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
    return Date(timeIntervalSince1970: seconds)
  }
}
