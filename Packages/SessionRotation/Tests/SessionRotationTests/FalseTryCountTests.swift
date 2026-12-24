import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// CX8g: a try that never wrote anything is no start against the hourly cap on Codex. No byte typed, no successor launched: `forgettingStart`, the same as the toggle's stop. A real failure keeps its count, and Claude's rotation doesn't change.
final class FalseTryCountTests: XCTestCase {
  private func codex() async throws -> RotationFixture { try await RotationFixture.make(account: .codexPersonal) }

  private func starts(_ fixture: RotationFixture) async -> Int { await fixture.coordinator.guards.automaticStarts.count }

  func testAKeyDuringACodexResizeLookPreservesTheOwnersStop() async throws {
    let fixture = try await codex()
    let coordinator = fixture.coordinator
    let predecessor = fixture.first
    await fixture.control.setWriteOutcome(.held("Pane resized"))
    await fixture.control.setAcrossResize(true)
    await fixture.control.setOnResizeLook { await coordinator.activity(.userInput, of: predecessor) }

    await coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .youTyped)
    let guards = await coordinator.guards
    XCTAssertTrue(guards.isStoppedByUser)
    XCTAssertEqual(guards.consecutiveFailures, 0)
    let launched = await fixture.launcher.launched
    XCTAssertTrue(launched.isEmpty)
  }

  /// ⟲ Mutant: no `forgettingStart` at the rollback. The verdict held the request at its write: back to the safe point, with its reason, and no start spent.
  func testAHeldWriteIsNoStartOnCodex() async throws {
    let fixture = try await codex()
    await fixture.control.setWriteOutcome(.held("A dialog shows."))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.wait, .notAtPrompt("A dialog shows."))
    let spent = await starts(fixture)
    XCTAssertEqual(spent, 0)
    let failures = await fixture.coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 0)
  }

  /// ⟲ A request typed and left in the box spent a try: its start stands, and it is a failure, as ever.
  func testARequestLeftInTheBoxKeepsItsStart() async throws {
    let fixture = try await codex()
    await fixture.control.setWriteOutcome(.leftInTheBox)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .inputNotConfirmed)
    let spent = await starts(fixture)
    XCTAssertEqual(spent, 1)
    let failures = await fixture.coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 1)
  }

  /// ⟲ Mutant: `hasSpentAnything` never set on a write. A request that went in spent a try, whatever stopped the run after it, and a key is no failure: its start stands.
  func testATypedRequestTheOwnerStoppedKeepsItsStart() async throws {
    let fixture = try await codex()
    let coordinator = fixture.coordinator
    let first = fixture.first
    await fixture.control.setOnWrite { await coordinator.activity(.userInput, of: first) }
    await coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .youTyped)
    let spent = await starts(fixture)
    XCTAssertEqual(spent, 1)
  }

  /// ⟲ Mutant: `hasSpentAnything` never set at the launch. A run the owner typed into after its fresh session started spent one: it isn't a failure, and its start stands all the same.
  func testATryPastItsLaunchKeepsItsStart() async throws {
    let fixture = try await codex()
    let coordinator = fixture.coordinator
    let first = fixture.first
    await fixture.launcher.setOnLaunch { await coordinator.activity(.userInput, of: first) }
    // A usage limit's built handoff: no request is typed, so only the launch spends the try.
    await coordinator.observe(fixture.observation(fraction: 0.2, input: .limitBlocked, usage: .limit(RotationTarget(account: .codexPersonal, model: "gpt-6-luna"))))
    let status = await coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .youTyped)
    let launched = await fixture.launcher.requests.count
    XCTAssertEqual(launched, 1)
    let spent = await starts(fixture)
    XCTAssertEqual(spent, 1)
  }

  /// ⟲ A real failure with nothing written keeps what it always had, on Codex too: a launch refused.
  func testALaunchRefusedKeepsItsCountOnCodex() async throws {
    let fixture = try await codex()
    await fixture.launcher.setRefusal("Open this folder once in Codex first.")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .successorDidNotStart("Open this folder once in Codex first."))
    let spent = await starts(fixture)
    XCTAssertEqual(spent, 1)
    let failures = await fixture.coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 1)
  }

  /// ⟲ A draft at the first look typed nothing: no start. The stop itself stands, until Try Again.
  func testADraftAtTheFirstLookIsNoStart() async throws {
    let fixture = try await codex()
    await fixture.control.setUnsentInput(.draft)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .unsentDraft)
    let spent = await starts(fixture)
    XCTAssertEqual(spent, 0)
    let stopped = await fixture.coordinator.guards.isStoppedByUser
    XCTAssertTrue(stopped)
  }

  /// ⟲ Mutant: the rule on Claude too. Claude's rotation doesn't change: a held write keeps its start.
  func testClaudesHeldWriteKeepsItsStart() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setWriteOutcome(.held("A dialog shows."))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    _ = await fixture.coordinator.waitForRun()
    let spent = await starts(fixture)
    XCTAssertEqual(spent, 1)
  }

  /// ⟲ Mutant: the look across a resize not asked. A write held while the size moved counts toward no held-write bound, so it never turns into the failure that bound makes. Any other held write still does.
  func testAHoldWhileTheSizeMovesNeverReachesTheBound() async throws {
    let fixture = try await codex()
    await fixture.control.setWriteOutcome(.held("the size moved"))
    await fixture.control.setAcrossResize(true)
    for _ in 0..<(RotationCoordinator.heldWriteLimit + 1) {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
      _ = await fixture.coordinator.waitForRun()
    }
    let status = await fixture.coordinator.status
    if case .writeHeld? = status.lastRollback { XCTFail("\(status)") }
    let failures = await fixture.coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 0)
    let held = await fixture.coordinator.heldRequestWrites
    XCTAssertEqual(held, 0)
  }

  /// ⟲ Mutant: no provider check on the look across a resize. Claude's rotation is proven live and doesn't change: only a Codex look reads across a size change, so Claude's third held write reaches its bound, resize or not, as on main.
  func testClaudesHeldWriteAcrossAResizeKeepsItsBound() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setWriteOutcome(.held("agent is working"))
    await fixture.control.setAcrossResize(true)
    for _ in 0..<RotationCoordinator.heldWriteLimit {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
      _ = await fixture.coordinator.waitForRun()
    }
    let status = await fixture.coordinator.status
    XCTAssertEqual(status.lastRollback, .writeHeld("agent is working"))
    let failures = await fixture.coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 1)
  }

  /// ⟲ Mutant: no provider check on `wasStoppedAtTheBox`. Try Again on a stop at the box, an automatic plan under its marks. Claude's stays as it was: the banner goes, and nothing waits. On Codex the same click waits for the box, in its words.
  func testTryAgainAtTheBoxChangesOnlyOnCodex() async throws {
    let words = "You have text typed in this session."
    for (fixture, isCodex) in [(try await RotationFixture.make(), false), (try await codex(), true)] {
      await fixture.control.setUnsentInput(.draft)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
      let stopped = await fixture.coordinator.waitForRun()
      XCTAssertEqual(stopped.lastRollback, .unsentDraft, "\(isCodex)")
      await fixture.coordinator.observe(fixture.observation(fraction: 0.2, input: .idleHold(words), owner: .tryAgain))
      let status = await fixture.coordinator.status
      XCTAssertEqual(status.wait, isCodex ? .idleHold(words) : nil, "\(isCodex)")
      let request = await fixture.coordinator.request
      XCTAssertEqual(request != nil, isCodex, "\(isCodex)")
    }
  }
}
