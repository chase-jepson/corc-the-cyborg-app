import Foundation

/// An ordered slice of raw terminal output, defined independently of any renderer.
///
/// Byte-exact by contract: `bytes` is the verbatim master-side payload of one read. The frame layer
/// performs NO text normalization — a UTF-8 code point split across two reads stays split across two
/// frames, and reassembling every frame's `bytes` in `sequence` order reproduces the child's output
/// exactly. This struct is quoted byte-for-byte from the foundation spec (Task 4 Binding contracts);
/// do not add stored fields.
public struct TerminalFrame: Codable, Sendable, Equatable {
  public let sessionID: UUID
  public let sequence: UInt64
  public let monotonicNanoseconds: UInt64
  public let bytes: Data

  public init(sessionID: UUID, sequence: UInt64, monotonicNanoseconds: UInt64, bytes: Data) {
    self.sessionID = sessionID
    self.sequence = sequence
    self.monotonicNanoseconds = monotonicNanoseconds
    self.bytes = bytes
  }
}
