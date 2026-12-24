import PlaybookCore
import SessionAllocation
import XCTest

/// Review MED-1 and L1 (2026-10-01): Turn On and Approve Changes name what they approve — the model,
/// the account and the time limit, in Run Now's words — and Needs review says why when nothing in the
/// file changed, and which pause it replaced.
final class PlaybookConfirmTextTests: XCTestCase {
  private func playbook(_ extra: String = "") throws -> PlaybookDefinition {
    try PlaybookParser.parse(id: "security", text: "---\nrole: Reviewer\nschedule: weekly mon 08:00\n\(extra)---\nJob.\n")
  }

  /// Every model these tests use is a Claude name CommandOS knows.
  private let known = PlaybookKnownModels(codex: [])

  private func review(approved: String?, pause: PauseReason? = nil) -> PlaybookRecord {
    PlaybookRecord(mode: .needsReview, approvedSpendHash: approved, pausedBeforeReview: pause)
  }

  /// ⟲ What each run uses, as Run Now says it ("Claude · Personal with opus").
  func testTheSpendLineNamesTheAccountTheModelAndTheTimeLimit() throws {
    XCTAssertEqual(
      PlaybookGuardText.spendLine(for: try playbook()),
      "Each run uses whichever Claude account has the most room, with opus (the audit default), up to 30 minutes.")
    XCTAssertEqual(
      PlaybookGuardText.spendLine(for: try playbook("account: personal\nmodel: sonnet\ntime-limit: 60m\n")),
      "Each run uses Claude · Personal with sonnet, up to 60 minutes.")
  }

  /// The record Turn On writes for `approved`, then the scan of `current`.
  private func scanned(approved: PlaybookDefinition, current: PlaybookDefinition) -> PlaybookRecord {
    PlaybookRecord.discovered
      .turningOn(now: Date(), spendHash: approved.spendLinesHash, unresolvedSpendHash: approved.unresolvedSpendLinesHash)
      .scanned(.valid(spendLinesHash: current.spendLinesHash), now: Date())
  }

  /// ⟲ Re-review MED-A (permanent): approved with `model: sonnet`, then the FILE edited to
  /// `model: default` (an agent raising spend). That is a file edit, and nothing may call it a default
  /// change — not the note, not the Approve confirm.
  func testAFileEditToModelDefaultIsNeverCalledADefaultChange() throws {
    let approved = try playbook("model: sonnet\n")
    let edited = try playbook()
    let review = scanned(approved: approved, current: edited)
    XCTAssertEqual(review.mode, .needsReview)

    XCTAssertNil(PlaybookGuardText.defaultChangeLine(for: edited, record: review))
    XCTAssertFalse(PlaybookGuardText.needsReviewNote(for: edited, record: review).contains("did not change"))
    XCTAssertFalse(PlaybookGuardText.scheduleConfirm(for: edited, record: review, isUsageOn: true, known: known).contains("did not change"))
    // The same edit approved by a build before a252c79 (it saved only the header-text hash).
    let legacy = PlaybookRecord(mode: .needsReview, approvedSpendHash: approved.unresolvedSpendLinesHash)
    XCTAssertNil(PlaybookGuardText.defaultChangeLine(for: edited, record: legacy))
  }

  /// ⟲ "Its file did not change" only when the file's spend lines, as written, are the ones approved:
  /// an approval that saved them (any future default move), or one from before a252c79, whose approved
  /// hash was that written form. An approval that saved only the resolved hash can't tell: no claim.
  func testADefaultChangeIsSaidOnlyWhenTheWrittenLinesAreTheApprovedOnes() throws {
    let defaulted = try playbook()
    let line = "Its file did not change: the audit default model is now opus, and this playbook uses the default."
    let underSonnet = PlaybookRecord(
      mode: .needsReview, approvedSpendHash: defaulted.spendLinesHash(auditDefault: { _ in "sonnet" }),
      approvedUnresolvedSpendHash: defaulted.unresolvedSpendLinesHash)
    let beforeResolving = PlaybookRecord(mode: .needsReview, approvedSpendHash: defaulted.unresolvedSpendLinesHash)
    let resolvedOnly = PlaybookRecord(
      mode: .needsReview, approvedSpendHash: defaulted.spendLinesHash(auditDefault: { _ in "sonnet" }))

    XCTAssertEqual(PlaybookGuardText.defaultChangeLine(for: defaulted, record: underSonnet), line)
    XCTAssertEqual(PlaybookGuardText.defaultChangeLine(for: defaulted, record: beforeResolving), line)
    XCTAssertNil(PlaybookGuardText.defaultChangeLine(for: defaulted, record: resolvedOnly))
    XCTAssertNil(PlaybookGuardText.defaultChangeLine(for: try playbook("time-limit: 60m\n"), record: underSonnet), "a file edit")
    XCTAssertNil(PlaybookGuardText.defaultChangeLine(for: defaulted, record: PlaybookRecord(mode: .needsReview)))
  }

  /// ⟲ Rulings re-review 2 LOW: approved with `model: default`, edited (Needs review), then the edit
  /// reverted with no default move. The spend is the approved one, so nothing says the default moved.
  func testAnEditThenRevertIsNeverCalledADefaultChange() throws {
    let approved = try playbook()
    let edited = try playbook("time-limit: 60m\n")
    let review = scanned(approved: approved, current: edited)
      .scanned(.valid(spendLinesHash: approved.spendLinesHash), now: Date())
    XCTAssertEqual(review.mode, .needsReview, "a revert does not clear Needs review")

    XCTAssertNil(PlaybookGuardText.defaultChangeLine(for: approved, record: review))
    XCTAssertFalse(PlaybookGuardText.needsReviewNote(for: approved, record: review).contains("did not change"))
  }

  /// ⟲ L1 + R20: the pause a Needs review replaced is said, and that approving keeps it.
  func testTheKeptPauseIsSaid() {
    XCTAssertEqual(
      PlaybookGuardText.keptPauseLine(.byOwner), "You had paused it before this change. Approving keeps it paused.")
    XCTAssertEqual(
      PlaybookGuardText.keptPauseLine(.failures),
      "Corc had paused it after 2 failed runs in a row. Approving keeps it paused.")
    XCTAssertEqual(
      PlaybookGuardText.keptPauseLine(.fenceBreach),
      "Corc had paused it after a fence breach. Approving keeps it paused. Check that run before you resume it.")
    XCTAssertNil(PlaybookGuardText.keptPauseLine(nil))
  }

  /// ⟲ MED-1: Turn On names what it approves, then the schedule and the guard, then the usage warning.
  func testTurnOnConfirmNamesWhatItApproves() throws {
    let defaulted = try playbook()
    let spend = "Each run uses whichever Claude account has the most room, with opus (the audit default), up to 30 minutes."
    let schedule = PlaybookGuardText.turnOnLine(for: defaulted.schedule)

    XCTAssertEqual(
      PlaybookGuardText.scheduleConfirm(for: defaulted, record: .discovered, isUsageOn: true, known: known), "\(spend) \(schedule)")
    XCTAssertEqual(
      PlaybookGuardText.scheduleConfirm(for: defaulted, record: .discovered, isUsageOn: false, known: known),
      "\(spend) \(schedule)\n\n\(PlaybookGuardText.usageOffWarning)")
  }

  /// ⟲ MED-1 + L1: Approve after the default moved says why, the pause it replaced, and the new model.
  func testApproveConfirmSaysWhyThePauseAndTheModel() throws {
    let defaulted = try playbook()
    let record = PlaybookRecord(
      mode: .needsReview, approvedSpendHash: defaulted.spendLinesHash(auditDefault: { _ in "sonnet" }),
      pausedBeforeReview: .fenceBreach, approvedUnresolvedSpendHash: defaulted.unresolvedSpendLinesHash)

    XCTAssertEqual(
      PlaybookGuardText.scheduleConfirm(for: defaulted, record: record, isUsageOn: true, known: known),
      "Its file did not change: the audit default model is now opus, and this playbook uses the default. Corc "
        + "had paused it after a fence breach. Approving keeps it paused. Check that run before you resume it.\n\n"
        + "Each run uses whichever Claude account has the most room, with opus (the audit default), up to 30 minutes. "
        + PlaybookGuardText.turnOnLine(for: defaulted.schedule, onceResumed: true))
  }

  /// The detail pane's Needs review note: why, when CommandOS can tell, and the pause it replaced.
  func testTheNeedsReviewNote() throws {
    let defaulted = try playbook()
    let generic = "Its schedule, provider, account, model or time limit changed since you turned it on, in its file or "
      + "in one of the Corc defaults it uses. It does not run on its schedule until you approve the change."

    XCTAssertEqual(PlaybookGuardText.needsReviewNote(for: defaulted, record: review(approved: "edited")), generic)
    XCTAssertEqual(
      PlaybookGuardText.needsReviewNote(
        for: defaulted,
        record: PlaybookRecord(
          mode: .needsReview, approvedSpendHash: "old", pausedBeforeReview: .failures,
          approvedUnresolvedSpendHash: defaulted.unresolvedSpendLinesHash)),
      "Its file did not change: the audit default model is now opus, and this playbook uses the default. It does not run "
        + "on its schedule until you approve the change. Corc had paused it after 2 failed runs in a row. "
        + "Approving keeps it paused.")
    XCTAssertEqual(PlaybookGuardText.needsReviewNote(for: nil, record: review(approved: "x")), generic)
  }
}
