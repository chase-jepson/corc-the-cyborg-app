import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// A held Continue has no time limit (Chase, 2026-11-05: "Send it whenever ready"). It goes when the fresh session's pane is ready, however late,
/// once only, and never after a key or a turn in that pane. A later rotation and an owner's Cancel end it. It holds for Claude and Codex alike.
final class HeldContinueTests: XCTestCase {
  private static let eightHours: TimeInterval = 8 * 60 * 60

  /// A rotation that won, with its first Continue held at the write: one line went (the handoff request), and one was refused.
  private func heldContinue(account: Subscription = RotationFixture.account) async throws -> RotationFixture {
    let fixture = try await RotationFixture.make(account: account)
    await fixture.control.queueWriteOutcomes([.recorded, .held("agent is working")])
    await fixture.rotateFully()
    await expectEqual(await fixture.coordinator.pendingContinue, fixture.second)
    return fixture
  }

  private func continues(_ fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
  }

  private func readyInSuccessor(_ fixture: RotationFixture) async {
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
  }

  /// ⟲ Mutant "the 10 minutes come back": it was dropped at 10 minutes. Now it goes eight hours on, on both providers.
  func testAHeldContinueGoesHoursLaterOnBothProviders() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let fixture = try await heldContinue(account: account)
      fixture.clock.advance(by: Self.eightHours)
      await readyInSuccessor(fixture)
      await expectNil(await fixture.coordinator.pendingContinue, "\(account)")
      await expectEqual(await continues(fixture), 2, "\(account): the held one, then the one that went")
    }
  }

  /// ⟲ Mutant "a write that went keeps it": it goes once only.
  func testAHeldContinueGoesOnlyOnce() async throws {
    let fixture = try await heldContinue()
    fixture.clock.advance(by: Self.eightHours)
    await readyInSuccessor(fixture)
    await readyInSuccessor(fixture)
    fixture.clock.advance(by: Self.eightHours)
    await readyInSuccessor(fixture)
    await expectEqual(await continues(fixture), 2, "the held try and one write")
  }

  /// ⟲ Mutant "activity keeps it": a key in that pane ends it, and hours later nothing comes back.
  func testAKeyInThePaneEndsItForGood() async throws {
    let fixture = try await heldContinue()
    await fixture.coordinator.activity(.userInput, of: fixture.second)
    fixture.clock.advance(by: Self.eightHours)
    await readyInSuccessor(fixture)
    await expectNil(await fixture.coordinator.pendingContinue)
    await expectEqual(await continues(fixture), 1)
  }

  /// A turn in that pane ends it the same way, whatever started that turn.
  func testATurnInThePaneEndsItForGood() async throws {
    let turns: [AgentActivity] = [.turnStarted(prompt: "from a message"), .turnStartedOnItsOwn, .backgroundTaskTurnStarted]
    for turn in turns {
      let fixture = try await heldContinue()
      await fixture.coordinator.activity(turn, of: fixture.second)
      fixture.clock.advance(by: Self.eightHours)
      await readyInSuccessor(fixture)
      await expectEqual(await continues(fixture), 1, "\(turn)")
    }
  }

  /// ⟲ Mutant "Cancel leaves it": with no time limit it would start the work hours after the owner said stop.
  func testAnOwnersCancelEndsIt() async throws {
    let fixture = try await heldContinue()
    await fixture.coordinator.command(.cancel)
    await expectNil(await fixture.coordinator.pendingContinue)
    fixture.clock.advance(by: Self.eightHours)
    await readyInSuccessor(fixture)
    await expectEqual(await continues(fixture), 1)
  }

  /// ⟲ Mutant "a Cancel at the switch is forgotten": the click lands while the fresh session takes the cell, where no rollback can act on it.
  func testACancelDuringTheSwitchHoldsNoContinue() async throws {
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.launcher.setAdoptGate(gate)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.launcher.adopting.wait())
    await fixture.coordinator.command(.cancel)
    gate.signal()
    await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated)
    await expectNil(await fixture.coordinator.pendingContinue)
    await readyInSuccessor(fixture)
    await expectEqual(await continues(fixture), 0)
  }

  /// ⟲ Mutant "a later run keeps it": a later rotation of that session ends it when it starts, also one that rolls back and leaves that session in place.
  func testALaterRotationEndsIt() async throws {
    let fixture = try await heldContinue()
    await fixture.launcher.setFailure("no launch")
    let target = RotationTarget(account: .claudeWork, model: RotationFixture.model)
    await fixture.coordinator.observe(
      fixture.observation(fixture.second.generation, input: .limitBlocked, usage: .limit(target)))
    await expectNil(await fixture.coordinator.pendingContinue)
    await expectEqual(await fixture.coordinator.waitForRun().phase, .rolledBack)
    await expectNil(await fixture.coordinator.pendingContinue)
    fixture.clock.advance(by: Self.eightHours)
    await readyInSuccessor(fixture)
    await expectEqual(await continues(fixture), 1)
  }
}
