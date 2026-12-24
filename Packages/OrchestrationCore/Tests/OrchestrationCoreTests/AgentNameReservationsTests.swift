import Foundation
import SessionAllocation
import XCTest

@testable import OrchestrationCore

/// Review 2026-09-30: two launches of one kind at once could both read the grid before either agent
/// was in it, and both take "claude·personal·opus 2". The number is picked and held under one lock.
final class AgentNameReservationsTests: XCTestCase {
  private let kind = AgentNameReservations.Kind(projectID: "/private/tmp/demo", subscription: .claudePersonal, model: "opus")

  func testALaunchInFlightHoldsItsNumber() {
    let names = AgentNameReservations()
    XCTAssertEqual(names.reserve(UUID(), kind: kind, preferred: nil, taken: { [] }), 1)
    XCTAssertEqual(names.reserve(UUID(), kind: kind, preferred: nil, taken: { [] }), 2)
    XCTAssertEqual(names.reserve(UUID(), kind: kind, preferred: 1, taken: { [] }), 3, "a relaunch's number is held")
  }

  func testAReleasedNumberCountsOnlyThroughTheGridAgain() {
    let names = AgentNameReservations()
    let first = UUID()
    XCTAssertEqual(names.reserve(first, kind: kind, preferred: nil, taken: { [] }), 1)
    names.release(first)
    XCTAssertEqual(names.reserve(UUID(), kind: kind, preferred: nil, taken: { [] }), 1)
    XCTAssertEqual(names.reserve(UUID(), kind: kind, preferred: nil, taken: { [1, 2] }), 3)
  }

  func testOtherKindsAndProjectsKeepTheirOwnNumbers() {
    let names = AgentNameReservations()
    _ = names.reserve(UUID(), kind: kind, preferred: nil, taken: { [] })
    let haiku = AgentNameReservations.Kind(projectID: "/private/tmp/demo", subscription: .claudePersonal, model: "haiku")
    let elsewhere = AgentNameReservations.Kind(projectID: "/private/tmp/other", subscription: .claudePersonal, model: "opus")
    XCTAssertEqual(names.reserve(UUID(), kind: haiku, preferred: nil, taken: { [] }), 1)
    XCTAssertEqual(names.reserve(UUID(), kind: elsewhere, preferred: nil, taken: { [] }), 1)
  }

  func testLaunchesAtOnceNeverShareANumber() {
    let names = AgentNameReservations()
    let picked = LockedNumbers()
    DispatchQueue.concurrentPerform(iterations: 64) { _ in
      picked.add(names.reserve(UUID(), kind: kind, preferred: nil, taken: { [] }))
    }
    XCTAssertEqual(picked.sorted, Array(1...64))
  }
}

private final class LockedNumbers: @unchecked Sendable {
  private let lock = NSLock()
  private var numbers: [Int] = []
  func add(_ number: Int) {
    lock.lock()
    numbers.append(number)
    lock.unlock()
  }
  var sorted: [Int] {
    lock.lock()
    defer { lock.unlock() }
    return numbers.sorted()
  }
}
