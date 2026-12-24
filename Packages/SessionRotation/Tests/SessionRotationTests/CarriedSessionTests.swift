import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// Chase's Q119 (2026-10-12): the fresh session keeps the model and the permission mode the session has now. A
/// `/model` change and plan mode carried over; with nothing carried it starts as before, on the model the session
/// started on, in the owner's default mode. A move to a target the owner picked keeps that target's model.
final class CarriedSessionTests: XCTestCase {
  /// ⟲ The launch runs on the carried model and passes the carried mode; the journal records that model, so the
  /// next rotation starts from it too.
  func testTheFreshSessionKeepsTheModelAndTheModeNow() async throws {
    let fixture = try await RotationFixture.make()
    let carried = CarriedSession(model: "claude-sonnet-5-5", permissionMode: "plan")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: carried))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.target, RotationTarget(account: RotationFixture.account, model: "claude-sonnet-5-5"))
    XCTAssertEqual(launch.permissionMode, "plan")
    XCTAssertTrue(launch.keepsName, "K2: a carried model renamed the pane to the CLI's full id")
    let lineage = try await fixture.lineage()
    let active = try XCTUnwrap(lineage.activeGeneration)
    XCTAssertEqual(lineage.record(of: active)?.start.model, "claude-sonnet-5-5")
  }

  /// ⟲ Nothing carried: the session's own launch model, and no mode — as before Q119.
  func testWithNothingCarriedItStartsAsBefore() async throws {
    let fixture = try await RotationFixture.make()
    _ = await fixture.rotateFullyWithin()
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.target, RotationTarget(account: RotationFixture.account, model: RotationFixture.model))
    XCTAssertNil(launch.permissionMode)
  }

  /// ⟲ The owner's Rotate To names its own model: that one runs; the session's mode still carries.
  func testAnOwnersTargetKeepsItsModel() async throws {
    let fixture = try await RotationFixture.make()
    let carried = CarriedSession(model: "claude-sonnet-5-5", permissionMode: "acceptEdits")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, carried: carried))
    await fixture.coordinator.rotate(
      to: RotationFixture.account, model: "haiku", reason: .owner, handoff: .agentWritten)
    _ = await fixture.runEnd()
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.target.model, "haiku")
    XCTAssertEqual(launch.permissionMode, "acceptEdits")
    XCTAssertFalse(launch.keepsName, "the owner's pick names the fresh session")
  }

  // MARK: Read when the fresh session launches (review-rq MUST-1)

  /// ⟲ The run began on "auto" (and sonnet); the handoff request's own prompt then named "default" (and the session
  /// is on haiku): the fresh session launches in "default" on haiku — Claude fires no hook on Shift+Tab, so the mode
  /// known at the start can be old. The journal records the model it launched on.
  func testTheLaunchTakesTheNewestModeAndModel() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let newer = fixture.observation(fraction: 0.95, carried: CarriedSession(model: "claude-haiku-5-5", permissionMode: "default"))
    await fixture.control.setOnTurnLook { _ = await coordinator.observe(newer) }
    await coordinator.observe(
      fixture.observation(fraction: 0.95, carried: CarriedSession(model: "claude-sonnet-5-5", permissionMode: "auto")))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.permissionMode, "default", "a stale mode reached the fresh session")
    XCTAssertEqual(launch.target.model, "claude-haiku-5-5")
    let lineage = try await fixture.lineage()
    let active = try XCTUnwrap(lineage.activeGeneration)
    XCTAssertEqual(lineage.record(of: active)?.start.model, "claude-haiku-5-5")
  }

  /// ⟲ Back on the model it started on by the launch: that one, not the one known when the run began.
  func testBackOnItsFirstModelTheSessionKeepsIt() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let back = fixture.observation(fraction: 0.95, carried: CarriedSession(model: nil, permissionMode: "plan"))
    await fixture.control.setOnTurnLook { _ = await coordinator.observe(back) }
    await coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(model: "claude-sonnet-5-5")))
    _ = await fixture.runEnd()
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.target.model, RotationFixture.model)
    XCTAssertEqual(launch.permissionMode, "plan")
  }

  // MARK: Bypass permissions (Chase, 2026-10-15)

  /// ⟲ On the same account bypass carries: that account accepted Claude's bypass warning, since the session runs
  /// in that mode there. Nothing to say on the Done banner.
  func testBypassCarriesOnTheSameAccount() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(permissionMode: "bypassPermissions")))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.permissionMode, "bypassPermissions")
    XCTAssertNil(status?.launchNote)
  }

  /// ⟲ A move to another account may meet Claude's bypass warning there, and a hidden fresh session would wait at
  /// it: it starts in the owner's default mode, and the Done banner says why. Any other mode still carries.
  func testBypassToAnotherAccountFallsBackAndSaysSo() async throws {
    for (mode, carried) in [("bypassPermissions", nil), ("plan", "plan")] as [(String, String?)] {
      let fixture = try await RotationFixture.make()
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10, carried: CarriedSession(permissionMode: mode)))
      await fixture.coordinator.rotate(to: .claudeWork, model: "opus", reason: .owner, handoff: .agentWritten)
      let status = await fixture.runEnd()
      XCTAssertEqual(status?.phase, .rotated, mode)
      let launch = try await unwrap(await fixture.launcher.requests.first)
      XCTAssertEqual(launch.target.account, .claudeWork, mode)
      XCTAssertEqual(launch.permissionMode, carried, mode)
      XCTAssertEqual(
        status?.launchNote,
        carried == nil
          ? "Bypass permissions didn't carry over to the other account: the fresh session started in your default permission mode."
          : nil, mode)
    }
  }

  // MARK: review-rq delta L1, L2

  /// ⟲ The bypass rule, pure: bypass carries only from a written handoff to the same, known account. A built
  /// handoff (no turn ran: its bypass may be stale) and an account the journal can't name fail closed, each with
  /// its note; a Codex target gets none. Every other mode carries as read, a built handoff's too.
  func testTheBypassRuleFailsClosed() {
    let same = RotationTarget(account: .claudePersonal, model: "opus")
    let built = RotationCoordinator.carriedMode(
      "bypassPermissions", origin: .commandOSBuilt, predecessorAccount: .claudePersonal, target: same)
    XCTAssertNil(built.mode)
    XCTAssertEqual(
      built.note,
      "Bypass permissions didn't carry over: Corc built this handoff without a turn, so it couldn't confirm your current mode.")
    let unknown = RotationCoordinator.carriedMode("bypassPermissions", origin: .agentWritten, predecessorAccount: nil, target: same)
    XCTAssertNil(unknown.mode, "an account the journal can't name fails closed")
    XCTAssertEqual(
      unknown.note,
      "Bypass permissions didn't carry over: Corc couldn't tell which account accepted it, so the fresh session started in your default permission mode.")
    let written = RotationCoordinator.carriedMode(
      "bypassPermissions", origin: .agentWritten, predecessorAccount: .claudePersonal, target: same)
    XCTAssertEqual(written.mode, "bypassPermissions")
    XCTAssertNil(written.note)
    let codex = RotationCoordinator.carriedMode(
      "bypassPermissions", origin: .agentWritten, predecessorAccount: .claudePersonal,
      target: RotationTarget(account: .codexPersonal, model: "gpt-6-sol"))
    XCTAssertNil(codex.mode)
    XCTAssertNil(codex.note)
    for mode in ["plan", "auto", "default"] {
      XCTAssertEqual(
        RotationCoordinator.carriedMode(mode, origin: .commandOSBuilt, predecessorAccount: nil, target: same).mode, mode)
    }
  }

  /// ⟲ End to end: a full context's Start Fresh Session with bypass known starts the fresh session in the default
  /// mode, and the Done status says why.
  func testABuiltHandoffNeverCarriesBypass() async throws {
    let fixture = try await RotationFixture.make()
    let carried = CarriedSession(permissionMode: "bypassPermissions")
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession, carried: carried))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertNil(launch.permissionMode)
    XCTAssertEqual(
      status?.launchNote,
      "Bypass permissions didn't carry over: Corc built this handoff without a turn, so it couldn't confirm your current mode.")
  }
}
