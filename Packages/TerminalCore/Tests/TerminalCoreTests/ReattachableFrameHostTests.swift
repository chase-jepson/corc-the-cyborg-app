import Foundation
import XCTest

@testable import TerminalCore

/// review-i1b: a hide-then-show of a live pane never loses a frame (and so never the answer to a query
/// in it). The resume point `detach` returns is a frame the removed consumer was handed, and that
/// consumer is never called once `detach` returns.
final class ReattachableFrameHostTests: XCTestCase {
  private let sessionID = UUID()

  private func frame(_ sequence: UInt64) -> TerminalFrame {
    TerminalFrame(sessionID: sessionID, sequence: sequence, monotonicNanoseconds: sequence, bytes: Data([UInt8(sequence)]))
  }

  func testOffsetSubscriptionPublishesOnlyTheReplayGapAndNeverBlocksForAViewRead() {
    let host = ReattachableFrameHost()
    [2, 4, 8].forEach { host.ingest(frame($0)) }
    var handed: [Int] = []
    XCTAssertTrue(host.tryAttachOffsets(afterSequence: 2, replay: { range in
      XCTAssertNil(host.tryFrames(in: range, limit: 1), "the reader must yield while the producer owns the log")
      handed.append(contentsOf: range)
    }, live: { offset, _ in handed.append(offset) }))
    host.ingest(frame(15))
    XCTAssertEqual(handed, [1, 2, 3])
    XCTAssertEqual(host.tryFrames(in: 1..<4, limit: 2)?.map(\.sequence), [4, 8])
    XCTAssertEqual(host.tryFrames(in: 3..<4, limit: 8)?.map(\.sequence), [15])
    XCTAssertEqual(host.detach(), 15)
    host.ingest(frame(23))
    XCTAssertEqual(handed, [1, 2, 3])
  }

  /// ⟲ The read loop is inside the consumer's call for frame 2 when the pane hides. The detach waits for
  /// that call: had it returned first, the consumer — detached, as the App's coordinator is once its
  /// view is gone — would drop frame 2, and the resume point (2) would keep it out of the next replay.
  /// The consumer's call waits for the detach (bounded), so with the old order the frame is lost every
  /// run; with the fix the detach never returns inside the call.
  func testADetachWhileAFrameIsOnItsWayLosesNoFrame() {
    let host = ReattachableFrameHost()
    let first = Consumer()
    let inCall = DispatchSemaphore(value: 0)
    let detachReturned = DispatchSemaphore(value: 0)
    let inCallWait = WaitResult()
    first.onReceive = { frame in
      guard frame.sequence == 2 else { return }
      inCall.signal()
      inCallWait.set(detachReturned.wait(timeout: .now() + Self.detachBound))
    }
    host.reattach(afterSequence: nil, sink: first.receive)
    host.ingest(frame(0))
    host.ingest(frame(1))

    let delivered = expectation(description: "frame 2's ingest returned")
    Thread.detachNewThread {
      host.ingest(self.frame(2))
      delivered.fulfill()
    }
    XCTAssertEqual(inCall.wait(timeout: .now() + 5), .success, "the read loop never reached the consumer")

    let resume = ResumePoint()
    let detached = expectation(description: "the detach returned")
    Thread.detachNewThread {
      resume.set(host.detach())
      first.detach()
      detachReturned.signal()
      detached.fulfill()
    }
    wait(for: [delivered, detached], timeout: 5)

    XCTAssertEqual(inCallWait.value, .timedOut, "the detach returned while frame 2 was on its way to the consumer")
    let second = Consumer()
    host.reattach(afterSequence: resume.value, sink: second.receive)
    host.ingest(frame(3))
    XCTAssertEqual(first.sequences + second.sequences, [0, 1, 2, 3], "every frame reaches a view exactly once")
  }

  /// ⟲ Frames logged while no consumer is attached were handed to nobody: a second detach (a close
  /// after a hide) keeps the first one's resume point, so the next consumer gets them by replay.
  func testASecondDetachKeepsTheResumePointOfTheFramesHandedOut() {
    let host = ReattachableFrameHost()
    let first = Consumer()
    host.reattach(afterSequence: nil, sink: first.receive)
    host.ingest(frame(0))
    host.ingest(frame(1))
    XCTAssertEqual(host.detach(), 1)

    host.ingest(frame(2))
    host.ingest(frame(3))
    XCTAssertEqual(host.detach(), 1, "frames 2 and 3 were logged while detached, never handed out")

    let second = Consumer()
    XCTAssertEqual(host.reattach(afterSequence: 1, sink: second.receive), 2...3)
    XCTAssertEqual(second.sequences, [2, 3])
  }

  /// ⟲ A replay hands frames out too: a consumer that attached after frames were logged resumes past
  /// what its replay gave it, never from before it (a duplicate on the next show).
  func testReplayedFramesCountAsHandedOut() {
    let host = ReattachableFrameHost()
    host.ingest(frame(0))
    host.ingest(frame(1))
    XCTAssertNil(host.detach(), "nothing was handed out before any consumer attached")

    let first = Consumer()
    XCTAssertEqual(host.reattach(afterSequence: nil, sink: first.receive), 0...1)
    XCTAssertEqual(host.detach(), 1)

    let second = Consumer()
    XCTAssertNil(host.reattach(afterSequence: 1, sink: second.receive), "nothing new to replay")
    host.ingest(frame(2))
    XCTAssertEqual(first.sequences + second.sequences, [0, 1, 2])
  }

  /// How long the consumer's call for frame 2 waits for a detach that must not return inside it.
  private static let detachBound: TimeInterval = 1

  /// Records the frames it accepts; once detached it drops what still arrives, as the App's coordinator
  /// does once its view is gone.
  private final class Consumer: @unchecked Sendable {
    private let lock = NSLock()
    private var accepted: [UInt64] = []
    private var isDetached = false
    var onReceive: (TerminalFrame) -> Void = { _ in }

    func receive(_ frame: TerminalFrame) {
      onReceive(frame)
      lock.withLock {
        guard !isDetached else { return }
        accepted.append(frame.sequence)
      }
    }

    func detach() { lock.withLock { isDetached = true } }
    var sequences: [UInt64] { lock.withLock { accepted } }
  }

  private final class ResumePoint: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: UInt64?

    func set(_ value: UInt64?) { lock.withLock { stored = value } }
    var value: UInt64? { lock.withLock { stored } }
  }

  private final class WaitResult: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: DispatchTimeoutResult?

    func set(_ value: DispatchTimeoutResult) { lock.withLock { stored = value } }
    var value: DispatchTimeoutResult? { lock.withLock { stored } }
  }
}
