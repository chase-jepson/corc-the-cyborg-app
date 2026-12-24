import Foundation
import SessionAllocation

/// A usage window the guard judges an account on.
public enum LimitWindow: Equatable, Sendable {
  case fiveHour
  case weekly
  /// The model's own bucket, by the name the reading keys it.
  case modelBucket(String)
}

/// Why a run does not start. For a scheduled run the slot is used up either way (A8).
public enum SkipReason: Equatable, Sendable, CustomStringConvertible {
  case invalid
  case missing
  case codexOff
  case alreadyRunning
  case pausedAll
  /// Off, Paused or Needs review: only On playbooks run on a schedule.
  case notOn
  /// The file's schedule, provider, account, model or time limit differ from the approved ones
  /// (D9). The library scan turns the playbook to Needs review; until then the guard already skips.
  case spendLinesChanged
  /// Run Now: the file's spend lines differ from the ones its confirm showed (review L4). The run reads
  /// the file again at start, so an edit in between never runs unseen.
  case changedSinceConfirmed
  case dailyLimit
  case playbookDailyLimit
  /// Fail closed: usage is off (D8).
  case usageOff
  /// This Mac has no account the playbook may use.
  case noAccount
  /// Fail closed: no fresh, readable usage for the account.
  case usageNotFresh(Subscription)
  case overLimit(Subscription, LimitWindow, percent: Int)

  public var description: String {
    switch self {
    case .invalid: "The playbook is invalid."
    case .missing: "The playbook's folder is missing."
    case .codexOff: "Codex playbooks are off."
    case .alreadyRunning: "The playbook is already running."
    case .pausedAll: "All schedules are paused."
    case .notOn: "The playbook is not on."
    case .spendLinesChanged:
      "Its schedule, provider, account, model or time limit changed since it was turned on, in its file or in one of the Corc defaults."
    case .changedSinceConfirmed:
      "Its schedule, provider, account, model or time limit changed after you confirmed Run Now, so it did not run. "
        + "Choose Run Now again to see what it would use."
    case .dailyLimit: "\(PlaybookTunables.scheduledRunsPerDay) scheduled runs already ran today."
    case .playbookDailyLimit: "The playbook already ran on its schedule today."
    case .usageOff: "Usage is off. Scheduled runs skip until usage is on."
    case .noAccount: "This Mac has no account this playbook can use."
    case .usageNotFresh(let account): "Usage for \(account.displayName) is not fresh."
    case .overLimit(let account, let window, let percent):
      "\(account.displayName) is at \(percent)% of its \(window.displayName) (limit \(window.limitPercent)%)."
    }
  }
}

/// The spend guard's answer.
public enum GuardDecision: Equatable, Sendable {
  case run(account: Subscription, model: String)
  case skip(SkipReason)
}

/// Everything the guard reads. Quotas are `MappedQuota.launchQuota` (UsageCore): the facts plus which
/// windows the reading had (A9).
public struct SpendGuardInput: Sendable {
  public let trigger: RunTrigger
  public let playbook: PlaybookDefinition?
  public let scan: PlaybookScan
  public let record: PlaybookRecord
  public let isPauseAll: Bool
  public let isUsageOn: Bool
  /// This Mac's accounts.
  public let accounts: [Subscription]
  public let quotas: [Subscription: LaunchQuota]
  /// Scheduled runs started today, across every playbook and for this one.
  public let scheduledRunsToday: Int
  public let playbookScheduledRunsToday: Int
  public let isCodexAllowed: Bool
  /// Run Now: the spend-lines hash its confirm showed (`PlaybookDefinition.spendLinesHash`); nil when
  /// nothing was confirmed.
  public let confirmedSpendLinesHash: String?

  public init(
    trigger: RunTrigger, playbook: PlaybookDefinition?, scan: PlaybookScan, record: PlaybookRecord, isPauseAll: Bool,
    isUsageOn: Bool, accounts: [Subscription], quotas: [Subscription: LaunchQuota], scheduledRunsToday: Int,
    playbookScheduledRunsToday: Int, isCodexAllowed: Bool = PlaybookTunables.isCodexAllowed,
    confirmedSpendLinesHash: String? = nil
  ) {
    self.trigger = trigger
    self.playbook = playbook
    self.scan = scan
    self.record = record
    self.isPauseAll = isPauseAll
    self.isUsageOn = isUsageOn
    self.accounts = accounts
    self.quotas = quotas
    self.scheduledRunsToday = scheduledRunsToday
    self.playbookScheduledRunsToday = playbookScheduledRunsToday
    self.isCodexAllowed = isCodexAllowed
    self.confirmedSpendLinesHash = confirmedSpendLinesHash
  }
}

/// Decides whether a run starts, and on which account (plan §3.9, D8, D12). Pure.
///
/// Every trigger: an Invalid, Missing or Codex-off playbook never runs, and a playbook already
/// running is not started twice. Run Now then always runs. A scheduled run also needs: no Pause All,
/// an On playbook whose file still has the approved spend lines, the daily caps, usage on, and an
/// account with fresh usage under every limit — the 5-hour window (when the plan has one), the
/// weekly window, and the model's own bucket, found with `LaunchAdvisor`'s matcher (A9). One run at a time across processes is the scheduler lock's
/// job (A7), not the guard's.
public enum SpendGuard {
  public static func decide(_ input: SpendGuardInput) -> GuardDecision {
    guard input.scan != .missing, !input.record.isMissing else { return .skip(.missing) }
    guard input.scan != .invalid, let playbook = input.playbook else { return .skip(.invalid) }
    guard playbook.provider != .codex || input.isCodexAllowed else { return .skip(.codexOff) }
    guard input.record.runningRunID == nil else { return .skip(.alreadyRunning) }
    let model = playbook.resolvedModel

    guard input.trigger == .scheduled else {
      if let confirmed = input.confirmedSpendLinesHash, confirmed != playbook.spendLinesHash {
        return .skip(.changedSinceConfirmed)
      }
      guard
        let account = PlaybookAccountChooser.runNowAccount(
          for: playbook.account, provider: playbook.provider, accounts: input.accounts, quotas: input.quotas)
      else { return .skip(.noAccount) }
      return .run(account: account, model: model)
    }

    guard !input.isPauseAll else { return .skip(.pausedAll) }
    guard input.record.mode == .on else { return .skip(.notOn) }
    // A file edited since Turn On runs nothing unapproved, even before the scan flags it (D9).
    guard case .valid(let hash) = input.scan, hash == playbook.spendLinesHash, hash == input.record.approvedSpendHash
    else { return .skip(.spendLinesChanged) }
    guard input.scheduledRunsToday < PlaybookTunables.scheduledRunsPerDay else { return .skip(.dailyLimit) }
    guard input.playbookScheduledRunsToday < PlaybookTunables.scheduledRunsPerPlaybookPerDay else {
      return .skip(.playbookDailyLimit)
    }
    guard input.isUsageOn else { return .skip(.usageOff) }
    let candidates = PlaybookAccountChooser.candidates(
      for: playbook.account, provider: playbook.provider, accounts: input.accounts)
    guard let first = candidates.first else { return .skip(.noAccount) }
    let problems = candidates.map { limitProblem($0, quota: input.quotas[$0], model: model) }
    let eligible = zip(candidates, problems).filter { $0.1 == nil }.map(\.0)
    guard let account = PlaybookAccountChooser.allocatorPick(among: eligible, quotas: input.quotas) else {
      return .skip(problems.compactMap { $0 }.first ?? .usageNotFresh(first))
    }
    return .run(account: account, model: model)
  }

  /// A9: while a scheduled run is in flight, each usage reading is checked; the account's 5-hour
  /// window at or above the stop line ends the run (`stoppedForUsage`). A stale reading counts: its
  /// number is the last known one, and usage only grows inside a window. An unknown reading has no
  /// number. Run Now is never stopped.
  public static func shouldStopMidRun(trigger: RunTrigger, quota: LaunchQuota?) -> Bool {
    guard trigger == .scheduled, let quota, quota.facts.freshness != .unknown, quota.hasFiveHourWindow else {
      return false
    }
    let used = quota.facts.fiveHourFraction
    return used.isFinite && used >= PlaybookTunables.stopMidRunAtFiveHour
  }

  // MARK: Limits

  /// Why this account may not take a scheduled run now, or nil when it may. Fail closed: a reading
  /// that is not `.exact`, has no weekly window, or holds a non-finite number is not fresh.
  static func limitProblem(_ account: Subscription, quota: LaunchQuota?, model: String) -> SkipReason? {
    guard let quota, quota.facts.freshness == .exact, quota.hasWeeklyWindow else { return .usageNotFresh(account) }
    let facts = quota.facts
    let bucket = LaunchAdvisor.modelBucket(for: model, in: facts.perModelFraction)
    let windows: [(LimitWindow, Double)] =
      (quota.hasFiveHourWindow ? [(.fiveHour, facts.fiveHourFraction)] : [])
      + [(.weekly, facts.weeklyFraction)]
      + (bucket.map { [(.modelBucket($0.name), $0.used)] } ?? [])
    guard windows.allSatisfy({ $0.1.isFinite }) else { return .usageNotFresh(account) }
    guard let (window, used) = windows.first(where: { $0.1 >= $0.0.skipAt }) else { return nil }
    return .overLimit(account, window, percent: percent(used))
  }

  /// A whole percent, rounded down like the usage sidebar and launch advice.
  static func percent(_ fraction: Double) -> Int {
    Int((min(max(fraction, 0), 1) * 100 + 1e-9).rounded(.down))
  }
}

extension LimitWindow {
  /// The D8 skip line for this window.
  var skipAt: Double {
    switch self {
    case .fiveHour: PlaybookTunables.skipAtFiveHour
    case .weekly: PlaybookTunables.skipAtWeekly
    case .modelBucket: PlaybookTunables.skipAtModelBucket
    }
  }

  var limitPercent: Int { SpendGuard.percent(skipAt) }

  var displayName: String {
    switch self {
    case .fiveHour: "5-hour window"
    case .weekly: "weekly window"
    case .modelBucket(let name): "\(name) bucket"
    }
  }
}

extension Subscription {
  /// "Claude Personal".
  var displayName: String { "\(provider.rawValue.capitalized) \(workspace.displayName)" }
}
