import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// lane-rot1 (out of scope there): a successor's first turn that took in other input while it ran — a prompt
/// or a background task's notification (V1i N(b)) — is refused as its readiness reply: its reply may answer
/// that input. Once that turn is over, no
/// reply is coming that could confirm the handoff, so the run rolls back at once, in its own words, not at
/// the 5-minute readiness deadline. It counts as a failed try, as that deadline does.
final class FirstTurnRefusalTests: XCTestCase {
  /// ⟲ The refusal rolls the run back with no time passing on the rotation's clock: the successor ends,
  /// and the predecessor keeps its generation and loses its hold.
  func testAFirstTurnThatTookInAPromptRollsBackAtOnce() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.tookInAnotherPrompt)

    let ended = await fixture.rotateFullyWithin()

    let status = try XCTUnwrap(ended, "the run waited on the readiness deadline")
    XCTAssertEqual(status.phase, .rolledBack)
    XCTAssertEqual(status.lastRollback, .successorTookInAnotherPrompt)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
    await expectTrue(await fixture.log.contains("end#\(fixture.second.generation)"), "the successor still runs")
    await expectTrue(await fixture.log.contains("release#1"), "the predecessor is still held")
  }

  /// The banner's reason, in plain words ("Rotation didn't finish: <reason>.").
  func testTheReasonSaysWhatHappened() {
    XCTAssertEqual(
      RotationRollback.successorTookInAnotherPrompt.description,
      "the fresh session took in other input during its first turn, so Corc couldn't confirm it is ready")
    XCTAssertTrue(RotationRollback.successorTookInAnotherPrompt.isShown)
    XCTAssertFalse(RotationRollback.successorTookInAnotherPrompt.goesBackToTheSafePoint)
  }

  /// ⟲ It counts as `successorNotConfirmed` does: a failed try, and the second in a row pauses automatic
  /// rotation until Try Again.
  func testItCountsAsAFailedTryAsTheDeadlineDoes() async throws {
    let refused = RotationGuards().recordingRollback(.successorTookInAnotherPrompt)
    XCTAssertEqual(refused, RotationGuards().recordingRollback(.successorNotConfirmed))
    XCTAssertEqual(refused.consecutiveFailures, 1)

    for (script, reason) in [
      (FakeTurnEnds.Script.tookInAnotherPrompt, RotationRollback.successorTookInAnotherPrompt),
      (.reply("Hello! How can I help?"), .successorNotConfirmed),
    ] {
      let fixture = try await RotationFixture.make()
      fixture.turnEnds.setFirst(script)
      for _ in 0..<2 {
        let ended = await fixture.rotateFullyWithin()
        XCTAssertEqual(ended?.lastRollback, reason)
      }
      let paused = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
      XCTAssertEqual(paused.wait, .pausedAfterFailures, "\(reason)")
      await expectEqual(await fixture.launcher.requests.count, 2, "\(reason)")
    }
  }
}
