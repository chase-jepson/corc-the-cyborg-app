import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Core-three F4, review-f4's probes: a retry that fails again on the same window (MF1), whose
/// resume is the owner's (MF2), and a wake or a clock jump before a typed "continue" (MF3, I14).
final class LimitWatchRetryAndWakeTests: XCTestCase {
  private typealias Harness = LimitWatchHarness
  private static let should = "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM."
  private static let stale = "Claude didn't continue on its own — check the pane and choose there."

  private func claudeLimited() -> Harness {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit()
    return pane
  }

  private func codexLimited(window: UsageLimitWindow = .weekly, resetsAt: Date = Harness.weeklyResetAt, _ configure: (Harness) -> Void = { _ in }) -> Harness {
    let pane = Harness(.codexPersonal)
    configure(pane)
    pane.ranOneTurn()
    pane.hitsTheLimit(window: window, resetsAt: resetsAt)
    return pane
  }

  private func notices(_ pane: Harness, _ kind: LimitNotice.Kind) -> [LimitNotice] {
    pane.notices.filter { $0.kind == kind }
  }

  // MARK: MF1 — a retry that fails again keeps the stale path

  /// ⟲ P1: the owner retries at 3:06 and the turn fails again on the same window and reset. The retry
  /// has a wait of its own: "should continue on its own at 3:10 PM" until 3:15, then the stale path.
  /// One limit-hit notification; no "continued" (the owner did it).
  func testAnEarlyOwnerRetryThatFailsAgainKeepsTheStalePath() {
    let pane = claudeLimited()
    pane.advance(to: Harness.hitAt.addingTimeInterval(60))
    pane.send(.promptSubmitted(promptID: "p3", markers: []), ownerProven: true)
    XCTAssertNil(pane.banner)
    pane.advance(by: 5)
    pane.failsOnTheLimit()
    XCTAssertEqual(pane.banner?.text, Self.should)
    pane.tick(at: Harness.resetAt.addingTimeInterval(299))
    XCTAssertEqual(pane.banner?.text, Self.should)
    pane.tick(at: Harness.resetAt.addingTimeInterval(300))
    XCTAssertEqual(pane.banner?.text, Self.stale)
    pane.ticks(for: 10 * 60)
    XCTAssertEqual(pane.banner?.text, Self.stale)
    XCTAssertEqual(notices(pane, .limitHit).count, 1)
    XCTAssertEqual(notices(pane, .continued), [])
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ P1: Claude continues on its own after the reset and that turn fails again on the window that just
  /// reset, still naming 3:10. No banner says it should continue at a time already past, and 5 minutes
  /// after that reset the stale path comes. One limit-hit notification for the one limit.
  func testClaudesOwnResumeThatFailsAgainTakesTheStalePath() {
    let pane = claudeLimited()
    pane.tick(at: Harness.resetAt.addingTimeInterval(30))
    pane.notice(.fired)
    XCTAssertEqual(pane.banner?.text, "Claude continued on its own at 3:10 PM.")
    pane.advance(by: 20)
    pane.failsOnTheLimit()
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Resets: unknown.")
    pane.tick(at: Harness.resetAt.addingTimeInterval(299))
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Resets: unknown.")
    pane.tick(at: Harness.resetAt.addingTimeInterval(300))
    XCTAssertEqual(pane.banner?.text, Self.stale)
    XCTAssertEqual(notices(pane, .limitHit).count, 1)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// A new limit after a clean turn end is a new limit: it is notified again.
  func testALimitAfterACleanTurnEndIsNotifiedAgain() {
    let pane = claudeLimited()
    pane.tick(at: Harness.resetAt.addingTimeInterval(30))
    pane.notice(.fired)
    pane.advance(by: 60)
    pane.send(.turnEnded(TurnEnd(promptID: "p2")))
    XCTAssertNil(pane.banner)
    pane.hitsTheLimit(resetsAt: Harness.resetAt.addingTimeInterval(5 * 3_600), at: Harness.resetAt.addingTimeInterval(3_600))
    XCTAssertEqual(notices(pane, .limitHit).count, 2)
  }

  // MARK: MF2 — a Codex resume is the owner's unless CommandOS typed it

  /// ⟲ P4: the owner retries a Codex pane at its limit and it fails again on the same window and reset.
  /// No "continued" and one limit-hit notification; the reset counts as resumed, so the banner only says
  /// when it resets — never "Resumes" — and nothing is typed, even with `codexWritesEnabled`.
  func testACodexOwnerRetryIsQuietAndNeverTyped() {
    let pane = codexLimited { $0.codexWritesEnabled = true }
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resumes Mon Oct 12, 9:00 AM.")
    pane.advance(by: 60)
    pane.send(.promptRecorded(markers: []), ownerProven: true)
    pane.send(.turnStarted())
    XCTAssertNil(pane.banner)
    pane.advance(by: 5)
    pane.failsOnTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(3_600))
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(notices(pane, .continued), [])
    XCTAssertEqual(notices(pane, .limitHit).count, 1)
  }

  /// ⟲ For Codex, "continued" — the banner and the notification — comes only from CommandOS's own typed
  /// "continue" once the agent recorded it; the turns after it add nothing. A refused one sends nothing.
  func testCodexContinuedComesOnlyFromItsRecordedTypedContinue() {
    let pane = codexLimited { $0.codexWritesEnabled = true }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertEqual(notices(pane, .continued), [])
    pane.continueOutcome(failure: nil)
    XCTAssertEqual(pane.banner?.text, "Codex continued at 9:01 AM.")
    XCTAssertEqual(notices(pane, .continued).map(\.body), ["codex·personal·opus 2 continued at 9:01 AM."])
    pane.send(.turnStarted())
    pane.send(.turnEnded(TurnEnd()))
    XCTAssertNil(pane.banner)
    XCTAssertEqual(notices(pane, .continued).count, 1)

    let refused = codexLimited { $0.codexWritesEnabled = true }
    refused.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    refused.continueOutcome(failure: "the session is not ready for pasted text.")
    XCTAssertEqual(notices(refused, .continued), [])
    XCTAssertTrue(refused.banner?.text.hasSuffix("Corc did not type “continue”. The session is not ready for pasted text. Continue in the pane.") ?? false)
  }

  // MARK: MF3 — after a wake, a reading first

  /// ⟲ P2: the Mac slept through the reset. Nothing is typed until usage was read AFTER the wake and
  /// shows room — not on the wake's tick, not while only the reading from before the sleep is there.
  func testAfterAWakeNothingIsTypedUntilAReadingSinceShowsRoom() {
    let pane = codexLimited {
      $0.codexWritesEnabled = true
      $0.isUsageOn = true
    }
    pane.usageReads(weekly: 1)
    pane.tick(at: Harness.hitAt.addingTimeInterval(60))
    pane.sleep(for: Harness.weeklyResetAt.timeIntervalSince(pane.now) + 3_600)
    pane.tick(at: pane.now)
    XCTAssertEqual(pane.usageRefreshes, 1)
    pane.ticks(for: 60)
    XCTAssertEqual(pane.typedContinues, 0, "typed on the reading from before the sleep")
    pane.usageReads(weekly: 0.02)
    pane.tick(at: pane.now.addingTimeInterval(1))
    XCTAssertEqual(pane.typedContinues, 1)
  }

  /// ⟲ After a wake with usage off nothing can show room: the owner resumes at once — banner only,
  /// never typed.
  func testAfterAWakeWithUsageOffTheOwnerResumes() {
    let pane = codexLimited { $0.codexWritesEnabled = true }
    pane.tick(at: Harness.hitAt.addingTimeInterval(60))
    pane.sleep(for: Harness.weeklyResetAt.timeIntervalSince(pane.now) + 3_600)
    pane.tick(at: pane.now)
    pane.tick(at: pane.now.addingTimeInterval(1))
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
    pane.ticks(for: 30 * 60)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
  }

  /// Codex wrote the weekly limit at 3:05 PM, the Mac slept until past its reset, and CommandOS reads the
  /// limit only at the wake (review-cx LOW-b): the wait starts after the wake, so no tick of it saw the
  /// sleep. Usage reads full before the sleep.
  private func codexLimitReadAfterTheWake(_ configure: (Harness) -> Void = { _ in }) -> Harness {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    configure(pane)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.promptSubmitted(promptID: "p2", markers: []))
    pane.sleep(for: Harness.weeklyResetAt.timeIntervalSince(pane.now) + 3_600)
    let hit = UsageLimitHit(
      subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: Harness.hitAt)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))), at: Harness.hitAt)
    return pane
  }

  /// ⟲ review-cx LOW-b: a limit written before the sleep and read at the wake waits for a reading since
  /// the wake, as one whose wait slept: nothing is typed at the wake on the reading from before it.
  func testALimitReadOnlyAfterTheWakeWaitsForAReadingSince() {
    let pane = codexLimitReadAfterTheWake {
      $0.isUsageOn = true
      $0.usageReads(weekly: 1)
    }
    pane.tick(at: pane.now.addingTimeInterval(1))
    XCTAssertEqual(pane.typedContinues, 0, "typed at the wake with no reading since it")
    XCTAssertEqual(pane.usageRefreshes, 1)
    pane.usageReads(weekly: 0.02)
    pane.tick(at: pane.now.addingTimeInterval(1))
    XCTAssertEqual(pane.typedContinues, 1)
  }

  /// ⟲ review-cx LOW-b with usage off: no reading can come, so the owner resumes — banner only.
  func testALimitReadOnlyAfterTheWakeWithUsageOffIsTheOwners() {
    let pane = codexLimitReadAfterTheWake()
    pane.ticks(for: 30 * 60)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
  }

  /// ⟲ P2b: the clock is set an hour ahead at 3:06, past a 3:10 reset that has not come. The reading from
  /// before the jump (taken just before the hit, so it still shows room) types nothing, nor does a
  /// reading since that shows the window full; when none with room comes in time, the owner resumes
  /// (banner only).
  func testAClockJumpPastTheResetTypesNothingWhileTheWindowIsFull() {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.isUsageOn = true
    pane.ranOneTurn()
    pane.usageReads(fiveHour: 0.95, weekly: 0.5, fiveHourResets: Harness.resetAt)
    pane.hitsTheLimit(window: .fiveHour, resetsAt: Harness.resetAt)
    pane.tick(at: Harness.hitAt.addingTimeInterval(60))
    pane.sleep(for: 3_600)
    pane.tick(at: pane.now)
    pane.tick(at: pane.now.addingTimeInterval(1))
    XCTAssertEqual(pane.typedContinues, 0, "typed on the reading from before the jump")
    pane.usageReads(fiveHour: 1, weekly: 0.5, fiveHourResets: Harness.resetAt)
    pane.ticks(for: LimitWatchPane.wakeReadWait + 60)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, "Codex 5-hour limit reached. It was due to reset at 3:10 PM.")
  }

  /// ⟲ A wake before the reset: a reading since that shows the window still full releases nothing; the
  /// "continue" waits for one with room, then goes once.
  func testAWakeBeforeTheResetWaitsForAReadingWithRoom() {
    let pane = codexLimited(window: .fiveHour, resetsAt: Harness.resetAt) {
      $0.codexWritesEnabled = true
      $0.isUsageOn = true
    }
    pane.usageReads(fiveHour: 1, weekly: 0.5, fiveHourResets: Harness.resetAt)
    pane.tick(at: Harness.hitAt.addingTimeInterval(30))
    pane.sleep(for: 120)
    pane.tick(at: pane.now)
    pane.usageReads(fiveHour: 1, weekly: 0.5, fiveHourResets: Harness.resetAt)
    pane.tick(at: Harness.resetAt.addingTimeInterval(90))
    XCTAssertEqual(pane.typedContinues, 0, "typed with no reading that shows room")
    pane.usageReads(fiveHour: 0.01, weekly: 0.5, fiveHourResets: Harness.resetAt.addingTimeInterval(5 * 3_600))
    pane.tick(at: pane.now.addingTimeInterval(1))
    XCTAssertEqual(pane.typedContinues, 1)
  }
}
