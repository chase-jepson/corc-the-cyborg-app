import XCTest
@testable import SessionAllocation

/// #86 I8: a wait saved before a relaunch comes back as it was (`PendingResume` is Codable; `ResumeSchedule.restoring`): the same
/// owner, due time and first busy look; the resets already resumed stay resumed; and the restore is the wait's first tick, so a
/// limit written before the Mac's last wake re-checks first, as a new wait does. Injected clocks only.
final class ResumeScheduleRestoreTests: XCTestCase {
  private typealias F = LimitFixtures
  private let reset = F.t0 + 3_600
  private let awakeBase: TimeInterval = 10_000

  private func clock(_ offset: TimeInterval, wokeAt woke: TimeInterval? = nil) -> ResumeClock {
    ResumeClock(wall: F.t0 + offset, awake: awakeBase + offset, lastWake: woke.map { F.t0 + $0 })
  }

  /// A Codex wait from `t0`, jitter 90 s, saved through JSON as the App saves it.
  private func saved(unit: Double = 0.5, policy: LimitPolicy = .waitAndResume) throws -> (pending: PendingResume, schedule: ResumeSchedule) {
    let schedule = ResumeSchedule().waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: policy, jitterUnit: unit, at: clock(0))
    let pending = try XCTUnwrap(schedule.pending)
    let decoded = try JSONDecoder().decode(PendingResume.self, from: JSONEncoder().encode(pending))
    return (decoded, schedule)
  }

  /// ⟲ The saved wait reads back whole: owner, jitter, hit, first busy look.
  func testASavedWaitReadsBackWhole() throws {
    let schedule = ResumeSchedule().waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0.5, at: clock(0))
    let busy = schedule.tick(at: clock(3_700), quota: nil, capabilities: F.codexTyping, isPaneReady: false).schedule
    let pending = try XCTUnwrap(busy.pending)
    XCTAssertEqual(pending.firstDueLook, F.t0 + 3_700)
    let decoded = try JSONDecoder().decode(PendingResume.self, from: JSONEncoder().encode(pending))
    XCTAssertEqual(decoded, pending)
    XCTAssertEqual(decoded.owner, .typedContinue)
    XCTAssertEqual(decoded.continueDue, reset + 90)
  }

  /// ⟲ Restored after a relaunch, the wait keeps its due time: nothing before it, one "continue" at it, none after.
  func testARestoredWaitTypesOnceAtItsOwnDueTime() throws {
    let restored = ResumeSchedule().restoring(try saved().pending, lastClaudeNotice: nil, at: clock(600))
    XCTAssertEqual(restored.tick(at: clock(3_689), quota: nil, capabilities: F.codexTyping).step, .waitUntil(reset + 90))
    let due = restored.tick(at: clock(3_690), quota: nil, capabilities: F.codexTyping)
    XCTAssertEqual(due.step, .typeContinue)
    XCTAssertEqual(due.schedule.tick(at: clock(3_700), quota: nil, capabilities: F.codexTyping).step, .idle)
  }

  /// ⟲ I14 across a relaunch: a reset resumed before it is never typed again after it.
  func testARestoredWaitKeepsTheResetsAlreadyResumed() throws {
    let (pending, schedule) = try saved()
    let resumed = schedule.resumeSeen().resumed
    XCTAssertEqual(resumed.count, 1)
    let restored = ResumeSchedule(resumed: resumed).restoring(pending, lastClaudeNotice: nil, at: clock(600))
    XCTAssertEqual(restored.tick(at: clock(3_690), quota: nil, capabilities: F.codexTyping).step, .resumed)
  }

  /// ⟲ The Mac woke after the hit: the restored wait re-checks first, as a new wait for a limit written before the wake does.
  func testARestoredWaitForAHitBeforeTheLastWakeRechecksFirst() throws {
    let restored = ResumeSchedule().restoring(try saved().pending, lastClaudeNotice: nil, at: clock(600, wokeAt: 300))
    XCTAssertTrue(restored.needsRecheck)
    XCTAssertEqual(restored.tick(at: clock(3_690, wokeAt: 300), quota: nil, capabilities: F.codexTyping).step, .recheckFirst)
  }

  /// ⟲ No wake since the hit (a Mac restart reads none until its first sleep): no re-check owed, and no drift from the old process.
  func testARestoredWaitWithNoWakeSinceItsHitOwesNoRecheck() throws {
    let restored = ResumeSchedule().restoring(try saved().pending, lastClaudeNotice: nil, at: ResumeClock(wall: F.t0 + 600, awake: 5))
    XCTAssertFalse(restored.needsRecheck)
    XCTAssertEqual(restored.tick(at: ResumeClock(wall: F.t0 + 3_690, awake: 5 + 3_090), quota: nil, capabilities: F.codexTyping).step, .typeContinue)
  }

  /// ⟲ Claude's newest notice comes back with the wait: a disabled one keeps it at the limit screen.
  func testARestoredWaitKeepsClaudesNotice() throws {
    let waiting = ResumeSchedule().waiting(
      for: F.hit(.claudePersonal), capabilities: ResumeCapabilities(), policy: .waitAndResume, jitterUnit: 0, at: clock(0))
    let disabled = waiting.claudeNoticed(.disabled)
    let pending = try XCTUnwrap(disabled.pending)
    let restored = ResumeSchedule().restoring(pending, lastClaudeNotice: disabled.lastClaudeNotice, at: clock(600))
    XCTAssertEqual(restored.lastClaudeNotice, .disabled)
    XCTAssertEqual(restored.tick(at: clock(3_700), quota: nil, capabilities: ResumeCapabilities()).step, .limitScreen)
  }
}
