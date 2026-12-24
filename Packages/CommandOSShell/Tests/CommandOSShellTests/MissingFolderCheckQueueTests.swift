import XCTest

@testable import CommandOSShell

/// Every app activation asks for a missing-folder check. Only one may run at a time, requests while it
/// runs collapse into one follow-up, and a result that predates a recents change is dropped.
final class MissingFolderCheckQueueTests: XCTestCase {
  func testRequestsWhileACheckRunsBecomeOneFollowUp() {
    var queue = MissingFolderCheckQueue()
    let first = queue.request()
    XCTAssertEqual(first, 0)
    XCTAssertNil(queue.request(), "a second check must not start while one runs")
    XCTAssertNil(queue.request())

    let done = queue.finished(started: 0)
    XCTAssertTrue(done.apply)
    XCTAssertEqual(done.next, 0, "one follow-up for all the requests made meanwhile")
    XCTAssertEqual(queue.finished(started: 0).next, nil, "and only one")
    XCTAssertEqual(queue.request(), 0, "idle again: the next request starts at once")
  }

  func testAResultFromBeforeARecentsChangeIsDropped() {
    var queue = MissingFolderCheckQueue()
    let started = queue.request()
    queue.invalidate()

    let done = queue.finished(started: started ?? -1)
    XCTAssertFalse(done.apply, "stale: the recents changed while it ran")
    XCTAssertEqual(done.next, 1, "a fresh check follows under the new generation")
    XCTAssertTrue(queue.finished(started: 1).apply)
  }
}
