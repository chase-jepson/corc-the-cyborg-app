import CryptoKit
import Foundation

/// One line of a stream file: one append — its first revision, its command id and its events — with a
/// checksum, as JSON ending in a newline. Only the newline commits a line. One append is one line, so a
/// crash mid-write leaves a line with no newline (torn, ignored), never part of an append.
///
/// ```text
/// {"command":"<UUID>","events":["<base64>",…],"first":3,"sum":"<16 hex>","v":1}
/// ```
struct JournalLine: Codable, Equatable {
  static let formatVersion = 1
  static let checksumHexCharacters = 16

  let v: Int
  let first: UInt64
  let command: UUID
  let events: [String]
  let sum: String

  init(first: UInt64, command: UUID, payloads: [Data]) {
    let events = payloads.map { $0.base64EncodedString() }
    v = Self.formatVersion
    self.first = first
    self.command = command
    self.events = events
    sum = Self.checksum(version: Self.formatVersion, first: first, command: command, events: events)
  }

  /// The JSON line with its newline. JSON escapes every control character inside a string, so the only
  /// newline is the last byte.
  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self) + Data([0x0A])
  }

  /// The revisions this line's events take.
  var revisions: ClosedRange<UInt64> { first...(first + UInt64(events.count) - 1) }

  /// Why a committed line can't be used; the stream refuses it as a whole.
  struct Problem: Error, Equatable {
    let reason: String
  }

  /// A committed line (without its newline) and its payloads.
  static func decode(_ bytes: Data) throws -> (line: JournalLine, payloads: [Data]) {
    let decoder = JSONDecoder()
    guard let probe = try? decoder.decode(VersionProbe.self, from: bytes) else {
      throw Problem(reason: "it is not a journal line")
    }
    guard probe.v == formatVersion else {
      throw Problem(reason: "it is in format \(probe.v), which this version of Corc can't read")
    }
    guard let line = try? decoder.decode(JournalLine.self, from: bytes) else {
      throw Problem(reason: "it is not a journal line")
    }
    guard !line.events.isEmpty, line.first >= 1 else { throw Problem(reason: "it holds no events") }
    guard line.sum == checksum(version: line.v, first: line.first, command: line.command, events: line.events) else {
      throw Problem(reason: "its checksum does not match")
    }
    let payloads = line.events.compactMap { Data(base64Encoded: $0) }
    guard payloads.count == line.events.count else { throw Problem(reason: "an event is not base64") }
    return (line, payloads)
  }

  /// The first 16 hex of SHA-256 over the line's fields. Catches a changed byte that still parses.
  static func checksum(version: Int, first: UInt64, command: UUID, events: [String]) -> String {
    let canonical = "\(version)|\(first)|\(command.uuidString)|" + events.joined(separator: ",")
    let digest = SHA256.hash(data: Data(canonical.utf8))
    return digest.map { String(format: "%02x", $0) }.joined().prefix(checksumHexCharacters).description
  }

  private struct VersionProbe: Decodable {
    let v: Int
  }
}
