import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// K3 (10-23 QA T3): after Cancel on a held "Rotating when the agent pauses.", the PREVIOUS rotation's "Rotated. The
/// fresh session confirmed the handoff." and Show Handoff came back, with no new rotation. With no run and nothing
/// waiting, the status fell back to the last phase the coordinator passed — the old `rotated` — and the App took that
/// for a rotation just done: a new Done banner, and off screen a second "Rotated" notice.
final class RotatedStatusTests: XCTestCase {
  /// ⟲ A rotation due again and then cancelled never brings the last rotation's Done back.
  func testACancelledHoldNeverBringsTheLastRotationBack() async throws {
    let fixture = try await RotationFixture.make()
    let done = try await unwrap(await fixture.rotateFullyWithin())
    XCTAssertEqual(done.phase, .rotated)
    let second = fixture.second
    let before = fixture.statuses.all.count
    // Rotate Now on the fresh session while its box holds a draft: held at the safe point.
    let held = await fixture.coordinator.observe(
      fixture.observation(second.generation, fraction: 0.10, input: .busy("a draft"), owner: .rotateNow))
    XCTAssertEqual(held.phase, .awaitingSafePoint)

    await fixture.coordinator.command(.cancel)
    let after = await fixture.coordinator.observe(fixture.observation(second.generation, fraction: 0.10, input: .busy("a draft")))

    XCTAssertNotEqual(after.phase, .rotated, "the last rotation's Done came back after Cancel")
    let published = fixture.statuses.all.dropFirst(before).map(\.phase)
    XCTAssertFalse(published.contains(.rotated), "a rotated status was published after the hold: \(published)")
    await expectEqual(await fixture.launcher.requests.count, 1, "a second rotation started")
  }

  /// ⟲ review-kickoff LOW-1: an observation that lands while the won run gives its lease back — one that holds a new
  /// rotation at the safe point — never swallows this rotation's Done: the App still hears `rotated` (its banner, its
  /// notice, F5's `.moved`), then the hold.
  func testAnObservationAsTheLeaseGoesNeverSwallowsTheDone() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let held = fixture.observation(fixture.second.generation, fraction: 0.10, input: .busy("a draft"), owner: .rotateNow)
    await coordinator.setBeforeLeaseRelease { _ = await coordinator.observe(held) }

    let done = try await unwrap(await fixture.rotateFullyWithin())

    let phases = fixture.statuses.all.map(\.phase)
    XCTAssertTrue(phases.contains(.rotated), "the Done never reached the App: \(phases)")
    XCTAssertEqual(done.phase, .awaitingSafePoint, "the observation in the window holds the next rotation")
  }

  /// The Done status stands after the rotation until a rotation is due again.
  func testTheDoneStatusStandsUntilARotationIsDueAgain() async throws {
    let fixture = try await RotationFixture.make()
    _ = try await unwrap(await fixture.rotateFullyWithin())
    let quiet = await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.10))
    XCTAssertEqual(quiet.phase, .rotated)
  }
}
