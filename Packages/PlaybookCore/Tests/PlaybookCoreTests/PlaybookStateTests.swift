import CryptoKit
import Foundation
import PlaybookCore
import SessionAllocation
import XCTest

/// Plan §3.1, §3.10, D9, D11, A8, A9 — PB1 issue 7 (and the D9 failure count of issue 6). State lives
/// in CommandOS, never in the file; every change returns a new record.
final class PlaybookStateTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
  private var t1: Date { t0.addingTimeInterval(3_600) }

  private func playbook(_ header: String) throws -> PlaybookDefinition {
    try PlaybookParser.parse(id: "security", text: "---\n\(header)\n---\nJob.\n")
  }

  private let base = "role: Reviewer\nschedule: weekly mon 08:00"

  // MARK: Controls

  /// ⟲ D11: a playbook the scan finds is Off, whoever wrote the file.
  func testADiscoveredPlaybookIsOff() {
    XCTAssertEqual(PlaybookRecord.discovered.mode, .off)
    XCTAssertNil(PlaybookRecord.discovered.watermark)
    XCTAssertNil(PlaybookRecord.discovered.approvedSpendHash)
  }

  /// ⟲ A8: Turn On approves the spend lines and sets the watermark to now.
  func testTurnOnApprovesAndSetsTheWatermarkToNow() {
    let record = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")

    XCTAssertEqual(record, PlaybookRecord(mode: .on, approvedSpendHash: "abc", watermark: t0))
  }

  func testTurnOffForgetsTheApprovalAndTheWatermark() {
    let record = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc").turningOff()

    XCTAssertEqual(record, PlaybookRecord(mode: .off))
  }

  /// ⟲ A8: Resume sets the watermark to now and failures start over.
  func testResumeSetsTheWatermarkAndClearsFailures() {
    let paused = PlaybookRecord(mode: .paused(.failures), approvedSpendHash: "abc", watermark: t0, failuresInARow: 2)

    XCTAssertEqual(paused.resuming(now: t1), PlaybookRecord(mode: .on, approvedSpendHash: "abc", watermark: t1))
    XCTAssertEqual(PlaybookRecord.discovered.resuming(now: t1), .discovered, "only a paused playbook resumes")
  }

  func testPauseOnlyPausesAnOnPlaybook() {
    XCTAssertEqual(PlaybookRecord(mode: .on).pausing().mode, .paused(.byOwner))
    XCTAssertEqual(PlaybookRecord.discovered.pausing(), .discovered)
  }

  /// ⟲ A8: approving a Needs-review playbook turns it on with the new lines and the watermark at now.
  func testApproveTurnsANeedsReviewPlaybookBackOn() {
    let review = PlaybookRecord(mode: .needsReview, approvedSpendHash: "old", watermark: t0)

    XCTAssertEqual(review.approving(now: t1, spendHash: "new"), PlaybookRecord(mode: .on, approvedSpendHash: "new", watermark: t1))
    XCTAssertEqual(PlaybookRecord(mode: .on).approving(now: t1, spendHash: "new"), PlaybookRecord(mode: .on))
  }

  // MARK: Spend lines (D9)

  /// ⟲ The hash covers exactly the spend lines: schedule, provider, account, model and time limit.
  func testTheSpendLinesHashChangesWithEverySpendLineAndNothingElse() throws {
    let original = try playbook(base).spendLinesHash
    for line in ["provider: codex", "account: personal", "model: sonnet", "time-limit: 60m"] {
      XCTAssertNotEqual(try playbook(base + "\n" + line).spendLinesHash, original, line)
    }
    XCTAssertNotEqual(try playbook("role: Reviewer\nschedule: weekly tue 08:00").spendLinesHash, original)
    for line in ["name: Other", "target: docs/"] {
      XCTAssertEqual(try playbook(base + "\n" + line).spendLinesHash, original, line)
    }
    XCTAssertEqual(try playbook("role: Someone else\nschedule: weekly mon 08:00").spendLinesHash, original)
  }

  /// Values, not raw lines: writing out a default changes nothing — the audit default model by name
  /// (`opus`) included.
  func testWritingOutADefaultIsNoChange() throws {
    let explicit = try playbook(base + "\nprovider: claude\naccount: auto\nmodel: default\ntime-limit: 30m")

    XCTAssertEqual(explicit.spendLinesHash, try playbook(base).spendLinesHash)
    XCTAssertEqual(try playbook(base + "\nmodel: opus").spendLinesHash, try playbook(base).spendLinesHash)
    XCTAssertEqual(explicit.spendLinesHash.count, 64)
  }

  /// ⟲ Spend safety (orchestrator, 2026-10-01): the hash holds the RESOLVED spend values. When the audit
  /// default changes (sonnet → opus), an approved `model: default` playbook goes to Needs review instead
  /// of moving to the new model silently; approving records the new resolved value; a playbook that
  /// names its model is untouched. Account and time limit are resolved by the parser already.
  func testAChangedAuditDefaultPutsAnApprovedDefaultPlaybookInNeedsReview() throws {
    let defaulted = try playbook(base)
    let approvedUnderSonnet = PlaybookRecord.discovered.turningOn(
      now: t0, spendHash: defaulted.spendLinesHash(auditDefault: { _ in "sonnet" }))

    XCTAssertNotEqual(defaulted.spendLinesHash(auditDefault: { _ in "sonnet" }), defaulted.spendLinesHash)
    let review = approvedUnderSonnet.scanned(.valid(spendLinesHash: defaulted.spendLinesHash), now: t1)
    XCTAssertEqual(review.mode, .needsReview)
    XCTAssertEqual(approvedUnderSonnet.pausing().scanned(.valid(spendLinesHash: defaulted.spendLinesHash), now: t1).mode, .needsReview)

    let approved = review.approving(now: t1, spendHash: defaulted.spendLinesHash)
    XCTAssertEqual(approved.mode, .on)
    XCTAssertEqual(approved.approvedSpendHash, defaulted.spendLinesHash)
    XCTAssertEqual(approved.scanned(.valid(spendLinesHash: defaulted.spendLinesHash), now: t1), approved, "unchanged → stays On")

    let named = try playbook(base + "\nmodel: sonnet")
    XCTAssertEqual(named.spendLinesHash(auditDefault: { _ in "sonnet" }), named.spendLinesHash)
    XCTAssertEqual(named.spendLinesHash(auditDefault: { _ in "fable" }), named.spendLinesHash)
    XCTAssertTrue(defaulted.spendLines.contains("account=auto"))
    XCTAssertTrue(defaulted.spendLines.contains("time-limit=30m"))
  }

  /// ⟲ The one-time migration fails safe: an approval recorded before the hash held the resolved model
  /// (its line read `model=default`) no longer matches, so an On `model: default` playbook goes to
  /// Needs review once. A playbook that names its model hashes as it did, so it stays On.
  func testApprovalsRecordedAgainstTheUnresolvedModelNeedReviewOnce() throws {
    func oldHash(model: String) -> String {
      let lines = "schedule=weekly mon 08:00\nprovider=claude\naccount=auto\nmodel=\(model)\ntime-limit=30m"
      return SHA256.hash(data: Data(lines.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    let defaulted = PlaybookRecord.discovered.turningOn(now: t0, spendHash: oldHash(model: "default"))
    XCTAssertEqual(
      defaulted.scanned(.valid(spendLinesHash: try playbook(base).spendLinesHash), now: t1).mode, .needsReview)

    let named = PlaybookRecord.discovered.turningOn(now: t0, spendHash: oldHash(model: "sonnet"))
    XCTAssertEqual(named.scanned(.valid(spendLinesHash: try playbook(base + "\nmodel: sonnet").spendLinesHash), now: t1), named)
  }

  /// ⟲ D9: changed spend lines on an On or Paused playbook → Needs review. Off stays Off.
  func testTheScanFlagsChangedSpendLines() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")

    XCTAssertEqual(on.scanned(.valid(spendLinesHash: "abc"), now: t1), on)
    XCTAssertEqual(on.scanned(.valid(spendLinesHash: "xyz"), now: t1).mode, .needsReview)
    XCTAssertEqual(on.pausing().scanned(.valid(spendLinesHash: "xyz"), now: t1).mode, .needsReview)
    XCTAssertEqual(PlaybookRecord.discovered.scanned(.valid(spendLinesHash: "xyz"), now: t1), .discovered)
    XCTAssertEqual(on.scanned(.invalid, now: t1).mode, .on, "an invalid file never runs anyway")
  }

  /// ⟲ Review L1: Needs review keeps the pause it replaced. A self-pause still lights the dot (and the
  /// Approve confirm can name it); approving, turning off or a new pause clears it. A playbook that was
  /// On keeps none.
  func testNeedsReviewKeepsThePauseItReplaced() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")
    let changed = PlaybookScan.valid(spendLinesHash: "xyz")
    for reason in [PauseReason.byOwner, .failures, .fenceBreach, .modelNotFound] {
      let paused = PlaybookRecord(mode: .paused(reason), approvedSpendHash: "abc", watermark: t0)
      let review = paused.scanned(changed, now: t1)

      XCTAssertEqual(review.mode, .needsReview, "\(reason)")
      XCTAssertEqual(review.pausedBeforeReview, reason)
      XCTAssertEqual(review.selfPauseReason, reason == .byOwner ? nil : reason)
      XCTAssertFalse(review.isSelfPaused, "the mode is Needs review")
      XCTAssertEqual(review.scanned(changed, now: t1).pausedBeforeReview, reason, "a later scan keeps it")
      XCTAssertNil(review.approving(now: t1, spendHash: "xyz").pausedBeforeReview)
      XCTAssertNil(review.turningOff().pausedBeforeReview)
      XCTAssertNil(
        review.finishingRun(PlaybookRunOutcome(.failed(reason: "x"), isFenceBreach: true)).pausedBeforeReview,
        "a new pause replaces it")
    }
    XCTAssertNil(on.scanned(changed, now: t1).pausedBeforeReview)
    XCTAssertEqual(PlaybookRecord(mode: .paused(.fenceBreach)).selfPauseReason, .fenceBreach)
    XCTAssertNil(on.selfPauseReason)
  }

  /// A folder that comes back after Missing does not run the slots that passed meanwhile at once.
  func testAFolderBackFromMissingGetsTheWatermarkAtNow() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")
    let missing = on.scanned(.missing, now: t0)

    XCTAssertTrue(missing.isMissing)
    XCTAssertEqual(missing.mode, .on)
    let back = missing.scanned(.valid(spendLinesHash: "abc"), now: t1)
    XCTAssertFalse(back.isMissing)
    XCTAssertEqual(back.watermark, t1)
    XCTAssertNil(PlaybookRecord.discovered.scanned(.missing, now: t0).scanned(.invalid, now: t1).watermark)
  }

  /// ⟲ LOW-4: fixing a typo that made the file Invalid does not run a past slot at once. The
  /// watermark moves to now, as when a folder comes back from Missing.
  func testAFileBackFromInvalidGetsTheWatermarkAtNow() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")
    let invalid = on.scanned(.invalid, now: t0)
    XCTAssertTrue(invalid.isInvalid)
    XCTAssertEqual(invalid.watermark, t0)

    let fixed = invalid.scanned(.valid(spendLinesHash: "abc"), now: t1)

    XCTAssertFalse(fixed.isInvalid)
    XCTAssertEqual(fixed.mode, .on)
    XCTAssertEqual(fixed.watermark, t1)
    XCTAssertEqual(fixed.scanned(.valid(spendLinesHash: "abc"), now: t1.addingTimeInterval(60)).watermark, t1)
    XCTAssertNil(PlaybookRecord.discovered.scanned(.invalid, now: t0).scanned(.valid(spendLinesHash: "x"), now: t1).watermark)
  }

  // MARK: Runs and failures (D9, A9)

  /// ⟲ Two failed runs in a row pause an On playbook. Unreadable findings, timed out and interrupted
  /// count as failures; a completed run starts the count over.
  func testTwoFailuresInARowPause() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")
    for failure in [PlaybookRunResult.failed(reason: "x"), .findingsUnreadable, .timedOut, .interrupted] {
      let once = on.finishingRun(PlaybookRunOutcome(failure))
      XCTAssertEqual(once.mode, .on, "\(failure)")
      XCTAssertEqual(once.failuresInARow, 1)
      XCTAssertEqual(once.finishingRun(PlaybookRunOutcome(.timedOut)).mode, .paused(.failures), "\(failure)")
    }
    let reset = on.finishingRun(PlaybookRunOutcome(.timedOut)).finishingRun(PlaybookRunOutcome(.completed(.none)))
    XCTAssertEqual(reset.failuresInARow, 0)
    XCTAssertEqual(reset.finishingRun(PlaybookRunOutcome(.timedOut)).mode, .on)
    XCTAssertEqual(PlaybookTunables.failuresBeforePause, 2)
  }

  /// A stop by Chase, a stop for usage and a skip are not failures and do not reset the count.
  func testStopsAndSkipsDoNotCount() {
    let once = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc").finishingRun(PlaybookRunOutcome(.failed(reason: "x")))
    for other in [PlaybookRunResult.stopped, .stoppedForUsage, .skipped(reason: "usage off")] {
      XCTAssertEqual(once.finishingRun(PlaybookRunOutcome(other)).failuresInARow, 1, "\(other)")
      XCTAssertEqual(once.finishingRun(PlaybookRunOutcome(other)).mode, .on, "\(other)")
    }
  }

  /// ⟲ A fence breach pauses at once, whatever the result.
  func testAFenceBreachPausesAtOnce() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")

    let breached = on.finishingRun(PlaybookRunOutcome(.completed(.none), isFenceBreach: true))

    XCTAssertEqual(breached.mode, .paused(.fenceBreach))
    XCTAssertTrue(breached.isSelfPaused)
    XCTAssertFalse(on.pausing().isSelfPaused)
  }

  /// ⟲ A breach while Chase has it paused, or while it needs review, still shows: Paused (fence
  /// breach), so Resume is a choice made knowing it.
  func testABreachAlsoPausesAPausedOrNeedsReviewPlaybook() {
    let breach = PlaybookRunOutcome(.completed(.none), isFenceBreach: true)

    XCTAssertEqual(PlaybookRecord(mode: .paused(.byOwner)).finishingRun(breach).mode, .paused(.fenceBreach))
    XCTAssertEqual(PlaybookRecord(mode: .needsReview).finishingRun(breach).mode, .paused(.fenceBreach))
    XCTAssertEqual(PlaybookRecord.discovered.finishingRun(breach).mode, .off)
  }

  /// An Off playbook run by Run Now stays Off, even after failures or a breach.
  func testAnOffPlaybookKeepsItsMode() {
    let failed = PlaybookRecord.discovered.finishingRun(PlaybookRunOutcome(.timedOut)).finishingRun(
      PlaybookRunOutcome(.failed(reason: "x"), isFenceBreach: true))

    XCTAssertEqual(failed.mode, .off)
    XCTAssertEqual(failed.failuresInARow, 2)
  }

  /// A run is marked before anything spends; a scheduled one counts toward the day's caps.
  func testStartingARunMarksItAndCountsScheduledRunsPerDay() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")

    let first = on.startingRun(id: "r1", trigger: .scheduled, dayKey: "2026-10-05")
    XCTAssertEqual(first.runningRunID, "r1")
    XCTAssertEqual(first.scheduledRuns(onDay: "2026-10-05"), 1)
    let done = first.finishingRun(PlaybookRunOutcome(.completed(.none)))
    XCTAssertNil(done.runningRunID)
    XCTAssertEqual(done.startingRun(id: "r2", trigger: .scheduled, dayKey: "2026-10-05").scheduledRuns(onDay: "2026-10-05"), 2)
    XCTAssertEqual(done.startingRun(id: "r2", trigger: .scheduled, dayKey: "2026-10-06").scheduledRuns(onDay: "2026-10-06"), 1)
    XCTAssertEqual(done.startingRun(id: "r2", trigger: .runNow, dayKey: "2026-10-05").scheduledRuns(onDay: "2026-10-05"), 1)
    XCTAssertEqual(done.scheduledRuns(onDay: "2026-10-06"), 0)
  }

  /// ⟲ §3.3 step 4: taking a slot moves the watermark and marks the run in one change, so one
  /// state.json write holds both and a crash in between cannot re-run the slot.
  func testTakingASlotMovesTheWatermarkAndMarksTheRunTogether() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc")

    let taken = on.takingSlot(t1, runID: "r1", dayKey: "2026-10-05")

    XCTAssertEqual(taken.watermark, t1)
    XCTAssertEqual(taken.runningRunID, "r1")
    XCTAssertEqual(taken.scheduledRuns(onDay: "2026-10-05"), 1)
  }

  // MARK: The whole state

  /// ⟲ A8: Pause All off sets every On playbook's watermark to now.
  func testPauseAllOffSetsOnWatermarksToNow() {
    let a = PlaybookKey(repository: "/private/tmp/repo", projectSubpath: "", id: "a")
    let b = PlaybookKey(repository: "/private/tmp/repo", projectSubpath: "", id: "b")
    let states = PlaybookStates.empty
      .setting(PlaybookRecord.discovered.turningOn(now: t0, spendHash: "h"), for: a)
      .setting(PlaybookRecord(mode: .paused(.byOwner), watermark: t0), for: b)
      .settingPauseAll(true, now: t0)

    XCTAssertTrue(states.isPauseAll)
    XCTAssertEqual(states.record(for: a)?.watermark, t0)
    let resumed = states.settingPauseAll(false, now: t1)
    XCTAssertFalse(resumed.isPauseAll)
    XCTAssertEqual(resumed.record(for: a)?.watermark, t1)
    XCTAssertEqual(resumed.record(for: b)?.watermark, t0, "a paused playbook gets its watermark on Resume")
  }

  /// ⟲ LOW-3: Pause All off while it is already off changes nothing; it must not drop a pending
  /// catch-up by moving every watermark to now.
  func testPauseAllOffWhenAlreadyOffKeepsTheWatermarks() {
    let a = PlaybookKey(repository: "/private/tmp/repo", projectSubpath: "", id: "a")
    let states = PlaybookStates.empty.setting(PlaybookRecord.discovered.turningOn(now: t0, spendHash: "h"), for: a)

    XCTAssertEqual(states.settingPauseAll(false, now: t1), states)
    XCTAssertEqual(states.settingPauseAll(true, now: t1).settingPauseAll(true, now: t1).record(for: a)?.watermark, t0)
  }

  func testTheStateCountsScheduledRunsAcrossPlaybooksAndFindsTheRunningOne() {
    let a = PlaybookKey(repository: "/private/tmp/repo", projectSubpath: "", id: "a")
    let b = PlaybookKey(repository: "/private/tmp/repo", projectSubpath: "app", id: "a")
    let states = PlaybookStates.empty
      .setting(PlaybookRecord(mode: .on, scheduledRunDay: "2026-10-05", scheduledRunsOnDay: 1), for: a)
      .setting(PlaybookRecord(mode: .on, runningRunID: "r9", scheduledRunDay: "2026-10-05", scheduledRunsOnDay: 1), for: b)

    XCTAssertEqual(states.scheduledRuns(onDay: "2026-10-05"), 2)
    XCTAssertEqual(states.runningKey, b)
    XCTAssertEqual(states.entries.map(\.key), [a, b])
  }

  func testTheStateRoundTripsThroughJSON() throws {
    let key = PlaybookKey(repository: "/private/tmp/repo", projectSubpath: "", id: "security")
    let other = PlaybookKey(repository: "/private/tmp/repo", projectSubpath: "", id: "docs")
    let states = PlaybookStates.empty
      .setting(PlaybookRecord(mode: .paused(.fenceBreach), approvedSpendHash: "h", watermark: t0, failuresInARow: 1), for: key)
      .setting(
        PlaybookRecord(
          mode: .needsReview, approvedSpendHash: "h", pausedBeforeReview: .failures, approvedUnresolvedSpendHash: "w"),
        for: other)
      .settingPauseAll(true, now: t0)

    let decoded = try JSONDecoder().decode(PlaybookStates.self, from: JSONEncoder().encode(states))

    XCTAssertEqual(decoded, states)
    XCTAssertEqual(decoded.schemaVersion, PlaybookStates.currentSchemaVersion)
  }

  /// ⟲ Round-2 L4: a state.json written before `isInvalid` existed still reads, as not invalid.
  func testARecordWithoutIsInvalidStillDecodes() throws {
    let record = PlaybookRecord(mode: .on, approvedSpendHash: "h", watermark: t0, failuresInARow: 1)
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
    XCTAssertNotNil(object.removeValue(forKey: "isInvalid"))

    let decoded = try JSONDecoder().decode(PlaybookRecord.self, from: JSONSerialization.data(withJSONObject: object))

    XCTAssertEqual(decoded, record)
    XCTAssertFalse(decoded.isInvalid)
    XCTAssertNil(object["pausedBeforeReview"], "a record from before L1 has no kept pause")
    XCTAssertNil(decoded.pausedBeforeReview)
    XCTAssertNil(decoded.approvedUnresolvedSpendHash)
  }

  // MARK: Row chip

  func testTheChipShowsRunningThenWhatBlocksThenTheMode() {
    let on = PlaybookRecord(mode: .on)

    XCTAssertEqual(PlaybookChip(record: on, scan: .valid(spendLinesHash: "h"), provider: .claude), .on)
    XCTAssertEqual(PlaybookChip(record: .discovered, scan: .valid(spendLinesHash: "h"), provider: .claude), .off)
    XCTAssertEqual(PlaybookChip(record: on, scan: .invalid, provider: nil), .invalid)
    XCTAssertEqual(PlaybookChip(record: on, scan: .missing, provider: nil), .missing)
    XCTAssertEqual(PlaybookChip(record: on, scan: .valid(spendLinesHash: "h"), provider: .codex), .codexOff)
    // No record: `state.json` can't be read, so the mode is unknown (QA11); the file still decides.
    XCTAssertEqual(PlaybookChip(record: nil, scan: .valid(spendLinesHash: "h"), provider: .claude), .unknown)
    XCTAssertEqual(PlaybookChip(record: nil, scan: .invalid, provider: nil), .invalid)
    XCTAssertEqual(
      PlaybookChip(record: on.startingRun(id: "r", trigger: .runNow, dayKey: "d"), scan: .invalid, provider: nil), .running)
    XCTAssertEqual(
      PlaybookChip(record: PlaybookRecord(mode: .paused(.failures)), scan: .valid(spendLinesHash: "h"), provider: .claude),
      .paused(.failures))
  }
}

extension FindingsCounts {
  static let none = FindingsCounts(new: 0, reopened: 0, stillOpen: 0, resolved: 0, notRechecked: 0, notSent: 0)
}
