import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// lane-cx3 S3: a Codex `/compact` the owner types records no prompt. Its Enter still stops a
/// rotation (CommandOS can't see what went in, and a completion's text may still be in the prompt), but in
/// its own words — never "You have text typed in this session that isn't sent".
final class UnseenEnterRotationTests: XCTestCase {
  /// ⟲ An unseen Enter in the predecessor stops the run before anything launches, in its own words.
  func testAnUnseenEnterStopsTheRunInItsOwnWords() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setUnsentInput(.unseenEnter)

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.lastRollback, .unseenEnter)
    XCTAssertEqual(
      status.lastRollback?.description,
      "You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? So it keeps "
        + "working. Send your next prompt, then click Try Again.")
    await expectEqual(await fixture.launcher.requests.count, 0, "a fresh session launched over it")
  }

  /// ⟲ At the paused point too: the run rolls back, and the predecessor is never ended.
  func testAnUnseenEnterAtThePausedPointRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueDraftAnswers([false])
    await fixture.control.setUnsentInput(.unseenEnter)

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.lastRollback, .unseenEnter)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired: \(log)")
  }

  /// ⟲ It is the owner's own input: no failure, automatic rotation waits for Try Again. At the pane's prompt with no key since the run started it keeps its own words (CX8d: a person who
  /// pressed nothing else was told "You typed"). Once a key was read it reads "You typed": a prompt went in.
  func testItIsTheOwnersInput() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setUnsentInput(.unseenEnter)
    await fixture.rotateFully()
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0)

    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("enter")))
    XCTAssertEqual(held.wait, .stoppedByYourInput)
    XCTAssertEqual(held.lastRollback, .unseenEnter)
    let noKey = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(noKey.lastRollback, .unseenEnter)
    await fixture.coordinator.activity(.userInput, of: fixture.first)
    let sent = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(sent.lastRollback, .youTyped)
  }

  /// ⟲ Mutant M4, the live false "You typed" (CX8d): a key the coordinator read before the run started is no key since. A person whose Enter stopped this run, and who pressed nothing else, keeps the Enter's own words.
  func testAKeyFromBeforeTheRunIsNotYouTyped() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.activity(.userInput, of: fixture.first)
    await fixture.control.setUnsentInput(.unseenEnter)
    let stopped = await fixture.rotateFully()
    XCTAssertEqual(stopped.lastRollback, .unseenEnter)
    let noKey = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(noKey.lastRollback, .unseenEnter)
  }
}
