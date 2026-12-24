import CommandOSShell
import Foundation
import XCTest

/// QA pass 4 LOW-3: a folder renamed while CommandOS stays frontmost must show as missing within
/// seconds, so the window stops offering New Shell / New Agent for it. A manual clock drives the poll;
/// every wait has a hard deadline.
@MainActor
final class MissingFolderPollTests: XCTestCase {
  /// Each `sleep` waits for `tick()`; a cancelled sleep throws, like `Task.sleep`.
  private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]
    private(set) var requested: [Duration] = []

    var sleepers: Int { lock.withLock { waiting.count } }

    func sleep(_ duration: Duration) async throws {
      let id = UUID()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          lock.withLock {
            requested.append(duration)
            waiting[id] = continuation
          }
        }
      } onCancel: {
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
      }
    }

    func tick() {
      let woken = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
        defer { waiting.removeAll() }
        return Array(waiting.values)
      }
      woken.forEach { $0.resume() }
    }
  }

  private let clock = ManualClock()
  private var checks = 0

  private func makePoll() -> MissingFolderPoll {
    MissingFolderPoll(interval: .seconds(3), sleep: { [clock] in try await clock.sleep($0) }) { [weak self] in
      self?.checks += 1
    }
  }

  func testWhileActiveItChecksAfterEachInterval() async throws {
    let poll = makePoll()
    poll.setActive(true)

    for expected in 1...3 {
      try await waitUntil { self.clock.sleepers == 1 }
      clock.tick()
      try await waitUntil { self.checks == expected }
    }

    XCTAssertTrue(clock.requested.allSatisfy { $0 == .seconds(3) })
    poll.setActive(false)
  }

  func testBecomingActiveTwiceRunsOneLoop() async throws {
    let poll = makePoll()
    poll.setActive(true)
    poll.setActive(true)

    try await waitUntil { self.clock.sleepers == 1 }
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(clock.sleepers, 1, "one loop, not two")
    poll.setActive(false)
  }

  /// Inactive: the waiting pass ends at once and nothing is checked.
  func testInactiveStopsTheLoopAndChecksNothingMore() async throws {
    let poll = makePoll()
    poll.setActive(true)
    try await waitUntil { self.clock.sleepers == 1 }
    clock.tick()
    try await waitUntil { self.checks == 1 }
    try await waitUntil { self.clock.sleepers == 1 }

    poll.setActive(false)
    try await waitUntil { self.clock.sleepers == 0 }
    clock.tick()
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertFalse(poll.isPolling)
    XCTAssertEqual(checks, 1)
  }

  /// Polls `condition` on the main actor until it holds; fails after `limit`.
  private func waitUntil(
    limit: Duration = .seconds(2), _ condition: @MainActor () -> Bool, line: UInt = #line
  ) async throws {
    let deadline = ContinuousClock.now + limit
    while !condition() {
      guard ContinuousClock.now < deadline else {
        XCTFail("condition not met within \(limit)", line: line)
        throw CancellationError()
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}
