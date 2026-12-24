import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// CX8d, added to round 2 (live 20:46:51, 20:51:05): Try Again took the banner away and started nothing, with no word. It should start, or say what it waits for.
final class TryAgainStartsTests: XCTestCase {
  /// ⟲ An automatic run stopped, and an Enter since the last count leaves no reading. The click starts it, past the pause, as the owner's own. No plan of its own would ever come back on a paused reading.
  func testTryAgainOnAPausedReadingStarts() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.setUnsentInput(.unseenEnter)
    let stopped = await fixture.rotateFully()
    XCTAssertEqual(stopped.lastRollback, .unseenEnter)
    await fixture.control.setUnsentInput(nil)
    await fixture.coordinator.observe(fixture.observation(owner: .tryAgain, readingPause: .enterSinceLastCount))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, fixture.second.generation)
  }

  /// ⟲ The banner's button comes as a command, between observations: the next observation starts it.
  func testTryAgainByCommandStartsAtTheNextObservation() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.setUnsentInput(.unseenEnter)
    await fixture.rotateFully()
    await fixture.control.setUnsentInput(nil)
    await fixture.coordinator.observe(fixture.observation(readingPause: .enterSinceLastCount))
    await fixture.coordinator.command(.tryAgain)
    await fixture.coordinator.observe(fixture.observation(readingPause: .enterSinceLastCount))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
  }

  /// ⟲ Where it can't start, it says what it waits for: the safe point's banner. The pane is never calm with no word.
  func testTryAgainThatCantStartSaysWhatItWaitsFor() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.setUnsentInput(.unseenEnter)
    await fixture.rotateFully()
    let status = await fixture.coordinator.observe(fixture.observation(input: .busy("Waiting for this turn."), owner: .tryAgain, readingPause: .enterSinceLastCount))
    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .notAtPrompt("Waiting for this turn."))
  }

  /// ⟲ The owner's own Rotate Now, stopped, at a low count: its plan never needed a mark. The click starts it again, on any provider.
  func testTryAgainStartsTheOwnersOwnPlan() async throws {
    for account in [Subscription.claudePersonal, .codexPersonal] {
      let fixture = try await RotationFixture.make(account: account)
      await fixture.control.setUnsentInput(.draft)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.05, owner: .rotateNow))
      let stopped = await fixture.runEnd()
      XCTAssertEqual(stopped?.lastRollback, .unsentDraft, "\(account)")
      await fixture.control.setUnsentInput(nil)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.05, owner: .tryAgain))
      let status = await fixture.runEnd()
      XCTAssertEqual(status?.phase, .rotated, "\(account)")
    }
  }

  /// ⟲ A real count below the marks, or a /compact already read as one (Q117), says an automatic rotation is no longer due. Try Again starts nothing there, as before: the words have gone with the stop.
  func testNothingDueStaysNothingDue() async throws {
    for (fraction, pause) in [(0.05 as Double?, nil as ReadingPause?), (nil, .compactedNoNumberYet)] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      await fixture.control.setUnsentInput(.unseenEnter)
      await fixture.rotateFully()
      await fixture.control.setUnsentInput(nil)
      await fixture.coordinator.observe(fixture.observation(fraction: fraction, owner: .tryAgain, readingPause: pause))
      // A run a mutant started has to end before the lineage can say so.
      let status = await fixture.runEnd()
      XCTAssertNotEqual(status?.phase, .rotated, "\(String(describing: fraction)) \(String(describing: pause))")
      let lineage = try await fixture.lineage()
      XCTAssertEqual(lineage.activeGeneration, fixture.first.generation)
    }
  }

  /// ⟲ F7, what really happens: an owner's /compact reads as an Enter since the last count until a count lands, so the click starts an automatic plan there, though the session is no longer full. His own click, at the
  /// cost of one fresh session.
  func testAnUncountedCompactDoesNotStopTheClick() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.setUnsentInput(.unseenEnter)
    await fixture.rotateFully()
    await fixture.control.setUnsentInput(nil)
    await fixture.coordinator.activity(.userInput, of: fixture.first)
    await fixture.coordinator.observe(fixture.observation(fraction: nil, owner: .tryAgain, readingPause: .enterSinceLastCount))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
  }

  /// ⟲ F7, what really happens: the owner's own Start Fresh Session, stopped on a draft at a full context. He sent the draft and compacted, and the count is low. Try Again runs his plan as it stood, on a built handoff.
  func testTryAgainRunsTheOwnersStartFreshAtALowCount() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.setUnsentInput(.draft)
    await fixture.coordinator.observe(fixture.observation(fraction: 1, input: .contextExhausted, owner: .startFreshSession))
    let stopped = await fixture.runEnd()
    XCTAssertEqual(stopped?.lastRollback, .unsentDraft)
    await fixture.control.setUnsentInput(nil)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .tryAgain))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let kickoff = await fixture.launcher.requests.last?.kickoff
    XCTAssertEqual(kickoff?.contains(CommandOSHandoffBuilder.label), true)
  }
}
