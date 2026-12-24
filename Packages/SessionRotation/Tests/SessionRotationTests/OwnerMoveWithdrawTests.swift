import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-f5d round 3 LOW-2: F5 stops the owner's move it sent (Rotate To, Hand Off) by withdrawing that
/// move — its request while it waits, its run before cutover. Cancel cleared any request, so an owner's
/// Rotate Now or Start Fresh sent just before F5's stop was dropped too.
final class OwnerMoveWithdrawTests: XCTestCase {
  private let target = RotationTarget(account: .claudeWork, model: "opus")

  /// ⟲ The owner's Rotate Now, sent after F5's move and before F5 withdraws it, still runs — on the
  /// session's own account, as Rotate Now does.
  func testANewerRotateNowSurvivesTheWithdrawal() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    await coordinator.observe(fixture.observation(fraction: 0.1, input: .busy("The agent is working.")))
    await coordinator.rotate(to: target.account, model: target.model, reason: .owner, handoff: .agentWritten)
    await coordinator.command(.rotateNow)

    await coordinator.withdraw(to: target, reason: .owner)

    await coordinator.observe(fixture.observation(fraction: 0.1))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "the owner's Rotate Now was dropped")
    let requests = await fixture.launcher.requests
    XCTAssertEqual(requests.map(\.target.account), [RotationFixture.account], "Rotate Now keeps the account")
  }

  /// ⟲ The withdrawn move's own request never starts.
  func testTheWithdrawnRequestNeverStarts() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    await coordinator.observe(fixture.observation(fraction: 0.1, input: .busy("The agent is working.")))
    await coordinator.rotate(to: target.account, model: target.model, reason: .owner, handoff: .agentWritten)

    await coordinator.withdraw(to: target, reason: .owner)

    let status = await coordinator.observe(fixture.observation(fraction: 0.1))
    _ = await fixture.runEnd()
    XCTAssertEqual(status.phase, .nominal)
    await expectEqual(await fixture.control.writtenLines, [], "the withdrawn move asked for a handoff")
    await expectEqual(await fixture.launcher.requests.count, 0)
  }

  /// ⟲ A withdrawal is not Chase's Cancel: a context rotation due in the same episode is not held until
  /// the forced threshold (as F5's automatic moves stop, review-f5d L4).
  func testTheEpisodeIsNotHeld() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    await coordinator.observe(fixture.observation(fraction: 0.8, input: .busy("The agent is working.")))
    await coordinator.rotate(to: target.account, model: target.model, reason: .owner, handoff: .agentWritten)

    await coordinator.withdraw(to: target, reason: .owner)

    let busy = await coordinator.observe(fixture.observation(fraction: 0.8, input: .busy("The agent is working.")))
    XCTAssertNotEqual(busy.wait, .heldByOwner)
    await coordinator.observe(fixture.observation(fraction: 0.8))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "the context rotation was held")
    let requests = await fixture.launcher.requests
    XCTAssertEqual(requests.map(\.target.account), [RotationFixture.account])
  }

  /// ⟲ A run of the withdrawn move rolls back before cutover, as cancelled.
  func testARunOfTheWithdrawnMoveRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    fixture.turnEnds.setHandoff(.waitForRelease)
    await coordinator.observe(fixture.observation(fraction: 0.1))
    await coordinator.rotate(to: target.account, model: target.model, reason: .owner, handoff: .agentWritten)
    await expectTrue(await fixture.turnEnds.entered.wait())

    await coordinator.withdraw(to: target, reason: .owner)

    let ended = await fixture.runEnd()
    fixture.turnEnds.release.signal()
    XCTAssertEqual(ended?.phase, .rolledBack)
    XCTAssertEqual(ended?.lastRollback, .cancelled)
  }

  /// ⟲ A run of another plan — the owner's Rotate Now — goes on.
  func testARunOfAnotherPlanGoesOn() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    fixture.turnEnds.setHandoff(.waitForRelease)
    await coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    await expectTrue(await fixture.turnEnds.entered.wait())

    await coordinator.withdraw(to: target, reason: .owner)
    fixture.turnEnds.release.signal()

    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "a withdrawal stopped another plan's run")
  }

  /// ⟲ The same account and model for another reason is another move: a Hand Off at the limit is not the
  /// Rotate To F5 withdraws.
  func testAMoveOfAnotherReasonStays() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    await coordinator.observe(fixture.observation(fraction: 0.1, input: .busy("The agent is working.")))
    await coordinator.rotate(to: target.account, model: target.model, reason: .usageNear, handoff: .agentWritten)

    await coordinator.withdraw(to: target, reason: .owner)

    await coordinator.observe(fixture.observation(fraction: 0.1))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    let requests = await fixture.launcher.requests
    XCTAssertEqual(requests.map(\.target), [target])
  }
}
