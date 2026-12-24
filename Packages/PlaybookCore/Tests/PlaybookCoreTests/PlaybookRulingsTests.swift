import Foundation
import PlaybookCore
import SessionAllocation
import XCTest

/// Chase's Playbooks rulings of 2026-10-02. R18: a model the CLI does not know pauses the playbook
/// with a plain reason, and it is no fence breach. R19: a model name CommandOS does not know is a
/// warning, never Invalid. R20: approving a Needs review that replaced a pause keeps the pause.
final class PlaybookRulingsTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
  private var t1: Date { t0.addingTimeInterval(3_600) }
  private let notFound = PlaybookRunOutcome(.modelNotFound(model: "opsu"))

  private func playbook(_ extra: String = "") throws -> PlaybookDefinition {
    try PlaybookParser.parse(id: "security", text: "---\nrole: Reviewer\nschedule: weekly mon 08:00\n\(extra)---\nJob.\n")
  }

  // MARK: R18 — model not found

  /// ⟲ R18: a model not found pauses an On playbook at once — not after 2 failures — with its own
  /// reason, and it is a self-pause (the toolbar dot, "paused itself").
  func testAModelNotFoundPausesAnOnPlaybookAtOnce() {
    let on = PlaybookRecord.discovered.turningOn(now: t0, spendHash: "abc").startingRun(id: "r1", trigger: .scheduled, dayKey: "d")
    let after = on.finishingRun(notFound)

    XCTAssertEqual(after.mode, .paused(.modelNotFound))
    XCTAssertEqual(after.failuresInARow, 1)
    XCTAssertNil(after.runningRunID)
    XCTAssertTrue(after.isSelfPaused)
    XCTAssertEqual(after.selfPauseReason, .modelNotFound)
    XCTAssertTrue(PlaybookRunResult.modelNotFound(model: "x").countsAsFailure)
  }

  /// R18: only an On playbook pauses. Off stays Off (Resume must never turn on what Chase never did);
  /// a pause or a Needs review keeps its own words.
  func testAModelNotFoundLeavesEveryOtherModeAsItWas() {
    for mode in [PlaybookMode.off, .paused(.byOwner), .paused(.failures), .needsReview] {
      XCTAssertEqual(PlaybookRecord(mode: mode).finishingRun(notFound).mode, mode, "\(mode)")
    }
  }

  /// ⟲ A real breach still wins: a model not found whose fence check failed pauses for the breach.
  func testAFenceBreachStillWinsOverAModelNotFound() {
    let breach = PlaybookRunOutcome(.modelNotFound(model: "opsu"), isFenceBreach: true)
    XCTAssertEqual(PlaybookRecord(mode: .on).finishingRun(breach).mode, .paused(.fenceBreach))
  }

  /// ⟲ R18: the run's words — plain, the model named, no breach — and the problem tone.
  func testAModelNotFoundRunSaysSoPlainly() {
    let removed = PlaybookFenceFacts(hasFenceProblems: false, copy: .removed)
    XCTAssertEqual(notFound.shortText, "Model not found")
    XCTAssertEqual(
      notFound.detailText(removed),
      "Model not found: the CLI does not know “opsu”. Check the model name in its PLAYBOOK.md.")
    XCTAssertEqual(notFound.tone, .problem)
    XCTAssertEqual(PlaybookChip.paused(.modelNotFound).tone, .problem)
    XCTAssertEqual(PlaybookChip.paused(.modelNotFound).label(elapsed: nil), "Paused")
  }

  private let fix = "Fix the model name in PLAYBOOK.md, approve the change, then Resume."

  /// ⟲ R18 (review LOW-2): the pause note names the refused model, and the way back is Fix → Approve
  /// Changes → Resume. A record from before `refusedModel` takes the newest run's refusal; after another
  /// run such a record names none rather than a wrong one.
  func testThePauseNoteNamesTheRefusedModelAndTheWayBack() throws {
    for definition in [try playbook("model: opsu\n"), nil] {
      XCTAssertEqual(
        PlaybookModelText.pausedNote(refusedModel: "opsu", newestOutcome: PlaybookRunOutcome(.stopped), definition: definition),
        "Paused: model “opsu” not found. \(fix)")
      XCTAssertEqual(
        PlaybookModelText.pausedNote(refusedModel: nil, newestOutcome: notFound, definition: definition),
        "Paused: model “opsu” not found. \(fix)", "a record from before refusedModel")
    }
    for other in [PlaybookRunOutcome(.stopped), nil] {
      XCTAssertEqual(
        PlaybookModelText.pausedNote(refusedModel: nil, newestOutcome: other, definition: try playbook()),
        "Paused: its model was not found. \(fix)")
    }
  }

  /// ⟲ Review LOW-2: once the file names another model (fixed and approved, still paused), the note
  /// says what it is now instead of repeating that "opsu" was not found.
  func testThePauseNoteNamesTheNewModelOnceItChanged() throws {
    XCTAssertEqual(
      PlaybookModelText.pausedNote(refusedModel: nil, newestOutcome: notFound, definition: try playbook()),
      "Paused after model “opsu” was not found. Its model is now “opus”: Resume puts it back on its schedule.")
  }

  /// ⟲ Review nit (c): a Run Now since the pause makes the newest run something else. The record still
  /// knows the refused name, so a fixed name is never asked to be fixed again, and one not fixed still is.
  func testAFixedNameStaysFixedAfterAnotherRun() throws {
    let paused = PlaybookRecord(mode: .on).finishingRun(notFound).finishingRun(PlaybookRunOutcome(.stopped))
    XCTAssertEqual(paused.mode, .paused(.modelNotFound))
    let stopped = PlaybookRunOutcome(.stopped)

    XCTAssertEqual(
      PlaybookModelText.pausedNote(refusedModel: paused.refusedModel, newestOutcome: stopped, definition: try playbook()),
      "Paused after model “opsu” was not found. Its model is now “opus”: Resume puts it back on its schedule.")
    XCTAssertEqual(
      PlaybookModelText.pausedNote(
        refusedModel: paused.refusedModel, newestOutcome: stopped, definition: try playbook("model: opsu\n")),
      "Paused: model “opsu” not found. \(fix)", "a name not fixed")
  }

  /// ⟲ Review nit (b): Claude's names compare in any case (`ClaudeModelName`), so the refused name in
  /// another case is still the refused name. Codex's compare as written.
  func testThePauseNoteComparesClaudeNamesInAnyCase() throws {
    XCTAssertEqual(
      PlaybookModelText.pausedNote(
        refusedModel: "claude-opsu-5", newestOutcome: nil, definition: try playbook("model: Claude-Opsu-5\n")),
      "Paused: model “claude-opsu-5” not found. \(fix)")
    XCTAssertEqual(
      PlaybookModelText.pausedNote(
        refusedModel: "gpt-6-Sol", newestOutcome: nil, definition: try playbook("provider: codex\nmodel: gpt-6-sol\n")),
      "Paused after model “gpt-6-Sol” was not found. Its model is now “gpt-6-sol”: Resume puts it back on its schedule.")
  }

  /// ⟲ The record keeps the refused name for the pause a model not found made: the newest refusal while
  /// that pause (or a Needs review that replaced it) holds, through approving. It goes with the pause.
  func testTheRecordKeepsTheRefusedNameWhileItsPauseHolds() {
    let paused = PlaybookRecord(mode: .on, approvedSpendHash: "abc").finishingRun(notFound)
    XCTAssertEqual(paused.refusedModel, "opsu")
    let again = paused.finishingRun(PlaybookRunOutcome(.modelNotFound(model: "opux")))
    XCTAssertEqual(again.refusedModel, "opux", "a newer refusal")
    let review = again.scanned(.valid(spendLinesHash: "xyz"), now: t1)
    XCTAssertEqual(review.mode, .needsReview)
    XCTAssertEqual(review.refusedModel, "opux")
    let approved = review.approving(now: t1, spendHash: "xyz")
    XCTAssertEqual(approved.mode, .paused(.modelNotFound))
    XCTAssertEqual(approved.refusedModel, "opux")

    XCTAssertNil(approved.resuming(now: t1).refusedModel)
    XCTAssertNil(approved.turningOff().refusedModel)
    XCTAssertNil(approved.finishingRun(PlaybookRunOutcome(.failed(reason: "x"), isFenceBreach: true)).refusedModel)
    for mode in [PlaybookMode.off, .paused(.byOwner), .paused(.failures), .needsReview] {
      XCTAssertNil(PlaybookRecord(mode: mode).finishingRun(notFound).refusedModel, "\(mode)")
    }
  }

  /// `state.json` keeps the refused name; a record from before it reads none.
  func testTheRefusedNameIsSavedAndAnOldRecordReadsNone() throws {
    let paused = PlaybookRecord(mode: .on).finishingRun(notFound)
    let data = try JSONEncoder().encode(paused)
    XCTAssertEqual(try JSONDecoder().decode(PlaybookRecord.self, from: data), paused)

    var old = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertNotNil(old.removeValue(forKey: "refusedModel"))
    let read = try JSONDecoder().decode(PlaybookRecord.self, from: try JSONSerialization.data(withJSONObject: old))
    XCTAssertEqual(read.mode, .paused(.modelNotFound))
    XCTAssertNil(read.refusedModel)
  }

  /// A model name is shown on one line: the parser keeps it plain, but a CLI's message is not a file.
  func testAModelNameIsShownOnOneLine() {
    let odd = PlaybookRunOutcome(.modelNotFound(model: "a\nb\u{202E}c"))
    XCTAssertEqual(
      PlaybookModelText.pausedNote(refusedModel: nil, newestOutcome: odd, definition: nil),
      "Paused: model “abc” not found. Fix the model name in PLAYBOOK.md, approve the change, then Resume.")
  }

  // MARK: R19 — a model CommandOS does not know

  private let known = PlaybookKnownModels(codex: ["gpt-6-sol", "gpt-6-luna"])

  /// ⟲ R19 (review MED-1): Claude's names follow one rule, the init check's — a family alias or a
  /// full `claude-<family>-<digit>…` id, either with a `[…]` suffix, in any case.
  func testClaudeNamesFollowTheInitChecksRule() {
    let valid = [
      "haiku", "sonnet", "opus", "fable", "Sonnet", "OPUS", "opus[1m]", "sonnet[1m]", "OPUS[1M]", "claude-opus-5-5",
      "claude-sonnet-5-5", "claude-haiku-4-5", "claude-haiku-4-5-20251001", "claude-fable-5-1", "claude-opus-5-5[1m]",
      "Claude-Opus-5-5",
    ]
    for name in valid {
      XCTAssertTrue(known.knows(name, for: .claude), name)
    }
    let unknown = [
      "opsu", "claude-opsu-5", "claude-opus", "claude-opus-", "claude-opus-mini-1", "claude", "opus5", "[1m]", "opus[1m",
      "claude-3-opus-20240229", "gpt-6-sol",
    ]
    for name in unknown {
      XCTAssertFalse(known.knows(name, for: .claude), name)
    }
  }

  /// ⟲ R19: Codex's slugs exactly, from the account's list.
  func testCodexSlugsMatchExactly() {
    XCTAssertTrue(known.knows("gpt-6-luna", for: .codex))
    XCTAssertFalse(known.knows("luna", for: .codex), "a bare name is not the slug")
    XCTAssertFalse(known.knows("GPT-6-SOL", for: .codex))
    XCTAssertFalse(known.knows("opus", for: .codex))
  }

  /// ⟲ R19: an unknown name is a warning beside the model, and the playbook stays valid: the parser
  /// takes it, and it can run. `model: default` asks for a known one.
  func testAnUnknownModelIsAWarningAndStaysValid() throws {
    let typo = try playbook("model: opsu\n")
    XCTAssertEqual(typo.model, .named("opsu"))
    XCTAssertEqual(PlaybookModelText.warning(for: typo, known: known), "Not a known model")
    XCTAssertEqual(PlaybookModelText.warning(for: try playbook("model: claude-opsu-5\n"), known: known), "Not a known model")
    XCTAssertNil(PlaybookModelText.warning(for: try playbook(), known: known), "default is opus")
    for valid in ["sonnet", "fable", "opus[1m]", "claude-opus-5-5", "claude-haiku-4-5-20251001"] {
      XCTAssertNil(PlaybookModelText.warning(for: try playbook("model: \(valid)\n"), known: known), valid)
    }
    XCTAssertNil(PlaybookModelText.warning(for: try playbook("provider: codex\nmodel: gpt-6-sol\n"), known: known))
    XCTAssertEqual(
      PlaybookModelText.warning(for: try playbook("provider: codex\nmodel: gpt-7-nova\n"), known: known), "Not a known model")
    XCTAssertEqual(
      PlaybookChip(
        record: .discovered, scan: .valid(spendLinesHash: typo.spendLinesHash), provider: typo.provider),
      .off, "not Invalid")
  }

  /// ⟲ Review LOW-4: the warning's help says what happens if the CLI does not know the name either.
  func testTheWarningsHelpSaysWhatHappens() {
    XCTAssertEqual(
      PlaybookModelText.unknownHelp,
      "Corc does not know this model name. The playbook still runs: a new model can come out before Corc "
        + "knows it. If the CLI does not know the name either, the run ends as Model not found, and an On playbook pauses.")
  }

  /// ⟲ corc: Turn On and Run Now name an unknown model in one plain line; a known one adds nothing.
  func testTheConfirmsNameAnUnknownModel() throws {
    let line = "Not a known model: “opsu”. If the CLI does not know it either, the run ends as Model not found."
    let typo = try playbook("model: opsu\n")
    let turnOn = PlaybookGuardText.scheduleConfirm(for: typo, record: .discovered, isUsageOn: true, known: known)
    XCTAssertEqual(
      turnOn, "\(PlaybookGuardText.spendLine(for: typo)) \(PlaybookGuardText.turnOnLine(for: typo.schedule))\n\n\(line)")
    let usual = try playbook("model: claude-opus-5-5\n")
    XCTAssertFalse(
      PlaybookGuardText.scheduleConfirm(for: usual, record: .discovered, isUsageOn: true, known: known).contains("known"))

    let runNow = PlaybookGuardText.runNowConfirm(
      account: .claudePersonal, model: "opsu", timeLimitMinutes: 30, quota: nil, known: known)
    let plain = PlaybookGuardText.runNowLine(account: .claudePersonal, model: "opsu", timeLimitMinutes: 30, quota: nil)
    XCTAssertEqual(runNow, "\(plain)\n\n\(line)")
    XCTAssertEqual(
      PlaybookGuardText.runNowConfirm(account: .codexPersonal, model: "gpt-6-sol", timeLimitMinutes: 30, quota: nil, known: known),
      PlaybookGuardText.runNowLine(account: .codexPersonal, model: "gpt-6-sol", timeLimitMinutes: 30, quota: nil))
    XCTAssertEqual(
      PlaybookGuardText.runNowConfirm(account: nil, model: "opsu", timeLimitMinutes: 30, quota: nil, known: known),
      "This Mac has no account this playbook can use.", "nothing can run, so no model line")
  }

  // MARK: R20 — approving keeps a pause

  /// ⟲ R20: a Needs review that replaced a pause goes back to that pause on approval, with the new
  /// spend lines approved. Approving clears only the review: the watermark and the failure count stay
  /// for Resume to set.
  func testApprovingKeepsThePauseItReplaced() {
    for reason in [PauseReason.byOwner, .failures, .fenceBreach, .modelNotFound] {
      let paused = PlaybookRecord(mode: .paused(reason), approvedSpendHash: "abc", watermark: t0, failuresInARow: 2)
      let review = paused.scanned(.valid(spendLinesHash: "xyz"), now: t1)
      let approved = review.approving(now: t1, spendHash: "xyz", unresolvedSpendHash: "xyz-written")

      XCTAssertEqual(approved.mode, .paused(reason), "\(reason)")
      XCTAssertEqual(approved.approvedSpendHash, "xyz")
      XCTAssertEqual(approved.approvedUnresolvedSpendHash, "xyz-written")
      XCTAssertEqual(approved.watermark, t0)
      XCTAssertEqual(approved.failuresInARow, 2)
      XCTAssertNil(approved.pausedBeforeReview)
      XCTAssertEqual(approved.scanned(.valid(spendLinesHash: "xyz"), now: t1), approved, "approved: no new review")
      XCTAssertEqual(approved.resuming(now: t1).mode, .on, "Resume still turns it on")
    }
  }

  /// ⟲ R20: one that was On stays On after approval, as before: watermark now, failures cleared.
  func testApprovingAPlaybookThatWasOnTurnsItBackOn() {
    let on = PlaybookRecord(mode: .on, approvedSpendHash: "abc", watermark: t0, failuresInARow: 1)
    let approved = on.scanned(.valid(spendLinesHash: "xyz"), now: t1).approving(now: t1, spendHash: "xyz")
    XCTAssertEqual(approved, PlaybookRecord(mode: .on, approvedSpendHash: "xyz", watermark: t1))
  }

  /// ⟲ Review LOW-3: an approve that keeps a pause never reads as if it will run on its schedule now.
  func testAnApproveThatKeepsAPauseSaysOnceResumed() throws {
    let typo = try playbook()
    let paused = PlaybookRecord(mode: .needsReview, approvedSpendHash: "abc", pausedBeforeReview: .byOwner)
    let wasOn = PlaybookRecord(mode: .needsReview, approvedSpendHash: "abc")
    let keeps = PlaybookGuardText.scheduleConfirm(for: typo, record: paused, isUsageOn: true, known: known)
    XCTAssertTrue(keeps.contains("Once resumed, it runs every Monday at 08:00, only while Corc is open."), keeps)
    XCTAssertFalse(keeps.contains(" Runs every"), keeps)
    let turnsOn = PlaybookGuardText.scheduleConfirm(for: typo, record: wasOn, isUsageOn: true, known: known)
    XCTAssertTrue(turnsOn.contains("Runs every Monday at 08:00"), turnsOn)
    XCTAssertFalse(turnsOn.contains("Once resumed"), turnsOn)
    XCTAssertEqual(PlaybookGuardText.turnOnLine(for: .manual, onceResumed: true), "Runs only when you choose Run Now.")
  }

  /// ⟲ R20: Approve's words follow what it does — the kept pause, the button, the help.
  func testApprovesWordsSayItKeepsThePause() {
    let paused = PlaybookRecord(mode: .needsReview, approvedSpendHash: "abc", pausedBeforeReview: .modelNotFound)
    let wasOn = PlaybookRecord(mode: .needsReview, approvedSpendHash: "abc")

    XCTAssertEqual(
      PlaybookGuardText.keptPauseLine(.modelNotFound),
      "Corc had paused it because its model was not found. Approving keeps it paused.")
    XCTAssertEqual(PlaybookGuardText.approveConfirmTitle(for: paused), "Approve")
    XCTAssertEqual(PlaybookGuardText.approveConfirmTitle(for: wasOn), "Approve and Turn On")
    XCTAssertEqual(
      PlaybookGuardText.approveHelp(for: paused),
      "Accept the changed schedule, account, model or time limit. It stays paused until you resume it.")
    XCTAssertEqual(
      PlaybookGuardText.approveHelp(for: wasOn), "Accept the changed schedule, account, model or time limit and turn it back on")
  }
}
