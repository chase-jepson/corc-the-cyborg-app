import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// review-f4 B3, review-f5 S10: Keep working's handoff waits for the arbiter's limit hit of its pane — told
/// in the same update or an earlier one — and never starts when the hit says a rotation is finishing (A16).
@MainActor
final class LimitHandOffOrderTests: XCTestCase {
  private let pane = UUID()

  /// ⟲ No limit hit runs: the handoff goes at once.
  func testAHandOffWithNoHitRunningGoesAtOnce() {
    let order = LimitHandOffOrder()
    let record = HandOffRecord()

    record.ask(order, pane)

    XCTAssertEqual(record.events, ["handOff"])
  }

  /// ⟲ review-f4 B3: the hit and the handoff in one update: the handoff goes once the hit has rolled the
  /// rotation back.
  func testAHandOffInTheHitsOwnUpdateWaitsForIt() async {
    let order = LimitHandOffOrder()
    let hit = HeldHit()
    let record = HandOffRecord()

    order.limitHit(pane, hit.limitHit)
    record.ask(order, pane)
    await settle()
    XCTAssertEqual(record.events, [], "the handoff went before the hit returned")

    hit.returns(.rotationRolledBack)
    await fulfillment(of: [record.done], timeout: 5)
    XCTAssertEqual(record.events, ["handOff"])
  }

  /// ⟲ review-f5 S10: the handoff decided on a later update, while the earlier update's hit still rolls the
  /// rotation back, waits for it too.
  func testAHandOffDecidedLaterWaitsForTheHitStillRunning() async {
    let order = LimitHandOffOrder()
    let hit = HeldHit()
    let record = HandOffRecord()
    order.limitHit(pane, hit.limitHit)
    let isEntered = await hit.isEntered(within: 5)
    XCTAssertTrue(isEntered, "the hit never reached the arbiter")

    record.ask(order, pane)
    await settle()
    XCTAssertEqual(record.events, [], "the later handoff went while the hit still ran")

    hit.returns(.noRotation)
    await fulfillment(of: [record.done], timeout: 5)
    XCTAssertEqual(record.events, ["handOff"])
  }

  /// ⟲ A rotation past its input lock finishes: the handoff fails with the arbiter's words, decided in the hit's
  /// update or later.
  func testARotationFinishingFailsTheHandOff() async {
    for isLater in [false, true] {
      let order = LimitHandOffOrder()
      let hit = HeldHit()
      let record = HandOffRecord()
      order.limitHit(pane, hit.limitHit)
      if isLater { _ = await hit.isEntered(within: 5) }

      record.ask(order, pane)
      hit.returns(.rotationFinishing)
      await fulfillment(of: [record.done], timeout: 5)

      XCTAssertEqual(record.events, ["failed: a rotation is finishing"], "later \(isLater)")
    }
  }

  /// ⟲ A hit that has returned holds nothing up: a handoff decided after it goes at once, even after a hit that
  /// said a rotation was finishing (that rotation has moved on since; F5 checks it again).
  func testAReturnedHitHoldsNothingUp() async {
    let order = LimitHandOffOrder()
    let hit = HeldHit()
    let first = HandOffRecord()
    order.limitHit(pane, hit.limitHit)
    first.ask(order, pane)
    hit.returns(.rotationFinishing)
    await fulfillment(of: [first.done], timeout: 5)

    let later = HandOffRecord()
    later.ask(order, pane)

    XCTAssertEqual(later.events, ["handOff"])
  }

  /// ⟲ A newer hit is the one waited on: an earlier hit that returns after it was told takes nothing away.
  func testAnEarlierHitReturningLateLeavesTheNewerOneWaitedOn() async {
    let order = LimitHandOffOrder()
    let (earlier, newer) = (HeldHit(), HeldHit())
    let first = HandOffRecord()
    order.limitHit(pane, earlier.limitHit)
    first.ask(order, pane)
    order.limitHit(pane, newer.limitHit)
    earlier.returns(.rotationRolledBack)
    // The first handoff waited for the earlier hit, so that hit is over once it has gone.
    await fulfillment(of: [first.done], timeout: 5)

    let later = HandOffRecord()
    later.ask(order, pane)
    await settle()
    XCTAssertEqual(later.events, [], "the handoff went while the newer hit still ran")

    newer.returns(.rotationFinishing)
    await fulfillment(of: [later.done], timeout: 5)
    XCTAssertEqual(later.events, ["failed: a rotation is finishing"])
  }

  /// ⟲ Each pane waits only for its own hit.
  func testAnotherPanesHitHoldsNothingUp() async {
    let order = LimitHandOffOrder()
    let hit = HeldHit()
    let record = HandOffRecord()
    order.limitHit(UUID(), hit.limitHit)

    record.ask(order, pane)

    XCTAssertEqual(record.events, ["handOff"])
    hit.returns(.noRotation)
  }

  /// Lets every task on the main actor that can run, run.
  private func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(nanoseconds: 50_000_000)
  }
}

/// A fake arbiter's limit hit: it returns what the test gives it, when it gives it.
private final class HeldHit: @unchecked Sendable {
  private let lock = NSLock()
  private var entered = false
  private let outcomes: AsyncStream<LimitHitOutcome>
  private let gate: AsyncStream<LimitHitOutcome>.Continuation

  init() {
    (outcomes, gate) = AsyncStream.makeStream()
  }

  var limitHit: @Sendable () async -> LimitHitOutcome {
    { [self] in
      lock.withLock { entered = true }
      for await outcome in outcomes { return outcome }
      return .noRotation
    }
  }

  func returns(_ outcome: LimitHitOutcome) {
    gate.yield(outcome)
    gate.finish()
  }

  /// Whether the hit started within `seconds`.
  func isEntered(within seconds: TimeInterval) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if lock.withLock({ entered }) { return true }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return false
  }
}

/// What came of one handoff asked: "handOff", or "failed: <reason>".
@MainActor
private final class HandOffRecord {
  private(set) var events: [String] = []
  let done = XCTestExpectation(description: "the handoff was decided")

  func ask(_ order: LimitHandOffOrder, _ pane: UUID) {
    order.handOff(pane) { [self] in
      events.append("handOff")
      done.fulfill()
    } failed: { [self] reason in
      events.append("failed: \(reason)")
      done.fulfill()
    }
  }
}
