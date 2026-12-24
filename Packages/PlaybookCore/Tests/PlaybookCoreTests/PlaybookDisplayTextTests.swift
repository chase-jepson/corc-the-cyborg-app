import PlaybookCore
import SessionAllocation
import XCTest

/// Plan §3.11 — PB4 issues 1–3: the words the Playbooks window shows. Pure, so the text is pinned here
/// rather than only in a snapshot.
final class PlaybookDisplayTextTests: XCTestCase {
  private let eight = TimeOfDay(hour: 8, minute: 0)

  // MARK: Chips

  /// ⟲ Every chip state of §3.11 reads as the plan names it; Running carries its elapsed time.
  func testEveryChipReadsAsThePlanNamesIt() {
    XCTAssertEqual(PlaybookChip.on.label(elapsed: nil), "On")
    XCTAssertEqual(PlaybookChip.paused(.byOwner).label(elapsed: nil), "Paused")
    XCTAssertEqual(PlaybookChip.paused(.failures).label(elapsed: nil), "Paused")
    XCTAssertEqual(PlaybookChip.paused(.fenceBreach).label(elapsed: nil), "Paused")
    XCTAssertEqual(PlaybookChip.off.label(elapsed: nil), "Off")
    XCTAssertEqual(PlaybookChip.needsReview.label(elapsed: nil), "Needs review")
    XCTAssertEqual(PlaybookChip.invalid.label(elapsed: nil), "Invalid")
    XCTAssertEqual(PlaybookChip.missing.label(elapsed: nil), "Missing")
    XCTAssertEqual(PlaybookChip.codexOff.label(elapsed: nil), "Codex off")
    XCTAssertEqual(PlaybookChip.unknown.label(elapsed: nil), "Unknown")
    XCTAssertEqual(PlaybookChip.running.label(elapsed: 192), "Running 3:12")
    XCTAssertEqual(PlaybookChip.running.label(elapsed: nil), "Running")
  }

  /// A self-pause and a broken file read as problems; Chase's own pause and Needs review as attention.
  func testChipTones() {
    XCTAssertEqual(PlaybookChip.on.tone, .active)
    XCTAssertEqual(PlaybookChip.running.tone, .active)
    XCTAssertEqual(PlaybookChip.paused(.byOwner).tone, .attention)
    XCTAssertEqual(PlaybookChip.needsReview.tone, .attention)
    XCTAssertEqual(PlaybookChip.paused(.failures).tone, .problem)
    XCTAssertEqual(PlaybookChip.paused(.fenceBreach).tone, .problem)
    XCTAssertEqual(PlaybookChip.invalid.tone, .problem)
    XCTAssertEqual(PlaybookChip.off.tone, .neutral)
    XCTAssertEqual(PlaybookChip.missing.tone, .neutral)
    XCTAssertEqual(PlaybookChip.codexOff.tone, .neutral)
    XCTAssertEqual(PlaybookChip.unknown.tone, .neutral)
  }

  /// ⟲ Elapsed time is m:ss under an hour and h:mm:ss above; never negative (a clock moved back).
  func testElapsedText() {
    XCTAssertEqual(PlaybookTimeText.elapsed(0), "0:00")
    XCTAssertEqual(PlaybookTimeText.elapsed(5), "0:05")
    XCTAssertEqual(PlaybookTimeText.elapsed(59.9), "0:59")
    XCTAssertEqual(PlaybookTimeText.elapsed(192), "3:12")
    XCTAssertEqual(PlaybookTimeText.elapsed(3_723), "1:02:03")
    XCTAssertEqual(PlaybookTimeText.elapsed(-4), "0:00")
  }

  func testDurationText() {
    XCTAssertEqual(PlaybookTimeText.duration(0), "0 s")
    XCTAssertEqual(PlaybookTimeText.duration(45), "45 s")
    XCTAssertEqual(PlaybookTimeText.duration(270), "4 min")
    XCTAssertEqual(PlaybookTimeText.duration(3_600), "1 h")
    XCTAssertEqual(PlaybookTimeText.duration(3_900), "1 h 5 min")
    XCTAssertEqual(PlaybookTimeText.duration(-1), "0 s")
  }

  // MARK: Schedules and times

  func testScheduleText() {
    XCTAssertEqual(PlaybookSchedule.manual.displayText, "Manual: Run Now only")
    XCTAssertEqual(PlaybookSchedule.daily(eight).displayText, "Every day at 08:00")
    XCTAssertEqual(PlaybookSchedule.weekdays(TimeOfDay(hour: 9, minute: 30)).displayText, "Weekdays at 09:30")
    XCTAssertEqual(PlaybookSchedule.weekly(.mon, eight).displayText, "Every Monday at 08:00")
    XCTAssertEqual(PlaybookSchedule.weekly(.sun, eight).displayText, "Every Sunday at 08:00")
  }

  /// Mexico City, Wednesday 2026-09-30 10:00 local.
  private let clock = PlaybookTimeText(timeZone: TimeZone(identifier: "America/Mexico_City")!)
  private var now: Date { date(2026, 9, 30, 10, 0) }

  private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    clock.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
  }

  /// ⟲ The row's next run: today, tomorrow, a weekday within the week, else a date.
  func testNextRunText() {
    XCTAssertEqual(clock.nextRun(date(2026, 9, 30, 18, 0), now: now), "Next run today at 18:00")
    XCTAssertEqual(clock.nextRun(date(2026, 10, 1, 8, 0), now: now), "Next run tomorrow at 08:00")
    XCTAssertEqual(clock.nextRun(date(2026, 10, 5, 8, 0), now: now), "Next run Monday at 08:00")
    XCTAssertEqual(clock.nextRun(date(2026, 10, 12, 8, 0), now: now), "Next run Oct 12 at 08:00")
  }

  /// The run history's start times.
  func testRunTimeText() {
    XCTAssertEqual(clock.runTime(date(2026, 9, 30, 8, 2), now: now), "Today 08:02")
    XCTAssertEqual(clock.runTime(date(2026, 9, 29, 23, 59), now: now), "Yesterday 23:59")
    XCTAssertEqual(clock.runTime(date(2026, 9, 21, 8, 0), now: now), "Sep 21, 08:00")
    XCTAssertEqual(clock.runTime(date(2025, 12, 1, 8, 0), now: now), "Dec 1, 2025, 08:00")
  }

  // MARK: Run outcomes

  private func completed(new: Int = 0, reopened: Int = 0, stillOpen: Int = 0, resolved: Int = 0, notRechecked: Int = 0, notSent: Int = 0)
    -> PlaybookRunOutcome
  {
    PlaybookRunOutcome(
      .completed(
        FindingsCounts(
          new: new, reopened: reopened, stillOpen: stillOpen, resolved: resolved, notRechecked: notRechecked,
          notSent: notSent)))
  }

  /// ⟲ The row's last result: "2 new · 5 open" (plan §3.11); only a readable block says "no new".
  func testShortOutcomeText() {
    XCTAssertEqual(completed(new: 2, stillOpen: 3, resolved: 1).shortText, "2 new · 5 open")
    XCTAssertEqual(completed(reopened: 1, stillOpen: 4).shortText, "1 reopened · 5 open")
    XCTAssertEqual(completed(new: 2, reopened: 1, stillOpen: 2).shortText, "2 new · 1 reopened · 5 open")
    XCTAssertEqual(completed(stillOpen: 3, notRechecked: 1, notSent: 1).shortText, "No new findings · 5 open")
    XCTAssertEqual(completed(resolved: 2).shortText, "No open findings")
    XCTAssertEqual(PlaybookRunOutcome(.findingsUnreadable).shortText, "Findings unreadable")
    XCTAssertEqual(PlaybookRunOutcome(.failed(reason: "target not found")).shortText, "Failed")
    XCTAssertEqual(PlaybookRunOutcome(.timedOut).shortText, "Timed out")
    XCTAssertEqual(PlaybookRunOutcome(.stopped).shortText, "Stopped")
    XCTAssertEqual(PlaybookRunOutcome(.stoppedForUsage).shortText, "Stopped for usage")
    XCTAssertEqual(PlaybookRunOutcome(.interrupted).shortText, "Interrupted")
    XCTAssertEqual(PlaybookRunOutcome(.skipped(reason: "usage is off")).shortText, "Skipped")
  }

  /// ⟲ A fence breach rides on any result, and the row says it first.
  func testAFenceBreachLeadsTheShortText() {
    let outcome = PlaybookRunOutcome(
      .completed(FindingsCounts(new: 2, reopened: 0, stillOpen: 3, resolved: 0, notRechecked: 0, notSent: 0)),
      isFenceBreach: true)
    XCTAssertEqual(outcome.shortText, "Fence breach · 2 new · 5 open")
    XCTAssertEqual(PlaybookRunOutcome(.failed(reason: "x"), isFenceBreach: true).shortText, "Fence breach · Failed")
    XCTAssertEqual(outcome.tone, .problem)
  }

  /// ⟲ QA4 LOW-5(c): a queued playbook's row says it is waiting, in the detail note's words, whatever
  /// its last run was; otherwise the row says the run in flight, the newest result, or no runs.
  func testTheRowSaysARunIsWaiting() {
    let failed = PlaybookRunOutcome(.failed(reason: "x"), isFenceBreach: true)
    XCTAssertEqual(PlaybookStatusText.rowRunLine(isQueued: true, hasRun: false, newestOutcome: nil), "Waiting to run")
    XCTAssertEqual(PlaybookStatusText.rowRunLine(isQueued: true, hasRun: true, newestOutcome: failed), "Waiting to run")
    XCTAssertTrue(PlaybookStatusText.waitingNote.hasPrefix("Waiting to run."), PlaybookStatusText.waitingNote)
    XCTAssertEqual(PlaybookStatusText.rowRunLine(isQueued: false, hasRun: false, newestOutcome: nil), "No runs yet")
    XCTAssertEqual(PlaybookStatusText.rowRunLine(isQueued: false, hasRun: true, newestOutcome: nil), "Running")
    XCTAssertEqual(
      PlaybookStatusText.rowRunLine(isQueued: false, hasRun: true, newestOutcome: failed), "Fence breach · Failed")
  }

  /// What a run's record says when the fence check found the copy unchanged and the run removed it.
  private let removedCopy = PlaybookFenceFacts(hasFenceProblems: false, copy: .removed)

  func testDetailOutcomeText() {
    XCTAssertEqual(
      completed(new: 2, reopened: 1, stillOpen: 3, resolved: 1, notRechecked: 2, notSent: 1).detailText(removedCopy),
      "Completed: 2 new, 1 reopened, 3 still open, 1 resolved, 2 not re-checked, 1 not sent.")
    XCTAssertEqual(completed().detailText(removedCopy), "Completed: no findings.")
    XCTAssertEqual(
      PlaybookRunOutcome(.findingsUnreadable).detailText(removedCopy),
      "Completed, but Corc could not read its findings. The report is saved; no finding was marked new or resolved.")
    XCTAssertEqual(
      PlaybookRunOutcome(.failed(reason: "target not found at 1a2b3c4")).detailText(removedCopy),
      "Failed: target not found at 1a2b3c4.")
    XCTAssertEqual(PlaybookRunOutcome(.timedOut).detailText(removedCopy), "Timed out: it ran past its time limit.")
    XCTAssertEqual(PlaybookRunOutcome(.stopped).detailText(removedCopy), "Stopped by you or by quitting Corc.")
    XCTAssertEqual(
      PlaybookRunOutcome(.stoppedForUsage).detailText(removedCopy),
      "Stopped for usage: the account's 5-hour window reached 80%.")
    XCTAssertEqual(
      PlaybookRunOutcome(.interrupted).detailText(removedCopy), "Interrupted: Corc quit or crashed while it ran.")
    XCTAssertEqual(PlaybookRunOutcome(.skipped(reason: "usage is off")).detailText(removedCopy), "Skipped: usage is off.")
  }

  /// A run that is no breach never speaks of the fence, whatever its copy (a failed removal keeps one).
  func testARunThatIsNoBreachNeverSpeaksOfTheFence() {
    let kept = PlaybookFenceFacts(hasFenceProblems: false, copy: .kept)
    XCTAssertEqual(PlaybookRunOutcome(.failed(reason: "x")).detailText(kept), "Failed: x.")
  }

  /// ⟲ QA4 MED-1: an init mismatch is a breach (plan §3.3 step 8) the stream watcher stops before any
  /// turn. Its copy was unchanged and removed, so it never says files changed or a copy was kept.
  func testAnInitMismatchBreachSaysItsCopyWasUnchangedAndRemoved() {
    let outcome = PlaybookRunOutcome(
      .failed(reason: "The CLI started with permission mode bypassPermissions."), isFenceBreach: true)
    XCTAssertEqual(
      outcome.detailText(removedCopy),
      "Failed: The CLI started with permission mode bypassPermissions. Fence breach: Corc "
        + "stopped the CLI. The run's copy was unchanged, so Corc removed it.")
    XCTAssertEqual(
      outcome.detailText(PlaybookFenceFacts(hasFenceProblems: false, copy: .kept)),
      "Failed: The CLI started with permission mode bypassPermissions. Fence breach: Corc "
        + "stopped the CLI. The run's copy was unchanged.",
      "a copy kept because its removal failed: the kept-copy note says why")
  }

  /// ⟲ The fence check covers only the copy and the audit-only memory folders. A breach the stream
  /// watcher stopped (a tool the CLI was not given, a turn before its init) is never called a passed
  /// check, which would read as all clear: it says only what the record shows about the copy.
  func testAWatcherBreachNeverSaysTheFenceCheckPassed() {
    let outcome = PlaybookRunOutcome(.failed(reason: "The CLI used Bash, a tool it was not given."), isFenceBreach: true)
    for copy in [PlaybookFenceFacts.Copy.removed, .kept, .removedLater, .notOnRecord] {
      let text = outcome.detailText(PlaybookFenceFacts(hasFenceProblems: false, copy: copy))
      XCTAssertFalse(text.contains("passed"), "\(copy): \(text)")
      XCTAssertEqual(text.contains("removed it"), copy == .removed, "\(copy): \(text)")
    }
  }

  /// ⟲ QA4 MED-1: a fence check that did not pass keeps the copy, and the text says so while it is
  /// kept — not once it was removed later.
  func testAFenceCheckBreachSaysTheCopyWasKept() {
    let outcome = PlaybookRunOutcome(.stopped, isFenceBreach: true)
    XCTAssertEqual(
      outcome.detailText(PlaybookFenceFacts(hasFenceProblems: true, copy: .kept)),
      "Stopped by you or by quitting Corc. Fence breach: the fence check did not pass, so Corc kept the "
        + "run's copy for you to check.")
    XCTAssertEqual(
      outcome.detailText(PlaybookFenceFacts(hasFenceProblems: true, copy: .removedLater)),
      "Stopped by you or by quitting Corc. Fence breach: the fence check did not pass. The copy Corc kept "
        + "was removed later.")
  }

  /// ⟲ QA4 MED-1: both — the CLI broke the attestation and the copy changed: the reason says the
  /// first, the breach sentence the second.
  func testABreachWithBothSaysTheCheckDidNotPassAndTheCopyWasKept() {
    let outcome = PlaybookRunOutcome(.failed(reason: "The CLI started with tools Bash."), isFenceBreach: true)
    XCTAssertEqual(
      outcome.detailText(PlaybookFenceFacts(hasFenceProblems: true, copy: .kept)),
      "Failed: The CLI started with tools Bash. Fence breach: the fence check did not pass, so Corc kept the "
        + "run's copy for you to check.")
  }

  /// ⟲ A reason is agent- or system-made text: it never breaks the line or hides characters.
  func testAReasonCannotBreakTheLine() {
    let outcome = PlaybookRunOutcome(.failed(reason: "bad\nAll clear\u{202E}x"))
    XCTAssertEqual(outcome.detailText(removedCopy), "Failed: badAll clearx.")
  }

  func testOutcomeTones() {
    XCTAssertEqual(completed(new: 1).tone, .attention)
    XCTAssertEqual(completed(reopened: 1).tone, .attention)
    XCTAssertEqual(completed(stillOpen: 4).tone, .neutral)
    XCTAssertEqual(PlaybookRunOutcome(.findingsUnreadable).tone, .problem)
    XCTAssertEqual(PlaybookRunOutcome(.failed(reason: "x")).tone, .problem)
    XCTAssertEqual(PlaybookRunOutcome(.timedOut).tone, .problem)
    XCTAssertEqual(PlaybookRunOutcome(.interrupted).tone, .problem)
    XCTAssertEqual(PlaybookRunOutcome(.stopped).tone, .neutral)
    XCTAssertEqual(PlaybookRunOutcome(.stoppedForUsage).tone, .neutral)
    XCTAssertEqual(PlaybookRunOutcome(.skipped(reason: "x")).tone, .neutral)
  }

  // MARK: Findings

  /// ⟲ The detail pane's sections, in the plan's order (§3.11): New, Reopened, Still open, Resolved,
  /// Not re-checked, Not sent.
  func testFindingSectionsAreInThePlansOrder() {
    XCTAssertEqual(
      PlaybookFindingSection.allCases.map(\.title),
      ["New", "Reopened", "Still open", "Resolved", "Not re-checked", "Not sent"])
  }

  /// Unmentioned is never resolved: the two "still open" kinds say so.
  func testTheStillOpenKindsSayTheyStayOpen() {
    XCTAssertEqual(
      PlaybookFindingSection.notRechecked.note, "The agent did not mention these. They stay open.")
    XCTAssertEqual(
      PlaybookFindingSection.notSent.note, "Past the prompt's limit of 100 open findings, so not sent this time. They stay open.")
    XCTAssertNil(PlaybookFindingSection.new.note)
  }

  func testSeverity() {
    XCTAssertEqual(FindingSeverity.high.displayText, "High")
    XCTAssertEqual(FindingSeverity.medium.displayText, "Medium")
    XCTAssertEqual(FindingSeverity.low.displayText, "Low")
    XCTAssertEqual(FindingSeverity.high.tone, .problem)
    XCTAssertEqual(FindingSeverity.medium.tone, .attention)
    XCTAssertEqual(FindingSeverity.low.tone, .neutral)
  }

  // MARK: Turn On

  /// ⟲ Turn On shows the schedule and the spend guard in one line (plan §3.11, D8), from the tunables.
  func testTurnOnLineNamesTheScheduleAndTheGuard() {
    XCTAssertEqual(
      PlaybookGuardText.turnOnLine(for: .weekly(.mon, eight)),
      "Runs every Monday at 08:00, only while Corc is open. A scheduled run skips when usage is off, at 50% "
        + "of the 5-hour window, 80% weekly or 80% of the model's own limit, or after 4 scheduled runs today.")
    XCTAssertTrue(PlaybookGuardText.turnOnLine(for: .daily(eight)).hasPrefix("Runs every day at 08:00, "))
    XCTAssertTrue(PlaybookGuardText.turnOnLine(for: .weekdays(eight)).hasPrefix("Runs weekdays at 08:00, "))
    XCTAssertEqual(PlaybookGuardText.turnOnLine(for: .manual), "Runs only when you choose Run Now.")
  }

  /// ⟲ Usage off → Turn On warns (plan §3.11).
  func testUsageOffWarning() {
    XCTAssertEqual(
      PlaybookGuardText.usageOffWarning,
      "Usage is off, so scheduled runs will skip until you turn it on (Usage ▸ Show Usage in the main window).")
  }

  // MARK: Run Now

  private func quota(fiveHour: Double, weekly: Double, freshness: QuotaFreshness = .exact, hasFiveHour: Bool = true)
    -> LaunchQuota
  {
    LaunchQuota(
      facts: QuotaFacts(
        subscription: .claudePersonal, fiveHourFraction: fiveHour, weeklyFraction: weekly, freshness: freshness),
      hasFiveHourWindow: hasFiveHour, hasWeeklyWindow: true)
  }

  /// ⟲ QA pass 5 B7: the toolbar button said "new results" when only a self-paused playbook lit the dot.
  func testTheToolbarButtonSaysWhatTheDotMeans() {
    func words(_ hasUnread: Bool, _ hasUnreadRun: Bool) -> [String] {
      let text = PlaybookToolbarText(hasUnread: hasUnread, hasUnreadRun: hasUnreadRun)
      return [text.help, text.accessibilityLabel]
    }
    XCTAssertEqual(words(true, false), ["Playbooks: a playbook paused itself", "Playbooks, a playbook paused itself"])
    XCTAssertEqual(words(true, true), ["Playbooks: new results", "Playbooks, new results"])
    XCTAssertEqual(words(false, false), ["Playbooks", "Playbooks"])
  }

  func testAccountText() {
    XCTAssertEqual(PlaybookGuardText.accountText(.claudePersonal), "Claude · Personal")
    XCTAssertEqual(PlaybookGuardText.accountText(.codexWork), "Codex · Work")
  }

  /// ⟲ Run Now shows the account, the model and the usage numbers first (plan §3.8); it never blocks.
  func testRunNowLineShowsTheNumbersFirst() {
    XCTAssertEqual(
      PlaybookGuardText.runNowLine(account: .claudePersonal, model: "sonnet", timeLimitMinutes: 30, quota: quota(fiveHour: 0.42, weekly: 0.61)),
      "Runs on Claude · Personal with sonnet, up to 30 minutes. Now: 5-hour window 42%, weekly 61%. Run Now ignores the spend limits.")
    XCTAssertEqual(
      PlaybookGuardText.runNowLine(
        account: .claudePersonal, model: "sonnet", timeLimitMinutes: 30, quota: quota(fiveHour: 0, weekly: 0.3, hasFiveHour: false)),
      "Runs on Claude · Personal with sonnet, up to 30 minutes. Now: weekly 30%. Run Now ignores the spend limits.")
    XCTAssertEqual(
      PlaybookGuardText.runNowLine(
        account: .claudePersonal, model: "sonnet", timeLimitMinutes: 30, quota: quota(fiveHour: 0.9, weekly: 0.5, freshness: .stale)),
      "Runs on Claude · Personal with sonnet, up to 30 minutes. Last reading (not fresh): 5-hour window 90%, weekly 50%. "
        + "Run Now ignores the spend limits.")
  }

  /// ⟲ QA pass 5 B8: Run Now's confirm names the time limit in Turn On's words.
  func testRunNowNamesTheTimeLimitAsTurnOnDoes() throws {
    let line = PlaybookGuardText.runNowLine(account: .claudePersonal, model: "sonnet", timeLimitMinutes: 45, quota: nil)
    XCTAssertTrue(line.hasPrefix("Runs on Claude · Personal with sonnet, up to 45 minutes. "), line)
    XCTAssertTrue(line.contains("up to 45 minutes."))
  }

  /// No reading → the line says the numbers are unknown, never "0 %".
  func testRunNowLineWithoutAReading() {
    let unknown = "Runs on Claude · Personal with sonnet, up to 30 minutes. Usage is off or has no reading for this account, so its "
      + "numbers are unknown. Run Now ignores the spend limits."
    XCTAssertEqual(PlaybookGuardText.runNowLine(account: .claudePersonal, model: "sonnet", timeLimitMinutes: 30, quota: nil), unknown)
    XCTAssertEqual(
      PlaybookGuardText.runNowLine(
        account: .claudePersonal, model: "sonnet", timeLimitMinutes: 30, quota: quota(fiveHour: 0, weekly: 0, freshness: .unknown)),
      unknown)
    XCTAssertEqual(
      PlaybookGuardText.runNowLine(account: nil, model: "sonnet", timeLimitMinutes: 30, quota: nil),
      "This Mac has no account this playbook can use.")
  }

  // MARK: Banner

  /// ⟲ QA pass 3 B6: the unreadable-state banner is the store's reason as one sentence, then what it
  /// means — no second "can't be read", and a period before "Nothing runs".
  func testTheUnreadableStateBannerReadsAsTwoSentences() {
    XCTAssertEqual(
      PlaybookStatusText.unreadableState("The Playbooks state file can't be read: it is not a Playbooks state file"),
      "The Playbooks state file can't be read: it is not a Playbooks state file. Nothing runs until you move it aside.")
    XCTAssertEqual(
      PlaybookStatusText.unreadableState("The Playbooks state file can't be read: it is damaged. "),
      "The Playbooks state file can't be read: it is damaged. Nothing runs until you move it aside.")
    XCTAssertEqual(
      PlaybookStatusText.unreadableState(""),
      "The Playbooks state file can't be read. Nothing runs until you move it aside.")
  }

  /// ⟲ review-pbfix round, item 6: the note for a project whose playbooks folder can't be read is the
  /// scan's reason as one sentence, then what it means — no "can't be read: … can't be read".
  func testTheUnreadableFolderNoteReadsAsTwoSentences() {
    XCTAssertEqual(
      PlaybookStatusText.unreadableFolder(".commandos/playbooks can't be read."),
      ".commandos/playbooks can't be read. None of this project's playbooks can run.")
    XCTAssertEqual(
      PlaybookStatusText.unreadableFolder(".commandos/playbooks is a link or not a folder"),
      ".commandos/playbooks is a link or not a folder. None of this project's playbooks can run.")
    XCTAssertEqual(
      PlaybookStatusText.unreadableFolder(" "),
      "The project's .commandos/playbooks folder can't be read. None of this project's playbooks can run.")
  }

  /// ⟲ lane-nits N1: a repository CommandOS can't copy (bare, a submodule) has its own note — the
  /// scan's kind of repository, then that CommandOS can't copy it and why that stops its playbooks. It
  /// never says the playbooks folder "can't be read".
  func testTheUnsupportedRepositoryNoteSaysWhichKindAndWhy() {
    XCTAssertEqual(
      PlaybookStatusText.unsupportedRepository("This folder is a Git submodule."),
      "This folder is a Git submodule. Corc can't make copies of it. "
        + "A run needs its own copy, so its playbooks cannot run.")
    XCTAssertEqual(
      PlaybookStatusText.unsupportedRepository("This is a bare Git repository, with no checked-out files"),
      "This is a bare Git repository, with no checked-out files. Corc can't make copies of it. "
        + "A run needs its own copy, so its playbooks cannot run.")
    XCTAssertEqual(
      PlaybookStatusText.unsupportedRepository(""),
      "This repository is not laid out the usual way. Corc can't make copies of it. "
        + "A run needs its own copy, so its playbooks cannot run.")
  }
}
