import CryptoKit
import Foundation

/// One durably stored event in a stream.
///
/// The value is immutable. `checksum` is a per-record SHA-256 over a canonical encoding of the
/// identity-plus-payload fields; the journal stores it in its own column and re-verifies it on every
/// read so a silently mutated row is rejected rather than replayed.
public struct EventRecord: Sendable, Equatable {
  public let streamID: UUID
  public let revision: UInt64
  public let commandID: UUID
  public let payload: Data
  public let checksum: String
  public let appendedAt: Date

  init(
    streamID: UUID,
    revision: UInt64,
    commandID: UUID,
    payload: Data,
    checksum: String,
    appendedAt: Date
  ) {
    self.streamID = streamID
    self.revision = revision
    self.commandID = commandID
    self.payload = payload
    self.checksum = checksum
    self.appendedAt = appendedAt
  }

  /// Canonical per-record checksum. Deterministic across processes: a concatenation of fixed-width
  /// fields (the stream UUID bytes, big-endian revision, command UUID bytes) plus a length-prefixed
  /// payload, hashed with SHA-256 and rendered as lowercase hex.
  public static func canonicalChecksum(
    streamID: UUID,
    revision: UInt64,
    commandID: UUID,
    payload: Data
  ) -> String {
    var bytes = Data()
    withUnsafeBytes(of: streamID.uuid) { bytes.append(contentsOf: $0) }
    var revisionBE = revision.bigEndian
    withUnsafeBytes(of: &revisionBE) { bytes.append(contentsOf: $0) }
    withUnsafeBytes(of: commandID.uuid) { bytes.append(contentsOf: $0) }
    var payloadLengthBE = UInt64(payload.count).bigEndian
    withUnsafeBytes(of: &payloadLengthBE) { bytes.append(contentsOf: $0) }
    bytes.append(payload)
    return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }
}
