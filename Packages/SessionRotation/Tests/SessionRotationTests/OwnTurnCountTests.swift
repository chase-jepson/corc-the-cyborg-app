import enum AgentSignalsCore.TurnSettle
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// The hold for turns the agent starts on its own — a Codex goal's (C0b2 R5) or a Claude background task's
/// (V1h V2) — counts rollbacks within one rotation episode only (review-cl1b final LOW-1). Cancel, a won
/// rotation, Try Again and an episode that closed (no rotation due, on a live reading) each start the count over:
/// two unrelated single background tasks hours apart never hold every agent-written rotation. Two in one
/// episode still hold.
final class OwnTurnCountTests: XCTestCase {
  /// The rollback each look causes, and what the hold says after two.
  private static let kinds: [(look: TurnSettle, reason: RotationRollback, hold: RotationWait)] = [
    (.turnRunning, .turnStartedOnItsOwn, .goalKeepsWorking),
    (.backgroundTaskTurnRunning, .backgroundTaskTurn, .backgroundTasksKeepWorking),
  ]

  /// A goal's turn is a Codex session's: a turn running in a Claude one at a look is the session's own
  /// (`turnStillRunning`, `OpenClaudeTurnLookTests`), and counts toward no own-turn hold.
  private static func fixture(for look: TurnSettle) async throws -> RotationFixture {
    try await RotationFixture.make(account: look == .turnRunning ? .codexPersonal : RotationFixture.account)
  }

  // MARK: Cancel

  /// ⟲ A rollback, then Cancel: the count starts over. A forced rotation Cancel can't hold goes on in the
  /// same stretch, and its first rollback goes back to the safe point — no hold.
  func testCancelStartsTheCountOver() async throws {
    for kind in Self.kinds {
      let fixture = try await Self.fixture(for: kind.look)
      await fixture.control.queueTurnLooks([kind.look, kind.look])
      let first = await fixture.rotateFullyWithin()
      XCTAssertEqual(first?.wait, .notAtPrompt(kind.reason.description), "\(kind.reason)")
      await expectEqual(await fixture.coordinator.guards.goalRollbacks, 1)

      await fixture.coordinator.command(.cancel)
      await expectEqual(await fixture.coordinator.guards.goalRollbacks, 0, "\(kind.reason)")
      let again = await fixture.rotateFullyWithin()

      XCTAssertEqual(again?.phase, .awaitingSafePoint, "\(kind.reason)")
      XCTAssertEqual(again?.wait, .notAtPrompt(kind.reason.description), "one rollback since Cancel is no hold")
      await expectEqual(await fixture.control.writes.count, 2, "each try typed its handoff request")
    }
  }

  // MARK: The episode closes

  /// ⟲ A rollback, then no rotation is due any more (the reading dropped): the episode closed, and the
  /// next one counts from zero. Its first rollback is no hold.
  func testANewEpisodeStartsTheCountOver() async throws {
    for kind in Self.kinds {
      let fixture = try await Self.fixture(for: kind.look)
      await fixture.control.queueTurnLooks([kind.look, kind.look])
      _ = await fixture.rotateFullyWithin()
      await expectEqual(await fixture.coordinator.guards.goalRollbacks, 1)

      let closed = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
      XCTAssertNil(closed.wait, "no rotation is due: \(kind.reason)")
      let next = await fixture.rotateFullyWithin()

      XCTAssertEqual(next?.phase, .awaitingSafePoint, "\(kind.reason)")
      XCTAssertEqual(next?.wait, .notAtPrompt(kind.reason.description), "the first rollback of a new episode is no hold")
      await expectEqual(await fixture.coordinator.guards.goalRollbacks, 1)
    }
  }

  /// ⟲ review-cl1b on rot1 (a): an observation with no live reading between two tries — none yet, or one
  /// gone stale in a long tool call (5 min with no sample) — is no closed episode: the count stays, and the
  /// second rollback holds. Only a live reading below the pending mark starts it over
  /// (`testANewEpisodeStartsTheCountOver`).
  func testAMissingReadingBetweenTriesKeepsTheCount() async throws {
    for kind in Self.kinds {
      for gap in [fixtureObservation(fraction: nil), fixtureObservation(fraction: 0.95, confidence: .stale)] {
        let fixture = try await Self.fixture(for: kind.look)
        await fixture.control.queueTurnLooks([kind.look, kind.look])
        _ = await fixture.rotateFullyWithin()

        let quiet = await fixture.coordinator.observe(gap(fixture))
        XCTAssertNil(quiet.wait, "nothing is due without a live reading: \(kind.reason)")
        await expectEqual(await fixture.coordinator.guards.goalRollbacks, 1)
        let held = await fixture.rotateFullyWithin()

        XCTAssertEqual(held?.phase, .pending, "\(kind.reason)")
        XCTAssertEqual(held?.wait, kind.hold, "a missing reading started the count over")
        await expectEqual(await fixture.control.writes.count, 2, "a third handoff turn")
      }
    }
  }

  /// An observation of the fixture's first generation, made once the fixture exists.
  private func fixtureObservation(
    fraction: Double?, confidence: ContextConfidence = .exact
  ) -> (RotationFixture) -> RotationObservation {
    { $0.observation(fraction: fraction, confidence: confidence) }
  }

  /// ⟲ The same for Chase's own Rotate Now: Cancel drops it, the episode closes at the next observation,
  /// and a Rotate Now hours later goes back to the safe point at its first rollback.
  func testChasesRotateNowAfterACancelledOneIsNoHold() async throws {
    for kind in Self.kinds {
      let fixture = try await Self.fixture(for: kind.look)
      await fixture.control.queueTurnLooks([kind.look, kind.look])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
      _ = await fixture.runEnd()
      await fixture.coordinator.command(.cancel)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
      fixture.clock.advance(by: 3 * 60 * 60)

      await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
      let later = await fixture.runEnd()

      XCTAssertEqual(later?.wait, .notAtPrompt(kind.reason.description), "\(kind.reason)")
    }
  }

  // MARK: Still two in one episode

  /// Two rollbacks in one episode still hold, whatever comes between them that ends nothing: a waiting
  /// observation of the same due rotation.
  func testTwoInOneEpisodeStillHold() async throws {
    for kind in Self.kinds {
      let fixture = try await Self.fixture(for: kind.look)
      await fixture.control.queueTurnLooks([kind.look, kind.look])
      _ = await fixture.rotateFullyWithin()
      let held = await fixture.rotateFullyWithin()

      XCTAssertEqual(held?.phase, .pending, "\(kind.reason)")
      XCTAssertEqual(held?.wait, kind.hold)
      await expectEqual(await fixture.coordinator.guards.goalRollbacks, 2)
    }
  }

  // MARK: The rollback's own wait (review-cx3 goal hold L1)

  /// ⟲ Ruling change, b6 10-11 (was review-cx3 L1: "the second rollback of a Rotate Now in a full session is no
  /// pause"). Chase's Rotate Now, and the session turns full: the second own-turn rollback IS the pause there
  /// too, at once. A full session's turns start and fail at once, and each further try would cost a fresh
  /// session. The next observation starts nothing; Start Fresh Session — his own try — goes through.
  func testTheSecondRollbackOfARotateNowInAFullSessionIsThePauseToo() async throws {
    for kind in Self.kinds {
      let fixture = try await Self.fixture(for: kind.look)
      await fixture.control.queueTurnLooks([kind.look, kind.look])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
      _ = await fixture.runEnd()

      await fixture.coordinator.observe(fixture.observation(input: .contextExhausted))
      let back = await fixture.runEnd()

      XCTAssertEqual(back?.phase, .pending, "\(kind.reason)")
      XCTAssertEqual(back?.wait, kind.hold, "the hold, in a full session too")
      await expectEqual(await fixture.coordinator.guards.goalRollbacks, 2)
      let still = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted))
      _ = await fixture.runEnd(within: 1)
      XCTAssertEqual(still.wait, kind.hold, "a third try by itself: \(kind.reason)")

      await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
      let fresh = await fixture.runEnd()
      XCTAssertEqual(fresh?.phase, .rotated, "\(kind.reason)")
    }
  }
}
