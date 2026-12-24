import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// Two lanes' rules in one run (lane-rot4b J3). Lane-cl4: a session with a teammate holds every rotation until
/// Rotate Anyway, the owner's own included. Lane-rot4: an agent that went on after its handoff — a teammate's
/// idle notice starts one more turn under the same prompt — gives no handoff (`TurnEnd.wentOnAfterItsReply`), and
/// the run goes back to the safe point as for any turn the agent started on its own. A team lead meets both.
final class TeamLeadHandoffRetryTests: XCTestCase {
  private let one = SessionDependents(teammates: 1)

  /// ⟲ Rotate Now asks on the banner; Rotate Anyway lets it run. The lead goes on after its handoff: back to the
  /// safe point, no fresh session, no failed try — and the retry starts with no second question, for the owner
  /// already passed that teammate. The second such try in a row holds until Try Again: two handoff turns were
  /// spent, no more, and the lead is never retired. Try Again starts the kept request once.
  func testATeamLeadThatGoesOnAfterItsHandoffTwiceHoldsUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.wentOnAfterItsReply)

    let asked = await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow, dependents: one))
    XCTAssertEqual(asked.phase, .pending)
    XCTAssertEqual(asked.wait, .subAgentsRunning(one), "Rotate Now asks first")
    await expectEqual(await fixture.control.writes.count, 0, "nothing is typed before the owner's word")

    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateAnyway, dependents: one))
    let first = await fixture.runEnd()
    XCTAssertEqual(first?.phase, .awaitingSafePoint)
    XCTAssertEqual(first?.wait, .notAtPrompt(RotationRollback.keptWorkingAfterHandoff.description))
    XCTAssertEqual(first?.lastRollback, .keptWorkingAfterHandoff, "its own words at the safe point (Q121), no failed try")
    await expectEqual(await fixture.control.writes.count, 1)

    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, dependents: one))
    let second = await fixture.runEnd()
    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .keptWorkingAfterHandoff, "the second in a row holds until Try Again")
    await expectEqual(await fixture.control.writes.count, 2, "the retry asked for no second Rotate Anyway")
    await expectEqual(await fixture.launcher.requests.count, 0, "no fresh session was spent")
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0)
    XCTAssertEqual(guards.goalRollbacks, 2)
    XCTAssertFalse(guards.isStoppedByUser, "no one typed")

    for fraction in [0.10, 0.95] {
      let held = await fixture.coordinator.observe(fixture.observation(fraction: fraction, dependents: one))
      XCTAssertEqual(held.wait, .keptWorkingAfterHandoff, "at \(fraction)")
    }
    await expectEqual(await fixture.control.writes.count, 2, "a held rotation types nothing")
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the lead was retired: \(log)")

    fixture.turnEnds.setHandoff(.handoff(status: "working"))
    await fixture.control.queueDependents([one, one])
    await fixture.coordinator.command(.tryAgain)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, dependents: one))
    let retried = await fixture.runEnd()
    XCTAssertEqual(retried?.phase, .rotated)
    let lead = fixture.first
    let requests = await fixture.control.writes.filter { $0.1 == lead }.count
    XCTAssertEqual(requests, 3, "Try Again started the kept request once")
  }
}
