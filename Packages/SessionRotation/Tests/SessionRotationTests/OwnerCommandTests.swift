import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-f3 B4: an owner command applies when it is sent, not at the next observation — Cancel stops a
/// running rotation at once, and Rotate Anyway passes the processes its banner showed. A command never
/// starts a rotation by itself: the next observation, with its fresh scan, does (I4).
final class OwnerCommandTests: XCTestCase {
  /// ⟲ Cancel rolls the running rotation back with no observation after it.
  func testCancelStopsARunningRotationWithoutAnObservation() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    await expectTrue(await fixture.turnEnds.entered.wait())

    await fixture.coordinator.command(.cancel)

    let phase = await phase(of: fixture.coordinator, becoming: .rolledBack, within: 5)
    XCTAssertEqual(phase, .rolledBack, "the rotation went on after Cancel")
    await expectEqual(await fixture.coordinator.status.lastRollback, .cancelled)
    fixture.turnEnds.release.signal()
    _ = await fixture.coordinator.waitForRun()
  }

  /// ⟲ Rotate Anyway passes what the banner showed when it was clicked; a process born after that still
  /// holds (review-f3 round 3 note).
  func testRotateAnywayPassesWhatTheBannerShowed() async throws {
    let fixture = try await RotationFixture.make()
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
    let server = ProtectedOperation(kind: .process, name: "node", pid: 5151)
    let shown = await fixture.coordinator.observe(fixture.observation(fraction: 0.80, protected: [build]))
    XCTAssertEqual(shown.wait, .backgroundProcesses([build]))

    await fixture.coordinator.command(.rotateAnyway)

    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.80, protected: [build, server]))
    XCTAssertEqual(held.wait, .backgroundProcesses([server]))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.80, protected: [build]))
    _ = await fixture.coordinator.waitForRun()
    let written = await fixture.control.writtenLines
    XCTAssertEqual(written.first.map { $0.contains("CORC-HANDOFF-BEGIN") }, true, "the shown build still held: \(written)")
  }

  /// ⟲ review-f3a's recipe: an observation during the run left [build, server] as the last one; the
  /// cutover's look rolls the run back naming [build]. Rotate Anyway, sent as a command, passes what the
  /// banner named — [build] — and the server, never shown, still holds.
  func testRotateAnywayAfterARollbackPassesOnlyWhatTheBannerNamed() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
    let server = ProtectedOperation(kind: .process, name: "node", pid: 5151)
    let during = fixture.observation(fraction: 0.80, protected: [build, server])
    await fixture.control.setOnScan(1) { await coordinator.observe(during) }
    await fixture.control.queueBackgroundScans([[build], [build]])
    async let advanced = fixture.clock.advanceWhenSleeping(by: 2)
    let ended = await fixture.rotateFullyWithin(fraction: 0.80)
    _ = await advanced
    let rolledBack = try XCTUnwrap(ended, "the run never ended")
    XCTAssertEqual(rolledBack.wait, .backgroundProcesses([build]))

    await coordinator.command(.rotateAnyway)

    let next = await coordinator.observe(fixture.observation(fraction: 0.80, protected: [build, server]))
    XCTAssertEqual(next.wait, .backgroundProcesses([server]), "a process the banner never named passed")
  }

  /// ⟲ Rotate Now waits for the next observation; it never starts on the last one.
  func testACommandStartsNothingByItself() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1))

    await fixture.coordinator.command(.rotateNow)

    let afterCommand = await fixture.coordinator.waitForRun()
    XCTAssertNotEqual(afterCommand.phase, .rotated, "started on the last observation")
    await expectEqual(await fixture.control.writtenLines, [])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1))
    await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated, "the next observation did not start it")
  }

  private func phase(
    of coordinator: RotationCoordinator, becoming expected: RotationPhase, within seconds: TimeInterval
  ) async -> RotationPhase {
    let deadline = Date().addingTimeInterval(seconds)
    var phase = await coordinator.status.phase
    while phase != expected, Date() < deadline {
      try? await Task.sleep(nanoseconds: 20_000_000)
      phase = await coordinator.status.phase
    }
    return phase
  }
}
