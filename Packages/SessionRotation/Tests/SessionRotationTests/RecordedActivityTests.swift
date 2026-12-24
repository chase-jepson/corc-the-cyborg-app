import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// review-cl1b final LOW-2: activity read from a CLI's own file comes stamped with its record's time
/// (`AgentActivity.recorded`). A transcript tail can lag past a turn's end and the quiet window, so a
/// record of a prompt folded into an earlier turn can arrive after a new run began. The coordinator
/// ignores one from before the run started: it never stops that run as "You typed" (sticky), or rolls it
/// back for a background task that counts toward the hold. One from the run's own time still does (A9).
final class RecordedActivityTests: XCTestCase {
  /// ⟲ A record from before the run started, arriving during its handoff request, changes nothing: the
  /// rotation finishes, and no hold or stop is left behind.
  func testARecordFromBeforeTheRunNeverStopsIt() async throws {
    for found in [AgentActivity.userInput, .backgroundTaskTurnStarted] {
      let fixture = try await RotationFixture.make()
      let coordinator = fixture.coordinator
      let predecessor = fixture.first
      let earlier = fixture.clock.now().addingTimeInterval(-30)
      await fixture.control.setOnWrite { await coordinator.activity(.recorded(found, at: earlier), of: predecessor) }

      let ended = await fixture.rotateFullyWithin()

      XCTAssertEqual(ended?.phase, .rotated, "\(found)")
      let guards = await coordinator.guards
      XCTAssertFalse(guards.isStoppedByUser, "\(found)")
      XCTAssertEqual(guards.goalRollbacks, 0, "\(found)")
    }
  }

  /// ⟲ The same record from the run's own time — the request's own turn took a prompt in (LOW-iii) — still
  /// stops it, for what it is.
  func testARecordFromTheRunStillStopsIt() async throws {
    for offset in [0.0, 1] {
      let typed = try await RotationFixture.make()
      let typedCoordinator = typed.coordinator
      let typedAt = typed.clock.now().addingTimeInterval(offset)
      let typedPredecessor = typed.first
      await typed.control.setOnWrite { await typedCoordinator.activity(.recorded(.userInput, at: typedAt), of: typedPredecessor) }
      let stopped = await typed.rotateFullyWithin()
      XCTAssertEqual(stopped?.lastRollback, .youTyped, "+\(offset) s")
      await expectEqual(await typedCoordinator.guards.isStoppedByUser, true)

      let task = try await RotationFixture.make()
      let taskCoordinator = task.coordinator
      let taskAt = task.clock.now().addingTimeInterval(offset)
      let taskPredecessor = task.first
      await task.control.setOnWrite {
        await taskCoordinator.activity(.recorded(.backgroundTaskTurnStarted, at: taskAt), of: taskPredecessor)
      }
      let back = await task.rotateFullyWithin()
      XCTAssertEqual(back?.wait, .notAtPrompt(RotationRollback.backgroundTaskTurn.description), "+\(offset) s")
      await expectEqual(await taskCoordinator.guards.goalRollbacks, 1)
    }
  }
}
