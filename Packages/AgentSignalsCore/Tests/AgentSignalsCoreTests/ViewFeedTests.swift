import Foundation
import XCTest
@testable import AgentSignalsCore

/// lane-prec review SHOULD-1: the view's feed in frames — handed on the read thread, taken on the main
/// thread — read at one moment.
final class ViewFeedTests: XCTestCase {
  func testInitialRangeKeepsItsOriginalOldestTimeUntilEveryFrameIsActuallyFed() {
    let feed = ViewFeed()
    feed.handed(count: 3, at: 10)
    feed.handed(at: 12)
    feed.took(bytes: 2, at: 13)
    feed.tookFrame(sequence: 7)
    let first = feed.snapshot(at: 14)
    XCTAssertEqual(first.framesInFlight, 3)
    XCTAssertEqual(first.secondsOldestInFlight, 4)
    XCTAssertEqual(first.fedSequence, 7)
    feed.took(bytes: 1, at: 15)
    feed.took(bytes: 1, at: 16)
    XCTAssertEqual(feed.snapshot(at: 17).secondsOldestInFlight, 5)
    feed.took(bytes: 0, at: 18)
    XCTAssertNil(feed.snapshot(at: 19).secondsOldestInFlight)
    XCTAssertEqual(feed.snapshot(at: 19).fedBytes, 4)
  }

  /// ⟲ CX3, L3: a look says which PTY frame the view took last, by its own number; nil before the first.
  func testTheFeedSaysTheNewestFrameTheViewTook() {
    let feed = ViewFeed()
    XCTAssertNil(feed.snapshot(at: 1).fedSequence)
    feed.tookFrame(sequence: 7)
    XCTAssertEqual(feed.snapshot(at: 2).fedSequence, 7)
    feed.tookFrame(sequence: 8)
    XCTAssertEqual(feed.snapshot(at: 3).fedSequence, 8)
  }

  /// ⟲ Frames handed and not yet taken are in flight, the oldest's age from its hand-off; taking them all
  /// leaves none, and the bytes and the last feed's time are the taken ones'.
  func testFramesHandedAndNotTakenAreInFlight() {
    let feed = ViewFeed()
    XCTAssertEqual(
      feed.snapshot(at: 100),
      ViewFeed.Snapshot(framesHanded: 0, framesFed: 0, fedBytes: 0, secondsSinceFed: nil, secondsOldestInFlight: nil))
    feed.handed(at: 10)
    feed.handed(at: 11)
    feed.handed(at: 12)
    feed.took(bytes: 5, at: 13)
    var shown = feed.snapshot(at: 15)
    XCTAssertEqual(shown.framesInFlight, 2)
    XCTAssertEqual(shown.secondsOldestInFlight, 4)
    XCTAssertEqual(shown.fedBytes, 5)
    XCTAssertEqual(shown.secondsSinceFed, 2)
    feed.took(bytes: 7, at: 16)
    feed.took(bytes: 0, at: 17)
    shown = feed.snapshot(at: 20)
    XCTAssertEqual(shown.framesInFlight, 0)
    XCTAssertNil(shown.secondsOldestInFlight)
    XCTAssertEqual([shown.framesHanded, shown.framesFed, shown.fedBytes], [3, 3, 12])
    XCTAssertEqual(shown.secondsSinceFed, 4, "a frame dropped with no view is not a feed")
  }

  /// ⟲ The oldest in flight stays right while thousands pass through (the taken times are dropped in
  /// batches), and a take with nothing handed never goes negative.
  func testTheOldestInFlightSurvivesManyFrames() {
    let feed = ViewFeed()
    for index in 0..<5_000 {
      feed.handed(at: Double(index))
      if index >= 3 { feed.took(bytes: 1, at: Double(index)) }
    }
    let shown = feed.snapshot(at: 5_000)
    XCTAssertEqual(shown.framesInFlight, 3)
    XCTAssertEqual(shown.secondsOldestInFlight, 5_000 - 4_997)
    let empty = ViewFeed()
    empty.took(bytes: 1, at: 1)
    XCTAssertEqual(empty.snapshot(at: 2).framesInFlight, 0)
    XCTAssertNil(empty.snapshot(at: 2).secondsOldestInFlight)
  }

  /// ⟲ Many threads hand while one takes: every frame is counted once.
  func testHandingFromManyThreadsCountsEveryFrame() {
    let feed = ViewFeed()
    DispatchQueue.concurrentPerform(iterations: 8) { _ in
      for _ in 0..<500 { feed.handed(at: 1) }
    }
    for _ in 0..<4_000 { feed.took(bytes: 1, at: 2) }
    XCTAssertEqual(feed.snapshot(at: 3).framesHanded, 4_000)
    XCTAssertEqual(feed.snapshot(at: 3).framesInFlight, 0)
  }
}
