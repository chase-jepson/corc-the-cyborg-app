import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark15 item 3 (review-mark5 R8 F3): the done note names only what retire ended, and says when the old session waits for git (item 1).
final class RetireNoteTests: XCTestCase {
  private let root: Int32 = 92_000
  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
  private var helperWaits: Int { Int(RotationCoordinator.helperWaitLimit / RotationCoordinator.helperLookPoll) }

  /// Rotate Now below the mark holds on the owner's hook; Rotate Anyway passes it; the next run rotates, and retire says what it did (`outcome`).
  private func rotateAfterPassing(_ hook: ProtectedOperation, outcome: RetireOutcome) async throws -> RotationStatus? {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: helperWaits + 2))
    let (clock, waits) = (fixture.clock, helperWaits)
    async let made: Int = clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: waits)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, owner: .rotateNow))
    let held = await fixture.runEnd()
    _ = await made
    XCTAssertEqual(held?.wait, .cliHelpersRunning([hook]), "\(String(describing: held?.lastRollback))")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, cliHelpers: [hook]))
    await fixture.coordinator.rotateAnyway(RotateAnywayClick(wait: .cliHelpersRunning([hook])))
    await fixture.control.setRetireOutcome(outcome)
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: 10))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, cliHelpers: [hook]))
    return await fixture.runEnd()
  }

  /// ⟲ review-mark5 R8 F3, mutant "the note names what the last look found": the passed hook ended by itself during the launch, so retire never signalled it. The note no
  /// longer says "Corc stopped Python."; with retire's SIGTERM on record, it does.
  func testAPassedHookIsNamedOnlyWhenRetireSignalledIt() async throws {
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 93_731, parent: root, cliOwn: .hook, startMicroseconds: 76)

    let gone = try await rotateAfterPassing(hook, outcome: RetireOutcome(isEnded: true, signalled: []))
    let ended = try await rotateAfterPassing(hook, outcome: RetireOutcome(isEnded: true, signalled: [93_731]))

    XCTAssertEqual(gone?.phase, .rotated, "\(String(describing: gone?.lastRollback))")
    XCTAssertNil(gone?.stoppedNote, "a hook that ended by itself was named as stopped")
    XCTAssertEqual(ended?.stoppedNote, "Rotated. Corc stopped Python.")
  }

  /// ⟲ lane-mark15 item 1, mutant "the note drops the held CLI": retire held the old CLI for a `git`. The note says, in one short sentence, that it ends once git finishes; at
  /// the mark, after what retire stopped.
  func testTheNoteSaysTheOldSessionEndsOnceGitFinishes() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setRetireOutcome(RetireOutcome(isEnded: false, leftForGit: [root], isEndedButForGit: true, signalled: [], isOldSessionHeld: true))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.5, owner: .rotateNow))
    let plain = await fixture.runEnd()
    XCTAssertEqual(plain?.phase, .rotated, "\(String(describing: plain?.lastRollback))")
    XCTAssertEqual(plain?.stoppedNote, "Rotated. The old session ends once git finishes.")

    let mark = try await RotationFixture.make()
    await mark.control.setRetireOutcome(RetireOutcome(isEnded: false, leftForGit: [root], isEndedButForGit: true, signalled: [4242], isOldSessionHeld: true))
    await mark.control.queueBackgroundScans([[build], [build], [build], [build]])
    await mark.coordinator.observe(mark.observation(fraction: 0.95, protected: [build]))
    let atTheMark = await mark.runEnd()
    XCTAssertEqual(atTheMark?.phase, .rotated, "\(String(describing: atTheMark?.lastRollback))")
    XCTAssertEqual(atTheMark?.stoppedNote, "Rotated at 95%. Corc stopped npm. The old session ends once git finishes.")
  }
}
