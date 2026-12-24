import CryptoKit
import Foundation

/// The integrity manifest for an encrypted journal backup (sub-task 3c). It carries the schema
/// version, a per-stream rolling hash over record checksums, per-stream record counts, a creation
/// timestamp, and a checksum over all of those — and NO key material. A restore is proven correct by
/// reproducing the per-stream hashes from the restored journal and re-verifying the envelope
/// checksum, without replaying any external action.
public struct BackupEnvelope: Sendable, Equatable, Codable {
  public let schemaVersion: Int
  /// `streamID.uuidString` -> rolling hash over the stream's record checksums, in revision order.
  public let perStreamHashes: [String: String]
  /// `streamID.uuidString` -> number of records in the stream.
  public let recordCounts: [String: Int]
  public let createdAt: Date
  /// Deterministic checksum over the integrity-bearing fields above. Recomputable by `isChecksumValid`.
  public let envelopeChecksum: String

  public init(
    schemaVersion: Int,
    perStreamHashes: [String: String],
    recordCounts: [String: Int],
    createdAt: Date
  ) {
    self.schemaVersion = schemaVersion
    self.perStreamHashes = perStreamHashes
    self.recordCounts = recordCounts
    self.createdAt = createdAt
    self.envelopeChecksum = Self.computeChecksum(
      schemaVersion: schemaVersion,
      perStreamHashes: perStreamHashes,
      recordCounts: recordCounts,
      createdAt: createdAt)
  }

  /// Rolling hash over a stream's per-record checksums in revision order: SHA-256 of the
  /// concatenated fixed-width (64-hex) checksum strings. Deterministic across processes.
  public static func rollingHash(over checksumsInRevisionOrder: [String]) -> String {
    var hasher = SHA256()
    for checksum in checksumsInRevisionOrder {
      hasher.update(data: Data(checksum.utf8))
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// Deterministic checksum over the envelope's integrity-bearing fields. Sorted keys make it
  /// independent of dictionary ordering; the timestamp is rendered as a canonical second-precision
  /// ISO-8601 string so it survives a JSON round-trip. No key material participates.
  public static func computeChecksum(
    schemaVersion: Int,
    perStreamHashes: [String: String],
    recordCounts: [String: Int],
    createdAt: Date
  ) -> String {
    var canonical = "schemaVersion=\(schemaVersion)\n"
    for (stream, hash) in perStreamHashes.sorted(by: { $0.key < $1.key }) {
      canonical += "hash:\(stream)=\(hash)\n"
    }
    for (stream, count) in recordCounts.sorted(by: { $0.key < $1.key }) {
      canonical += "count:\(stream)=\(count)\n"
    }
    canonical += "createdAt=\(ISO8601DateFormatter().string(from: createdAt))\n"
    return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// True if `envelopeChecksum` matches a recomputation over the current fields — the envelope has
  /// not been tampered with.
  public func isChecksumValid() -> Bool {
    envelopeChecksum
      == Self.computeChecksum(
        schemaVersion: schemaVersion,
        perStreamHashes: perStreamHashes,
        recordCounts: recordCounts,
        createdAt: createdAt)
  }
}
