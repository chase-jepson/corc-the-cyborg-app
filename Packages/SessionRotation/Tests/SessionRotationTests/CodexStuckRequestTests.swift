import Foundation
import XCTest
@testable import SessionRotation

/// CX8j's review: a Codex handoff request left in the box keeps an owner's request standing, so his erase goes on. That standing request must not outlive his word. Rotation Off wins, it has the automatic plan's bound, and it stands for nothing but his own click on a real stuck write.
final class CodexStuckRequestTests: XCTestCase {
  private let boxWords = "Corc's handoff request is in this session's box. Erase it, and the rotation goes on."
  private let off = RotationTrigger(minimumNotice: 0, mode: .off)

  /// An owner's Rotate Now at 2 %, its request left in the box once. The request stands.
  private func stuckRotateNow() async throws -> RotationFixture {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueWriteOutcomes([.leftInTheBox])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, owner: .rotateNow))
    let stuck = await fixture.runEnd()
    XCTAssertEqual(stuck?.wait, .idleHold(boxWords))
    let request = await fixture.coordinator.request
    XCTAssertNotNil(request)
    return fixture
  }

  private func writes(_ fixture: RotationFixture) async -> Int { await fixture.control.writtenLines.filter { !$0.hasSuffix("Continue with the next step from the handoff.") }.count }

  // MARK: What may stand

  /// ⟲ Mutant: the rollback keeps any plan's request. A request skips Rotation Off and every automatic hold, so an automatic plan must never become one.
  func testAnAutomaticPlanLeavesNoRequest() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueWriteOutcomes([.leftInTheBox])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    _ = await fixture.runEnd()
    let request = await fixture.coordinator.request
    XCTAssertNil(request)
  }

  /// ⟲ Mutant: an Enter that went marks the box too. It left no text to erase, so nothing waits for an erase, and the words would be false.
  func testAnEnterThatWentLeavesNoWaitAtTheBox() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueWriteOutcomes([.uncertain])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, owner: .rotateNow))
    let ended = await fixture.runEnd()
    XCTAssertNil(ended?.wait)
  }

  // MARK: The bound (review-echo L2)

  /// ⟲ Mutant: no bound on the owner's request. The same write left in the box each time, and the box reads empty after each. It stops at 2 failures, as an automatic plan does: the request goes, no wait stands, and the failure's the last word. One click was 9 writes and 9 failures.
  func testAnOwnersStuckRequestStopsAtAnAutomaticPlansBound() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.setWriteOutcome(.leftInTheBox)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, owner: .rotateNow))
    _ = await fixture.runEnd()
    for _ in 0..<8 {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.02))
      _ = await fixture.runEnd()
    }
    let written = await writes(fixture)
    XCTAssertEqual(written, 2)
    let failures = await fixture.coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 2)
    let request = await fixture.coordinator.request
    XCTAssertNil(request)
    let status = await fixture.coordinator.status
    XCTAssertNil(status.wait)
    XCTAssertEqual(status.lastRollback, .inputNotConfirmed)

    let automatic = try await RotationFixture.make(account: .codexPersonal)
    await automatic.control.setWriteOutcome(.leftInTheBox)
    for _ in 0..<9 {
      await automatic.coordinator.observe(automatic.observation(fraction: 0.95))
      _ = await automatic.runEnd()
    }
    let automaticWrites = await writes(automatic)
    XCTAssertEqual(automaticWrites, written, "the same bound")
  }

  /// ⟲ Mutant: the bound counts past a click. Try Again is a new word, and it gets the two tries the first click had.
  func testTryAgainStartsTheBoundOver() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.setWriteOutcome(.leftInTheBox)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, owner: .rotateNow))
    _ = await fixture.runEnd()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02))
    _ = await fixture.runEnd()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, owner: .tryAgain))
    _ = await fixture.runEnd()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02))
    _ = await fixture.runEnd()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02))
    _ = await fixture.runEnd()
    let written = await writes(fixture)
    XCTAssertEqual(written, 4)
  }

  // MARK: Rotation Off always wins (review-echo F2)

  /// ⟲ Mutant: no drop at the observation. A stuck Rotate Now at 2 %, Rotation Off set later: the banner stops saying "the rotation goes on" at once, and the erase hours on starts nothing, also with Rotation back on.
  func testRotationOffDropsAStuckRequest() async throws {
    let fixture = try await stuckRotateNow()
    fixture.clock.advance(by: 9 * 3600)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.02, input: .idleHold(boxWords), settings: off))
    XCTAssertNil(held.wait)
    let request = await fixture.coordinator.request
    XCTAssertNil(request)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, settings: off))
    _ = await fixture.runEnd()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02))
    _ = await fixture.runEnd()
    let written = await writes(fixture)
    XCTAssertEqual(written, 1)
  }

  /// ⟲ Mutant: the opt-out not asked. The same for an agent opted out.
  func testAnOptOutDropsAStuckRequest() async throws {
    let fixture = try await stuckRotateNow()
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.02, input: .idleHold(boxWords), isOptedOut: true))
    XCTAssertNil(held.wait)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, isOptedOut: true))
    _ = await fixture.runEnd()
    let written = await writes(fixture)
    XCTAssertEqual(written, 1)
  }

  /// ⟲ Mutant: any request drops at Rotation Off. His click under Rotation Off is his own word, as it always was: one waiting for its safe point stands and goes. So does a new click on a request that was dropped.
  func testAClickUnderRotationOffStillGoes() async throws {
    let fresh = try await RotationFixture.make(account: .codexPersonal)
    await fresh.coordinator.observe(fresh.observation(fraction: 0.02, input: .busy("The agent is working."), owner: .rotateNow, settings: off))
    let waiting = await fresh.coordinator.request
    XCTAssertNotNil(waiting, "a click waiting for its safe point")
    await fresh.coordinator.observe(fresh.observation(fraction: 0.02, settings: off))
    let ended = await fresh.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)

    let fixture = try await stuckRotateNow()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, settings: off))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02, owner: .rotateNow, settings: off))
    _ = await fixture.runEnd()
    let written = await writes(fixture)
    XCTAssertEqual(written, 2, "the new click")
  }
}
