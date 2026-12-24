import Foundation
import TerminalCore
import XCTest

@testable import SessionPaneCore

final class ScrollbackBufferTests: XCTestCase {
  private func frame(_ sequence: UInt64, byteCount: Int) -> TerminalFrame {
    TerminalFrame(
      sessionID: UUID(), sequence: sequence, monotonicNanoseconds: sequence,
      bytes: Data(repeating: 0x41, count: byteCount))
  }

  func testAppendUnderCapRetainsEveryFrame() {
    let buffer = ScrollbackBuffer(cap: ScrollbackCap(maxBytes: 1_000))
    buffer.append(frame(0, byteCount: 100))
    buffer.append(frame(1, byteCount: 100))
    buffer.append(frame(2, byteCount: 100))
    XCTAssertEqual(buffer.snapshot.map(\.sequence), [0, 1, 2])
    XCTAssertEqual(buffer.currentByteCount, 300)
  }

  func testAppendOverCapEvictsOldestFramesFirst() {
    let buffer = ScrollbackBuffer(cap: ScrollbackCap(maxBytes: 250))
    // Each frame is 100 bytes; the 3rd push (300 total) must evict frame 0 (oldest), not frame 1.
    buffer.append(frame(0, byteCount: 100))
    buffer.append(frame(1, byteCount: 100))
    buffer.append(frame(2, byteCount: 100))
    XCTAssertEqual(buffer.snapshot.map(\.sequence), [1, 2])
    XCTAssertEqual(buffer.currentByteCount, 200)
  }

  func testEvictionKeepsBufferAtOrBelowCapAcrossManyAppends() {
    let cap = ScrollbackCap(maxBytes: 1_000)
    let buffer = ScrollbackBuffer(cap: cap)
    for sequence in UInt64(0)..<50 {
      buffer.append(frame(sequence, byteCount: 97))
    }
    XCTAssertLessThanOrEqual(buffer.currentByteCount, cap.maxBytes)
    // Sequence order must be preserved and CONTINUOUS (no eviction hole in the middle) — the retained
    // tail is exactly the most recent frames.
    let sequences = buffer.snapshot.map(\.sequence)
    XCTAssertEqual(sequences, Array(sequences.first!...sequences.last!))
    XCTAssertEqual(sequences.last, 49)
  }

  func testSingleFrameLargerThanCapIsRetainedAlone() {
    let buffer = ScrollbackBuffer(cap: ScrollbackCap(maxBytes: 50))
    buffer.append(frame(0, byteCount: 30))
    buffer.append(frame(1, byteCount: 200))
    // The oversized frame evicts everything before it but is not itself dropped.
    XCTAssertEqual(buffer.snapshot.map(\.sequence), [1])
    XCTAssertEqual(buffer.currentByteCount, 200)
  }

  func testDefaultCapIsFiveMegabytes() {
    XCTAssertEqual(ScrollbackCap().maxBytes, 5 * 1_024 * 1_024)
  }
}

/// The signals service reads a pane's output at its own pace (core-three I1b #1).
final class ScrollbackFramesAfterTests: XCTestCase {
  private func frame(_ sequence: UInt64, byteCount: Int = 10) -> TerminalFrame {
    TerminalFrame(
      sessionID: UUID(), sequence: sequence, monotonicNanoseconds: sequence,
      bytes: Data(repeating: 0x41, count: byteCount))
  }

  func testReadsOnlyTheFramesAfterTheGivenSequence() {
    let buffer = ScrollbackBuffer(cap: ScrollbackCap(maxBytes: 1_000))
    (0..<5).forEach { buffer.append(frame($0)) }
    XCTAssertEqual(buffer.frames(after: nil).frames.map(\.sequence), [0, 1, 2, 3, 4])
    XCTAssertEqual(buffer.frames(after: 2).frames.map(\.sequence), [3, 4])
    XCTAssertEqual(buffer.frames(after: 4).frames.map(\.sequence), [])
    XCTAssertFalse(buffer.frames(after: 2).missedFrames)
  }

  /// ⟲ Frames evicted before the reader got to them are reported, so it never trusts a screen it did
  /// not see whole.
  func testFramesEvictedBeforeTheReadAreReported() {
    let buffer = ScrollbackBuffer(cap: ScrollbackCap(maxBytes: 25))
    (0..<5).forEach { buffer.append(frame($0)) }
    XCTAssertEqual(buffer.frames(after: 1).frames.map(\.sequence), [3, 4])
    XCTAssertTrue(buffer.frames(after: 1).missedFrames)
    XCTAssertTrue(buffer.frames(after: nil).missedFrames)
    XCTAssertFalse(buffer.frames(after: 2).missedFrames)
  }
}
