import AgentStateCore
import Foundation
import XCTest

@testable import AgentBridgeCore

/// A token bucket per agent generation, on an injected clock.
final class RequestRateLimiterTests: XCTestCase {
  private let clock = TestClock()

  /// ⟲ A burst passes, the next call is refused, and one more passes after each refill interval.
  func testABurstThenOnePerInterval() {
    let limiter = RequestRateLimiter(burst: 3, refillInterval: 2, now: clock.now)
    XCTAssertEqual((0..<4).map { _ in limiter.admit(TestAgents.a) }, [true, true, true, false])
    clock.advance(1)
    XCTAssertFalse(limiter.admit(TestAgents.a))
    clock.advance(1)
    XCTAssertTrue(limiter.admit(TestAgents.a))
    XCTAssertFalse(limiter.admit(TestAgents.a))
    clock.advance(60)
    XCTAssertEqual((0..<4).map { _ in limiter.admit(TestAgents.a) }, [true, true, true, false], "refills cap at the burst")
  }

  func testEachGenerationHasItsOwnBucket() {
    let limiter = RequestRateLimiter(burst: 1, refillInterval: 60, now: clock.now)
    XCTAssertTrue(limiter.admit(TestAgents.a))
    XCTAssertFalse(limiter.admit(TestAgents.a))
    XCTAssertTrue(limiter.admit(TestAgents.b))
    XCTAssertTrue(limiter.admit(TestAgents.aNext))
  }
}

/// A clock tests move by hand.
final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current = Date(timeIntervalSince1970: 1_791_000_000)

  var now: @Sendable () -> Date { { [self] in lock.withLock { current } } }

  func advance(_ seconds: TimeInterval) {
    lock.withLock { current = current.addingTimeInterval(seconds) }
  }
}
