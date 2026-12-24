import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// CX8d, finding 4 of the first real Codex rotation: the owner turned Type into Codex sessions off during a run. It failed closed, but said the folder wasn't trusted, offered Try Again, counted
/// against the hourly cap and left a session in History. A launch with the toggle off doesn't use the profile that holds the folder's trust, so the run checks the toggle first.
final class TypingTurnedOffRotationTests: XCTestCase {
  private func fixtureWhoseToggleGoesOffAtTheRequest() async throws -> RotationFixture {
    let fixture = try await RotationFixture.make()
    let control = fixture.control
    await control.setOnWrite { await control.setTypingOff(true) }
    return fixture
  }

  /// ⟲ It stops before the launch, in its own words. Nothing starts, and the session stays.
  func testTheToggleStopsTheRunBeforeALaunch() async throws {
    let fixture = try await fixtureWhoseToggleGoesOffAtTheRequest()
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .typingTurnedOff)
    XCTAssertTrue(try XCTUnwrap(status.lastRollback).description.contains("Type into Codex sessions"))
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains { $0.hasPrefix("launch") }, "\(log)")
    XCTAssertFalse(log.contains("end#1"), "\(log)")
  }

  /// ⟲ The toggle comes first: it wins over a launch's own refusal, whose words would be false here.
  func testTheToggleComesBeforeTheLaunchsOwnRefusal() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setTypingOff(true)
    await fixture.launcher.setRefusal("Open this folder once in Codex first.")
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .typingTurnedOff)
  }

  /// ⟲ A try the toggle ended counts for nothing: no failure, no start against the cap, and no session in the journal. On a reload the cap reads the same.
  func testATryTheToggleEndedCountsForNothing() async throws {
    let fixture = try await fixtureWhoseToggleGoesOffAtTheRequest()
    await fixture.rotateFully()
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0)
    XCTAssertTrue(guards.automaticStarts.isEmpty, "\(guards.automaticStarts)")
    XCTAssertFalse(guards.isStoppedByUser, "no Try Again is owed")
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.generations.count, 1, "no session in History")
    XCTAssertTrue(RotationCoordinator.recentSuccessorStarts(in: lineage, before: Date()).isEmpty)
  }

  /// ⟲ A real failure keeps what it always had, as Claude's does: the start stands, and it counts as a failure.
  func testARealFailureKeepsItsCount() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setRefusal("Open this folder once in Codex first.")
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .successorDidNotStart("Open this folder once in Codex first."))
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 1)
    XCTAssertEqual(guards.automaticStarts.count, 1)
  }

  /// ⟲ The toggle coming back: the first observation, which comes only with it on, ends the stop, and the policy decides. A rotation still due goes by its own rules.
  func testTheToggleComingBackLetsThePolicyDecide() async throws {
    let fixture = try await fixtureWhoseToggleGoesOffAtTheRequest()
    await fixture.rotateFully()
    await fixture.control.setOnWrite(nil)
    await fixture.control.setTypingOff(false)
    let status = await fixture.rotateFully()
    XCTAssertNil(status.lastRollback)
    XCTAssertEqual(status.phase, .rotated)
  }

  /// ⟲ With nothing due, the stop's words go with the toggle: a pane must not say the rotation stopped once the toggle is back.
  func testTheStopsWordsGoWithTheToggle() async throws {
    let fixture = try await fixtureWhoseToggleGoesOffAtTheRequest()
    await fixture.rotateFully()
    await fixture.control.setTypingOff(false)
    let status = await fixture.coordinator.observe(fixture.observation(fraction: 0.2))
    XCTAssertNil(status.lastRollback)
  }

  // MARK: Nothing of a stopped run stays (review-cx8d)

  /// A fixture whose owner's Rotate Now the toggle stopped at the request, the toggle still off.
  private func stoppedOwnersRequest() async throws -> RotationFixture {
    let fixture = try await fixtureWhoseToggleGoesOffAtTheRequest()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.2, owner: .rotateNow))
    let stopped = await fixture.coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .typingTurnedOff)
    await fixture.control.setOnWrite(nil)
    return fixture
  }

  /// ⟲ Mutant: the request kept. An owner's request doesn't survive the stop, and he can click again. (This was `testAnOwnersRequestIsKept`.)
  func testAnOwnersRequestIsDropped() async throws {
    let fixture = try await stoppedOwnersRequest()
    await fixture.control.setTypingOff(false)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.2))
    let dropped = await fixture.coordinator.waitForRun()
    XCTAssertNotEqual(dropped.phase, .rotated)
    XCTAssertNil(dropped.lastRollback, "the stop's words went with the toggle")
    let launched = await fixture.launcher.requests.count
    XCTAssertEqual(launched, 0)
    // His next click goes.
    await fixture.coordinator.observe(fixture.observation(fraction: 0.2, owner: .rotateNow))
    let clicked = await fixture.coordinator.waitForRun()
    XCTAssertEqual(clicked.phase, .rotated)
  }

  /// ⟲ Mutant, the reviewer's survivor: `request = nil` gone from the stop. Rotate Now clicked during a run the toggle then stops: dropped too. The run's own automatic plan never put it there, so only this click shows it.
  func testARequestClickedDuringTheRunIsDropped() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let control = fixture.control
    let coordinator = fixture.coordinator
    await control.setOnWrite {
      await coordinator.command(.rotateNow)
      await control.setTypingOff(true)
    }
    await coordinator.observe(fixture.observation(fraction: 0.95))
    let stopped = await coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .typingTurnedOff)
    await control.setOnWrite(nil)
    await control.setTypingOff(false)
    await coordinator.observe(fixture.observation(fraction: 0.02))
    let status = await coordinator.waitForRun()
    XCTAssertNotEqual(status.phase, .rotated)
  }

  /// ⟲ Rotation Off, set while the toggle was off, stands when the toggle comes back.
  func testRotationOffStandsWhenTheToggleComesBack() async throws {
    let fixture = try await stoppedOwnersRequest()
    await fixture.control.setTypingOff(false)
    fixture.clock.advance(by: 3 * 3600)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.2, settings: RotationTrigger(minimumNotice: 0, mode: .off)))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertNotEqual(status.phase, .rotated)
  }

  /// ⟲ Hours of the owner's own typing since the stop, at a low count: the old click doesn't fire.
  func testTheOldClickDoesNotFireAfterHoursOfTheOwnersWork() async throws {
    let fixture = try await stoppedOwnersRequest()
    await fixture.coordinator.activity(.userInput, of: fixture.first)
    fixture.clock.advance(by: 3 * 3600)
    await fixture.control.setTypingOff(false)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertNotEqual(status.phase, .rotated)
  }

  /// ⟲ Mutant: `stoppedPlan` kept. A later Try Again doesn't bring the stopped click back.
  func testALaterTryAgainDoesNotBringTheClickBack() async throws {
    let fixture = try await stoppedOwnersRequest()
    await fixture.control.setTypingOff(false)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.2, owner: .tryAgain))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertNotEqual(status.phase, .rotated)
  }

  /// ⟲ Mutant: the episode kept. An automatic run the toggle stopped starts over: with the toggle back, its full notice, then its rotation.
  func testAnAutomaticRunStartsOverWithItsFullNotice() async throws {
    let notice = RotationTrigger(minimumNotice: 120)
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let control = fixture.control
    await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    fixture.clock.advance(by: 121)
    await control.setOnWrite { await control.setTypingOff(true) }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    let stopped = await fixture.coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .typingTurnedOff)
    await control.setOnWrite(nil)
    fixture.clock.advance(by: 3 * 3600)
    await control.setTypingOff(false)
    let back = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    XCTAssertEqual(back.phase, .pending)
    fixture.clock.advance(by: 119)
    let early = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    XCTAssertEqual(early.phase, .pending, "the full notice")
    fixture.clock.advance(by: 2)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
  }

  /// ⟲ A Cancel that lands during the toggle's rollback is the owner's last word (F8): nothing comes back.
  func testACancelDuringTheRollbackStands() async throws {
    let fixture = try await fixtureWhoseToggleGoesOffAtTheRequest()
    let control = fixture.control
    let coordinator = fixture.coordinator
    let gate = Beacon()
    await control.setReleaseGate(gate)
    await coordinator.observe(fixture.observation(fraction: 0.2, owner: .rotateNow))
    let reached = await control.releasing.wait()
    XCTAssertTrue(reached)
    await coordinator.command(.cancel)
    gate.signal()
    _ = await fixture.runEnd()
    await control.setOnWrite(nil)
    await control.setTypingOff(false)
    await coordinator.observe(fixture.observation(fraction: 0.2))
    let status = await coordinator.waitForRun()
    XCTAssertNotEqual(status.phase, .rotated)
  }

  // MARK: The toggle going off before a run began (round 2, N1)

  /// ⟲ Mutant: `typingWentOff` keeping the request. Rotate Now waiting for its safe point when the toggle went off. Hours of the owner's own typing, a low count, Rotation Off too: nothing fires.
  func testARequestWaitingWhenTheToggleWentOffDoesNotFireLater() async throws {
    for settings in [RotationFixture.immediate, RotationTrigger(minimumNotice: 0, mode: .off)] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      let waiting = await fixture.coordinator.observe(fixture.observation(fraction: 0.2, input: .busy("Working."), owner: .rotateNow))
      XCTAssertEqual(waiting.phase, .awaitingSafePoint)
      await fixture.coordinator.typingWentOff()
      await fixture.coordinator.activity(.userInput, of: fixture.first)
      fixture.clock.advance(by: 3 * 3600)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.02, settings: settings))
      let status = await fixture.coordinator.waitForRun()
      XCTAssertNotEqual(status.phase, .rotated, "mode \(settings.mode)")
      let launched = await fixture.launcher.requests.count
      XCTAssertEqual(launched, 0, "mode \(settings.mode)")
    }
  }

  /// ⟲ Mutant: `typingWentOff` keeping the episode. An automatic rotation in its notice when the toggle went off comes back with its full notice, then goes.
  func testANoticeCutByTheToggleStartsOver() async throws {
    let notice = RotationTrigger(minimumNotice: 120)
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let pending = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    XCTAssertEqual(pending.phase, .pending)
    await fixture.coordinator.typingWentOff()
    let off = await fixture.coordinator.status
    XCTAssertEqual(off.phase, .nominal, "nothing waits while it's off")
    fixture.clock.advance(by: 3 * 3600)
    let back = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    XCTAssertEqual(back.phase, .pending)
    fixture.clock.advance(by: 119)
    let early = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    XCTAssertEqual(early.phase, .pending, "the full notice")
    fixture.clock.advance(by: 2)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.75, settings: notice))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
  }

  /// ⟲ A run under way goes on to its own toggle check, with its plan and episode: only a request clicked during it goes now.
  func testTheToggleGoingOffLeavesARunToItsOwnCheck() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let control = fixture.control
    let coordinator = fixture.coordinator
    await control.setOnWrite {
      await control.setOnWrite(nil)
      await coordinator.command(.rotateNow)
      await coordinator.typingWentOff()
      let request = await coordinator.request
      XCTAssertNil(request)
      let phase = await coordinator.status.phase
      XCTAssertEqual(phase, .requestingHandoff)
    }
    await coordinator.observe(fixture.observation(fraction: 0.95))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
  }

  // MARK: The toggle at the request's own write (round 2, N2)

  /// ⟲ Mutant: no toggle check at a held write. The verdict held the request with the toggle off: the toggle's stop, and the owner's request goes with it. Before, `.heldAtWrite` kept it, and it fired 3 h later at 2 %.
  func testTheToggleAtTheWriteDropsTheRequest() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let control = fixture.control
    await control.setWriteOutcome(.held("Type into Codex sessions is off."))
    await control.setOnWrite { await control.setTypingOff(true) }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.2, owner: .rotateNow))
    let stopped = await fixture.coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .typingTurnedOff)
    await control.setOnWrite(nil)
    await control.setWriteOutcome(.recorded)
    await control.setTypingOff(false)
    fixture.clock.advance(by: 3 * 3600)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.02))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertNotEqual(status.phase, .rotated)
  }

  /// ⟲ Mutant: no toggle check after the paste. The toggle between the paste and the Enter, about 1 s on Codex: the toggle's stop, with the sentence for what's left in the box, and it counts for nothing.
  func testTheToggleBetweenPasteAndEnterSaysWhatIsLeft() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let control = fixture.control
    await control.setWriteOutcome(.leftInTheBox)
    await control.setOnWrite { await control.setTypingOff(true) }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let stopped = await fixture.coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .typingTurnedOffRequestInBox)
    XCTAssertEqual(
      stopped.lastRollback?.description,
      "Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped. The handoff request is still in the box: erase it if you don't want it.")
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0)
    XCTAssertTrue(guards.automaticStarts.isEmpty, "\(guards.automaticStarts)")
    let launched = await fixture.launcher.requests.count
    XCTAssertEqual(launched, 0)
    // The stop's words go with the toggle, as the plain stop's do, and nothing comes back at a low count.
    await control.setOnWrite(nil)
    await control.setTypingOff(false)
    let back = await fixture.coordinator.observe(fixture.observation(fraction: 0.2))
    XCTAssertNil(back.lastRollback)
  }

  /// ⟲ Mutant: no toggle check after an Enter that went unrecorded. No sentence: no text is left in the box. Not a failure.
  func testTheToggleAfterAnUnrecordedEnterIsThePlainStop() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let control = fixture.control
    await control.setWriteOutcome(.uncertain)
    await control.setOnWrite { await control.setTypingOff(true) }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let stopped = await fixture.coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .typingTurnedOff)
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0)
  }

  /// ⟲ With the toggle on, each stays what it was: a held write, and a write not confirmed, which counts.
  func testWithTheToggleOnTheWritesStopAsTheyDid() async throws {
    let held = try await RotationFixture.make(account: .codexPersonal)
    await held.control.setWriteOutcome(.held("A dialog shows."))
    await held.coordinator.observe(held.observation(fraction: 0.95))
    let keptGoing = await held.coordinator.waitForRun()
    XCTAssertEqual(keptGoing.wait, .notAtPrompt("A dialog shows."), "back to the safe point, with the reason")
    let left = try await RotationFixture.make(account: .codexPersonal)
    await left.control.setWriteOutcome(.leftInTheBox)
    await left.coordinator.observe(left.observation(fraction: 0.95))
    let failed = await left.coordinator.waitForRun()
    XCTAssertEqual(failed.lastRollback, .inputNotConfirmed)
    let guards = await left.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 1)
  }

  // MARK: The last look before the switch (F3)

  /// ⟲ Mutant: no toggle check at the switch. The toggle goes off after the launch, in `paused`: no cutover, the fresh session ends, the old one keeps the pane, and the stop is the toggle's.
  func testTheToggleAfterTheLaunchStopsTheCutover() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let control = fixture.control
    // The first process scan is in `paused`, after the fresh session confirmed.
    await control.setOnScan(1) { await control.setTypingOff(true) }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.80))
    let ended = await fixture.runEnd()
    let launched = await fixture.launcher.requests.count
    XCTAssertEqual(launched, 1, "the launch came first")
    XCTAssertEqual(ended?.lastRollback, .typingTurnedOff)
    XCTAssertNotEqual(ended?.phase, .rotated)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the old session stays: \(log)")
    XCTAssertTrue(log.contains("end#2") || log.contains("discard"), "the fresh session ends: \(log)")
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, fixture.first.generation)
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0)
    XCTAssertTrue(guards.automaticStarts.isEmpty, "\(guards.automaticStarts)")
    XCTAssertFalse(guards.isStoppedByUser, "no Try Again is owed")
  }
}
