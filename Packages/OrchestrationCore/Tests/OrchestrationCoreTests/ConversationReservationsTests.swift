import Foundation
import SessionAllocation
import XCTest

@testable import OrchestrationCore

/// Review H1: choosing a conversation to resume and starting it must be one claim. Two relaunches of
/// the same conversation (e.g. the grid tile and the Previous-sessions row) must never both start —
/// two writers on one transcript.
final class ConversationReservationsTests: XCTestCase {
  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
  }

  /// One relaunch as AgentLauncher runs it: claim (lookup + reserve), then start under the claim.
  private static func relaunch(
    _ reservations: ConversationReservations, starts: Counter, running: Set<String> = []
  ) async throws {
    let sessionID = try reservations.claim(.claude, alreadyRunning: running) {
      Thread.sleep(forTimeInterval: 0.05)
      return "conversation-1"
    }
    try await reservations.launch(sessionID) {
      starts.increment()
      try await Task.sleep(for: .milliseconds(200))
    }
  }

  func testTwoConcurrentRelaunchesOfOneConversationStartExactlyOne() async {
    let reservations = ConversationReservations()
    let starts = Counter()
    let first = Task { try await Self.relaunch(reservations, starts: starts) }
    let second = Task { try await Self.relaunch(reservations, starts: starts) }
    let results = [await first.result, await second.result]

    XCTAssertEqual(starts.value, 1)
    let refusals = results.compactMap { result -> AgentResumeError? in
      guard case .failure(let error) = result else { return nil }
      return error as? AgentResumeError
    }
    XCTAssertEqual(refusals, [.conversationStillRunning(.claude)])
  }

  func testAReservedConversationIsVisibleUntilItsLaunchEnds() async throws {
    let reservations = ConversationReservations()
    let sessionID = try reservations.claim(.codex, alreadyRunning: []) { "rollout-1" }
    XCTAssertEqual(reservations.ids, ["rollout-1"])
    try await reservations.launch(sessionID) {
      XCTAssertEqual(reservations.ids, ["rollout-1"], "held while the launch runs")
    }
    XCTAssertEqual(reservations.ids, [])
  }

  func testAFailedLaunchReleasesItsReservation() async throws {
    struct SpawnFailed: Error {}
    let reservations = ConversationReservations()
    let sessionID = try reservations.claim(.claude, alreadyRunning: []) { "conversation-1" }
    do {
      try await reservations.launch(sessionID) { throw SpawnFailed() }
      XCTFail("expected the launch error")
    } catch {
      XCTAssertTrue(error is SpawnFailed)
    }
    XCTAssertEqual(try reservations.claim(.claude, alreadyRunning: []) { "conversation-1" }, "conversation-1")
  }

  func testARunningConversationIsRefused() {
    XCTAssertThrowsError(
      try ConversationReservations().claim(.claude, alreadyRunning: ["conversation-1"]) { "conversation-1" }
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationStillRunning(.claude))
    }
  }
}
