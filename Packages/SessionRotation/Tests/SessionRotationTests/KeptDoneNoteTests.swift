import enum AgentSignalsCore.CodexSubAgentDoubt
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// The morning note must last until morning (Chase, 2026-11-05). What the 90 % mark stopped, and that Corc went on after 30 quiet minutes, stay on the Done status until the owner dismisses it or the
/// next rotation of that pane starts. The banner's side is `RotationBannersTests`.
final class KeptDoneNoteTests: XCTestCase {
  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)

  /// One rotation at the mark that stopped npm: the kickoff's look, the two at the cutover and the look for git all see it.
  private func rotatedAtTheMark(_ fixture: RotationFixture) async -> RotationStatus? {
    await fixture.control.queueBackgroundScans([[build], [build], [build], [build]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    return await fixture.runEnd()
  }

  /// One rotation that went on past a doubt Corc let go of.
  private func rotatedAfterQuiet(_ fixture: RotationFixture) async -> RotationStatus? {
    await fixture.coordinator.observe(fixture.observation(fraction: 0.80, input: .atPrompt, subAgentDoubtsLetGo: 1))
    return await fixture.runEnd()
  }

  func testEitherNoteIsKeptAndAPlainDoneIsNot() async throws {
    let stopped = try await RotationFixture.make()
    let atTheMark = await rotatedAtTheMark(stopped)
    XCTAssertEqual(atTheMark?.isNoteKept, true)
    let quiet = try await RotationFixture.make(account: .codexPersonal)
    let afterQuiet = await rotatedAfterQuiet(quiet)
    XCTAssertEqual(afterQuiet?.isNoteKept, true)
    let plain = try await RotationFixture.make()
    let done = await plain.rotateFully()
    XCTAssertEqual(done.phase, .rotated)
    XCTAssertFalse(done.isNoteKept)
    XCTAssertFalse(RotationStatus(phase: .rotated, launchNote: "Bypass permissions stayed off.").isNoteKept, "a note the fresh session didn't keep goes at 10 s, as before")
  }

  /// ⟲ Mutant "Dismiss does nothing": the Done and its note go, and the next observation doesn't bring them back.
  func testDismissEndsTheDoneAndItsNote() async throws {
    let fixture = try await RotationFixture.make()
    _ = await rotatedAtTheMark(fixture)
    let dismissed = await fixture.coordinator.dismissDone()
    XCTAssertEqual(dismissed.phase, .nominal)
    XCTAssertNil(dismissed.stoppedNote)
    XCTAssertFalse(dismissed.isNoteKept)
    let later = await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    XCTAssertEqual(later.phase, .nominal)
    XCTAssertNil(later.stoppedNote)
  }

  /// ⟲ Mutant "the quiet note stays": Dismiss takes "Corc went on…" away too.
  func testDismissTakesTheQuietNoteAway() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    _ = await rotatedAfterQuiet(fixture)
    let dismissed = await fixture.coordinator.dismissDone()
    XCTAssertEqual(dismissed.phase, .nominal)
    XCTAssertNil(dismissed.launchNote)
    XCTAssertFalse(dismissed.isNoteKept)
  }

  /// ⟲ Mutant "Dismiss ends the wait": a session that waits for its owner keeps that wait and its own words. Only the note goes.
  func testDismissLeavesAWaitForTheOwnerStanding() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    fixture.turnEnds.setHandoff(.handoff(status: "waiting"))
    let ended = await rotatedAfterQuiet(fixture)
    XCTAssertEqual(ended?.isWaitingForOwner, true)
    let dismissed = await fixture.coordinator.dismissDone()
    XCTAssertEqual(dismissed.isWaitingForOwner, true)
    XCTAssertEqual(dismissed.launchNote, RotationCoordinator.waitingForOwner)
    XCTAssertFalse(dismissed.isNoteKept)
  }

  /// A rotation due again has its own banner, and the Done already went with it (K3). Dismiss changes nothing there.
  func testDismissTouchesOnlyTheLastDone() async throws {
    let fixture = try await RotationFixture.make()
    _ = await rotatedAtTheMark(fixture)
    let due = await fixture.coordinator.observe(
      fixture.observation(fixture.second.generation, fraction: 0.95, input: .busy("agent is working")))
    XCTAssertNotEqual(due.phase, .rotated)
    let after = await fixture.coordinator.dismissDone()
    XCTAssertEqual(after.phase, due.phase)
    XCTAssertEqual(after.wait, due.wait)
  }

  /// A Done stays a Done until the next rotation starts, however long it shows: it has no clock of its own.
  func testTheNoteStandsUntilTheNextRotationStarts() async throws {
    let fixture = try await RotationFixture.make()
    _ = await rotatedAtTheMark(fixture)
    fixture.clock.advance(by: 10 * 3600)
    let morning = await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    XCTAssertEqual(morning.phase, .rotated)
    XCTAssertEqual(morning.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.10, owner: .rotateNow))
    let next = await fixture.runEnd()
    XCTAssertEqual(next?.phase, .rotated)
    XCTAssertNil(next?.stoppedNote)
    XCTAssertEqual(next?.isNoteKept, false)
  }

  func testTheQuietNoteComesOutWhole() {
    let wentOn = CodexSubAgentDoubt.wentOn
    XCTAssertNil(RotationCoordinator.withoutQuietNote(wentOn))
    XCTAssertEqual(RotationCoordinator.withoutQuietNote("Kept nothing. \(wentOn)"), "Kept nothing.")
    XCTAssertEqual(RotationCoordinator.withoutQuietNote("Kept nothing."), "Kept nothing.")
    XCTAssertNil(RotationCoordinator.withoutQuietNote(nil))
  }
}
