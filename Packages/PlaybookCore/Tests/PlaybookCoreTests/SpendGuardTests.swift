import PlaybookCore
import SessionAllocation
import XCTest

/// Plan §3.8–§3.9, D8, D12, A9 — PB1 issue 6. Scheduled runs skip when usage is off or not fresh,
/// past a limit, or past the daily caps; Run Now always runs a valid playbook.
final class SpendGuardTests: XCTestCase {
  private let thisMac: [Subscription] = [.claudePersonal, .codexPersonal]

  private func playbook(
    _ extra: String = "", provider: String = "claude", id: String = "security"
  ) -> PlaybookDefinition {
    try! PlaybookParser.parse(
      id: id, text: "---\nrole: Reviewer\nschedule: daily 08:00\nprovider: \(provider)\n\(extra)---\nJob.\n")
  }

  private func quota(
    _ account: Subscription, fiveHour: Double? = 0.1, weekly: Double? = 0.1, perModel: [String: Double] = [:],
    freshness: QuotaFreshness = .exact
  ) -> (Subscription, LaunchQuota) {
    let facts = QuotaFacts(
      subscription: account, fiveHourFraction: fiveHour ?? 0, weeklyFraction: weekly ?? 0,
      perModelFraction: perModel, freshness: freshness)
    return (account, LaunchQuota(facts: facts, hasFiveHourWindow: fiveHour != nil, hasWeeklyWindow: weekly != nil))
  }

  /// On, with the given playbook's spend lines approved.
  private func on(_ playbook: PlaybookDefinition? = nil) -> PlaybookRecord {
    PlaybookRecord.discovered.turningOn(
      now: Date(timeIntervalSince1970: 0), spendHash: (playbook ?? self.playbook()).spendLinesHash)
  }

  private var on: PlaybookRecord { on() }

  private func decide(
    _ trigger: RunTrigger = .scheduled, playbook: PlaybookDefinition? = nil, scan: PlaybookScan? = nil,
    record: PlaybookRecord? = nil, isPauseAll: Bool = false, isUsageOn: Bool = true, accounts: [Subscription]? = nil,
    usage quotas: [(Subscription, LaunchQuota)]? = nil, today: Int = 0, playbookToday: Int = 0,
    isCodexAllowed: Bool = PlaybookTunables.isCodexAllowed, confirmed: String? = nil
  ) -> GuardDecision {
    let definition = playbook ?? self.playbook()
    return SpendGuard.decide(
      SpendGuardInput(
        trigger: trigger, playbook: definition,
        scan: scan ?? .valid(spendLinesHash: definition.spendLinesHash), record: record ?? on(definition),
        isPauseAll: isPauseAll, isUsageOn: isUsageOn, accounts: accounts ?? thisMac,
        quotas: Dictionary(uniqueKeysWithValues: quotas ?? [quota(.claudePersonal)]), scheduledRunsToday: today,
        playbookScheduledRunsToday: playbookToday, isCodexAllowed: isCodexAllowed, confirmedSpendLinesHash: confirmed))
  }

  // MARK: Runs

  func testAFreshAccountUnderEveryLimitRunsTheAuditDefaultModel() {
    XCTAssertEqual(decide(), .run(account: .claudePersonal, model: "opus"))
  }

  // MARK: Usage (D8, fail closed)

  /// ⟲ Usage off → a scheduled run skips; Run Now still runs.
  func testUsageOffSkipsAScheduledRunButNotRunNow() {
    XCTAssertEqual(decide(isUsageOn: false), .skip(.usageOff))
    XCTAssertEqual(decide(.runNow, isUsageOn: false, usage: []), .run(account: .claudePersonal, model: "opus"))
  }

  /// ⟲ Stale or unknown usage is no number: skip.
  func testUsageThatIsNotFreshSkips() {
    for freshness in [QuotaFreshness.stale, .unknown] {
      XCTAssertEqual(
        decide(usage: [quota(.claudePersonal, freshness: freshness)]), .skip(.usageNotFresh(.claudePersonal)), "\(freshness)")
    }
    XCTAssertEqual(decide(usage: []), .skip(.usageNotFresh(.claudePersonal)), "no reading")
    XCTAssertEqual(decide(usage: [quota(.claudePersonal, weekly: nil)]), .skip(.usageNotFresh(.claudePersonal)), "no weekly")
  }

  func testANonFiniteModelBucketFailsClosed() {
    XCTAssertEqual(
      decide(usage: [quota(.claudePersonal, perModel: ["opus": .nan])]), .skip(.usageNotFresh(.claudePersonal)))
  }

  /// ⟲ Skip at 50 % of the 5-hour window.
  func testTheFiveHourLimit() {
    XCTAssertEqual(decide(usage: [quota(.claudePersonal, fiveHour: 0.49)]), .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(
      decide(usage: [quota(.claudePersonal, fiveHour: 0.5)]), .skip(.overLimit(.claudePersonal, .fiveHour, percent: 50)))
    XCTAssertEqual(
      SkipReason.overLimit(.claudePersonal, .fiveHour, percent: 62).description,
      "Claude Personal is at 62% of its 5-hour window (limit 50%).")
  }

  /// A plan with no 5-hour window (Codex Pro) is judged on its weekly window alone.
  func testAPlanWithoutAFiveHourWindowIsJudgedOnItsWeeklyWindow() {
    XCTAssertEqual(
      decide(usage: [quota(.claudePersonal, fiveHour: nil, weekly: 0.2)]), .run(account: .claudePersonal, model: "opus"))
  }

  /// ⟲ Skip at 80 % weekly.
  func testTheWeeklyLimit() {
    XCTAssertEqual(decide(usage: [quota(.claudePersonal, weekly: 0.79)]), .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(
      decide(usage: [quota(.claudePersonal, weekly: 0.8)]), .skip(.overLimit(.claudePersonal, .weekly, percent: 80)))
  }

  /// ⟲ A9: the model's bucket is found with LaunchAdvisor's matcher. `ClaudeUsageParser` keys the
  /// `seven_day_opus` limit as "opus"; an `opus` or `claude-opus-5-5` playbook must see it, where an
  /// exact-key lookup would fail open.
  func testTheModelBucketIsFoundByTheLaunchAdvisorMatcher() {
    let full = [quota(.claudePersonal, perModel: ["opus": 0.85, "sonnet": 0.1])]
    for model in ["opus", "claude-opus-5-5"] {
      XCTAssertEqual(
        decide(playbook: playbook("model: \(model)\n"), usage: full),
        .skip(.overLimit(.claudePersonal, .modelBucket("opus"), percent: 85)), model)
    }
    XCTAssertEqual(
      decide(playbook: playbook("model: opus\n"), usage: [quota(.claudePersonal, perModel: ["opus": 0.79])]),
      .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(
      decide(playbook: playbook("model: sonnet\n"), usage: full), .run(account: .claudePersonal, model: "sonnet"),
      "another model's bucket")
    // The audit default is Opus (Chase 2026-10-01), so a `model: default` playbook is held to the opus bucket.
    XCTAssertEqual(decide(usage: full), .skip(.overLimit(.claudePersonal, .modelBucket("opus"), percent: 85)))
  }

  // MARK: Every trigger

  /// ⟲ D12: Codex playbooks stay off, Run Now included.
  func testCodexPlaybooksAreOffForEveryTrigger() {
    let codex = playbook(provider: "codex")
    let quotas = [quota(.codexPersonal)]

    XCTAssertEqual(decide(playbook: codex, usage: quotas), .skip(.codexOff))
    XCTAssertEqual(decide(.runNow, playbook: codex, usage: quotas), .skip(.codexOff))
    XCTAssertEqual(
      decide(playbook: codex, usage: quotas, isCodexAllowed: true), .run(account: .codexPersonal, model: "gpt-6-sol"))
  }

  /// ⟲ An Invalid or Missing playbook never runs, not even with Run Now — even when a last valid copy
  /// of its definition is still at hand.
  func testInvalidAndMissingNeverRun() {
    for trigger in [RunTrigger.scheduled, .runNow] {
      XCTAssertEqual(decide(trigger, scan: .invalid), .skip(.invalid))
      XCTAssertEqual(decide(trigger, scan: .missing), .skip(.missing))
      XCTAssertEqual(decide(trigger, record: on.scanned(.missing, now: Date())), .skip(.missing))
    }
  }

  func testAPlaybookAlreadyRunningIsNotStartedTwice() {
    let running = on.startingRun(id: "r1", trigger: .runNow, dayKey: "2026-10-05")

    XCTAssertEqual(decide(record: running), .skip(.alreadyRunning))
    XCTAssertEqual(decide(.runNow, record: running), .skip(.alreadyRunning))
  }

  // MARK: Scheduled only

  /// ⟲ Run Now ignores every usage limit, Pause All, the mode and the daily caps.
  func testRunNowBypassesTheLimits() {
    let decision = decide(
      .runNow, record: .discovered, isPauseAll: true, usage: [quota(.claudePersonal, fiveHour: 0.99, weekly: 0.99)],
      today: 9, playbookToday: 9)

    XCTAssertEqual(decision, .run(account: .claudePersonal, model: "opus"))
  }

  /// ⟲ Review L4: Run Now runs only the spend lines its confirm showed. The run re-reads the file at
  /// start; an edit since the confirm (`model:`, `time-limit:` …) refuses with no spend.
  func testRunNowRefusesSpendLinesItsConfirmDidNotShow() {
    let shown = playbook()
    let edited = playbook("model: sonnet\n")

    XCTAssertEqual(
      decide(.runNow, playbook: shown, confirmed: shown.spendLinesHash), .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(decide(.runNow, playbook: edited, confirmed: shown.spendLinesHash), .skip(.changedSinceConfirmed))
    XCTAssertEqual(decide(.runNow, playbook: edited), .run(account: .claudePersonal, model: "sonnet"), "nothing confirmed")
    XCTAssertEqual(
      SkipReason.changedSinceConfirmed.description,
      "Its schedule, provider, account, model or time limit changed after you confirmed Run Now, so it did not run. "
        + "Choose Run Now again to see what it would use.")
  }

  func testPauseAllSkipsScheduledRuns() {
    XCTAssertEqual(decide(isPauseAll: true), .skip(.pausedAll))
  }

  /// ⟲ Only an On playbook runs on a schedule: a new one (Off), a paused one, one that needs review.
  func testOnlyAnOnPlaybookRunsOnItsSchedule() {
    for record in [PlaybookRecord.discovered, on.pausing(), PlaybookRecord(mode: .needsReview)] {
      XCTAssertEqual(decide(record: record), .skip(.notOn), "\(record.mode)")
    }
  }

  /// ⟲ D9, §3.1: a scheduled run uses only the spend lines Chase approved. An edit the 15-minute scan
  /// has not flagged yet (`model: opus`, `time-limit: 120m`) skips; Run Now still runs it.
  func testAScheduledRunNeedsTheApprovedSpendLines() {
    let edited = playbook("model: opus\ntime-limit: 120m\n")
    let approvedEarlier = on(playbook())

    XCTAssertEqual(decide(playbook: edited, record: approvedEarlier), .skip(.spendLinesChanged))
    XCTAssertEqual(
      decide(.runNow, playbook: edited, record: approvedEarlier), .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(decide(playbook: edited, record: on(edited)), .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(
      decide(scan: .valid(spendLinesHash: "another read of the file")), .skip(.spendLinesChanged),
      "a scan and a definition that disagree fail closed")
  }

  /// ⟲ At most 4 scheduled runs a day in total and 1 per playbook.
  func testTheDailyCaps() {
    XCTAssertEqual(decide(today: 3), .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(decide(today: 4), .skip(.dailyLimit))
    XCTAssertEqual(decide(today: 1, playbookToday: 1), .skip(.playbookDailyLimit))
  }

  // MARK: Account choice (§3.8)

  func testAutoPicksTheAccountWithTheMostFiveHourRoom() {
    let both: [Subscription] = [.claudePersonal, .claudeWork]

    XCTAssertEqual(
      decide(accounts: both, usage: [quota(.claudePersonal, fiveHour: 0.4), quota(.claudeWork, fiveHour: 0.1)]),
      .run(account: .claudeWork, model: "opus"))
    XCTAssertEqual(
      decide(accounts: both, usage: [quota(.claudePersonal, fiveHour: 0.2), quota(.claudeWork, fiveHour: 0.2)]),
      .run(account: .claudePersonal, model: "opus"), "personal first on a tie")
  }

  /// An account past a limit is passed over for one that is not.
  func testAutoPassesOverAnAccountPastALimit() {
    let both: [Subscription] = [.claudePersonal, .claudeWork]

    XCTAssertEqual(
      decide(accounts: both, usage: [quota(.claudePersonal, weekly: 0.9), quota(.claudeWork, fiveHour: 0.3)]),
      .run(account: .claudeWork, model: "opus"))
  }

  func testANamedAccountIsTheOnlyCandidate() {
    let both: [Subscription] = [.claudePersonal, .claudeWork]
    let work = playbook("account: work\n")

    XCTAssertEqual(
      decide(playbook: work, accounts: both, usage: [quota(.claudePersonal), quota(.claudeWork, fiveHour: 0.6)]),
      .skip(.overLimit(.claudeWork, .fiveHour, percent: 60)))
    XCTAssertEqual(decide(playbook: work), .skip(.noAccount), "this Mac has no work account")
  }

  func testRunNowWithoutUsagePicksTheNamedOrPersonalAccount() {
    let both: [Subscription] = [.claudeWork, .claudePersonal]

    XCTAssertEqual(decide(.runNow, accounts: both, usage: []), .run(account: .claudePersonal, model: "opus"))
    XCTAssertEqual(
      decide(.runNow, playbook: playbook("account: work\n"), accounts: both, usage: []),
      .run(account: .claudeWork, model: "opus"))
    XCTAssertEqual(
      decide(.runNow, accounts: both, usage: [quota(.claudePersonal, fiveHour: 0.9), quota(.claudeWork, fiveHour: 0.1)]),
      .run(account: .claudeWork, model: "opus"), "with facts, the same pick as a scheduled run")
  }

  // MARK: Mid-run stop (A9)

  /// ⟲ A scheduled run stops when its account's 5-hour window reaches 80 %; Run Now never does. A
  /// stale reading at the line stops it too: the last known number is already that high.
  func testTheMidRunStop() {
    let (_, at79) = quota(.claudePersonal, fiveHour: 0.79)
    let (_, at80) = quota(.claudePersonal, fiveHour: 0.8)
    let (_, staleHigh) = quota(.claudePersonal, fiveHour: 0.95, freshness: .stale)
    let (_, staleLow) = quota(.claudePersonal, fiveHour: 0.3, freshness: .stale)
    let (_, unknown) = quota(.claudePersonal, fiveHour: 0, freshness: .unknown)

    XCTAssertFalse(SpendGuard.shouldStopMidRun(trigger: .scheduled, quota: at79))
    XCTAssertTrue(SpendGuard.shouldStopMidRun(trigger: .scheduled, quota: at80))
    XCTAssertFalse(SpendGuard.shouldStopMidRun(trigger: .runNow, quota: at80))
    XCTAssertTrue(SpendGuard.shouldStopMidRun(trigger: .scheduled, quota: staleHigh))
    XCTAssertFalse(SpendGuard.shouldStopMidRun(trigger: .scheduled, quota: staleLow))
    XCTAssertFalse(SpendGuard.shouldStopMidRun(trigger: .scheduled, quota: unknown), "no number to judge")
    XCTAssertFalse(SpendGuard.shouldStopMidRun(trigger: .scheduled, quota: nil))
  }
}
