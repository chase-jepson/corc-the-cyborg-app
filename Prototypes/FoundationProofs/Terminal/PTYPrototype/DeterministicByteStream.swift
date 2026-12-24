import Foundation

/// A seeded, allocation-cheap pseudo-random byte generator shared by the terminal harness (which
/// WRITES the volume payload) and the proof tests (which independently REGENERATE the same payload to
/// derive the expected checksum). Determinism from a shared 64-bit seed is what lets the 100 MB
/// fidelity test compute the expected hash without shipping the payload as a fixture.
///
/// Algorithm: SplitMix64 — a well-known, tiny, full-period generator. It is NOT cryptographic; it is
/// only a reproducible source of high-entropy bytes so a dropped or reordered chunk changes the hash.
public struct DeterministicByteStream {
  private var state: UInt64

  public init(seed: UInt64) {
    self.state = seed
  }

  /// The next SplitMix64 output word.
  private mutating func nextWord() -> UInt64 {
    state = state &+ 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  /// Fill `buffer` with the next `buffer.count` deterministic bytes, little-endian per word.
  public mutating func fill(_ buffer: inout [UInt8]) {
    var index = 0
    let count = buffer.count
    while index < count {
      var word = nextWord()
      var byteIndex = 0
      while byteIndex < 8 && index < count {
        buffer[index] = UInt8(truncatingIfNeeded: word)
        word >>= 8
        byteIndex += 1
        index += 1
      }
    }
  }

  /// A fresh `Data` of `count` deterministic bytes.
  public mutating func nextData(count: Int) -> Data {
    var buffer = [UInt8](repeating: 0, count: count)
    fill(&buffer)
    return Data(buffer)
  }
}
