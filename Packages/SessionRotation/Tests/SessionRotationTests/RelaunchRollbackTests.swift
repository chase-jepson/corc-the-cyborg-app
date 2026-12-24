import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-i1c N-E: a staged same-kind successor holds its predecessor's name number, so a Relaunch of the
/// exited predecessor mid-rotation got another number (and, its agent counted live, a new agent) until
/// the rotation ended. A Relaunch of the rotation's predecessor rolls the rotation back first.
final class RelaunchRollbackTests: XCTestCase {
  /// ⟲ The relaunched predecessor's rotation rolls back — its staged successor ends — before this returns.
  func testARelaunchOfThePredecessorRollsItsRotationBackFirst() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())  // the successor is staged, awaiting ready

    await fixture.coordinator.rollBackForRelaunch(of: fixture.first)

    let status = await fixture.coordinator.status
    fixture.turnEnds.release.signal()
    XCTAssertEqual(status.phase, .rolledBack, "the relaunch went on with the rotation running")
    XCTAssertEqual(status.lastRollback, .cancelled)
    await expectTrue(await fixture.log.contains("end#\(fixture.second.generation)"), "the staged successor still runs")
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, .first)
    XCTAssertNil(lineage.rotation)
  }

  /// ⟲ A relaunch of any other generation leaves the rotation alone.
  func testARelaunchOfAnotherGenerationLeavesTheRotation() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())

    await fixture.coordinator.rollBackForRelaunch(of: fixture.second)
    await fixture.coordinator.rollBackForRelaunch(of: AgentRef(agentID: AgentID(), generation: .first))
    fixture.turnEnds.release.signal()

    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
  }

  /// No rotation runs: nothing happens, and it returns at once.
  func testWithNoRotationNothingHappens() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.rollBackForRelaunch(of: fixture.first)
    let status = await fixture.coordinator.status
    XCTAssertEqual(status.phase, .nominal)
    XCTAssertNil(status.lastRollback)
  }
}
