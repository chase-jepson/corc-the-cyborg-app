import Foundation
import SessionAllocation

/// What Turn On says before a playbook runs on its own (plan §3.11): the schedule and the spend guard
/// in one line (D8), and a warning when usage is off. The numbers come from `PlaybookTunables`.
public enum PlaybookGuardText {
  /// `onceResumed`: the playbook stays paused after the confirm (an approve that keeps a pause, R20),
  /// so the schedule is what happens once it is resumed.
  public static func turnOnLine(for schedule: PlaybookSchedule, onceResumed: Bool = false) -> String {
    let when: String
    switch schedule {
    case .manual: return "Runs only when you choose Run Now."
    case .daily(let time): when = "every day at \(time.headerValue)"
    case .weekdays(let time): when = "weekdays at \(time.headerValue)"
    case .weekly(let day, let time): when = "every \(day.displayName) at \(time.headerValue)"
    }
    let percent = PlaybookRunResult.percent
    let runs = onceResumed ? "Once resumed, it runs" : "Runs"
    return "\(runs) \(when), only while Corc is open. A scheduled run skips when usage is off, at "
      + "\(percent(PlaybookTunables.skipAtFiveHour)) of the 5-hour window, \(percent(PlaybookTunables.skipAtWeekly)) "
      + "weekly or \(percent(PlaybookTunables.skipAtModelBucket)) of the model's own limit, or after "
      + "\(PlaybookTunables.scheduledRunsPerDay) scheduled runs today."
  }

  public static let usageOffWarning =
    "Usage is off, so scheduled runs will skip until you turn it on (Usage ▸ Show Usage in the main window)."

  /// What each run of a playbook uses, in Run Now's words (review MED-1): Turn On and Approve Changes
  /// name the model, the account and the time limit they approve.
  public static func spendLine(for playbook: PlaybookDefinition) -> String {
    let model = playbook.model == .auditDefault ? "\(playbook.resolvedModel) (the audit default)" : playbook.resolvedModel
    let account: String =
      switch playbook.account {
      case .auto: "whichever \(playbook.provider.rawValue.capitalized) account has the most room,"
      case .named(let workspace): accountText(Subscription(provider: playbook.provider, workspace: workspace))
      }
    return "Each run uses \(account) with \(model), up to \(playbook.timeLimitMinutes) minutes."
  }

  /// Why a Needs-review playbook needs review when its file did not change: it uses the audit default
  /// model, and that default moved since it was approved. Said only when the file's spend lines, as
  /// written, are the approved ones: the approval saved them, or — approved before a252c79 — its
  /// approved hash was that written form. And only when the spend did move: an edit reverted while in
  /// Needs review spends what was approved (rulings re-review 2). Otherwise nil: a file edit (an agent
  /// writing `model: default` over `model: sonnet` included) is never called a default change
  /// (re-review MED-A).
  public static func defaultChangeLine(for playbook: PlaybookDefinition, record: PlaybookRecord) -> String? {
    guard playbook.model == .auditDefault,
      let written = record.approvedUnresolvedSpendHash ?? record.approvedSpendHash,
      written == playbook.unresolvedSpendLinesHash,
      record.approvedSpendHash != playbook.spendLinesHash
    else { return nil }
    return "Its file did not change: the audit default model is now \(playbook.resolvedModel), and this playbook uses "
      + "the default."
  }

  /// The pause a Needs review replaced (review L1), and that approving keeps it (R20, 2026-10-02).
  public static func keptPauseLine(_ reason: PauseReason?) -> String? {
    let keeps = "Approving keeps it paused."
    switch reason {
    case nil: return nil
    case .byOwner: return "You had paused it before this change. \(keeps)"
    case .failures:
      return "Corc had paused it after \(PlaybookTunables.failuresBeforePause) failed runs in a row. \(keeps)"
    case .fenceBreach:
      return "Corc had paused it after a fence breach. \(keeps) Check that run before you resume it."
    case .modelNotFound: return "Corc had paused it because its model was not found. \(keeps)"
    }
  }

  /// Approve Changes' help: it turns the playbook back on only when it was On before the change (R20).
  public static func approveHelp(for record: PlaybookRecord) -> String {
    let accept = "Accept the changed schedule, account, model or time limit"
    return record.pausedBeforeReview == nil ? "\(accept) and turn it back on" : "\(accept). It stays paused until you resume it."
  }

  /// Approve Changes' confirm button: "Approve" for a playbook that stays paused (R20).
  public static func approveConfirmTitle(for record: PlaybookRecord) -> String {
    record.pausedBeforeReview == nil ? "Approve and Turn On" : "Approve"
  }

  /// Turn On's and Approve Changes' confirm: for a Needs-review playbook why it needs review and the
  /// pause it replaced; then what each run uses, the schedule and the spend guard (as of its resume
  /// when approving keeps a pause, R20); then a model Corc does not know (R19); then the usage-off
  /// warning.
  public static func scheduleConfirm(
    for playbook: PlaybookDefinition, record: PlaybookRecord, isUsageOn: Bool, known: PlaybookKnownModels
  ) -> String {
    let isReview = record.mode == .needsReview
    let why: [String?] =
      isReview ? [defaultChangeLine(for: playbook, record: record), keptPauseLine(record.pausedBeforeReview)] : []
    let keepsPause = isReview && record.pausedBeforeReview != nil
    let paragraphs = [
      why.compactMap { $0 }.joined(separator: " "),
      "\(spendLine(for: playbook)) \(turnOnLine(for: playbook.schedule, onceResumed: keepsPause))",
      PlaybookModelText.confirmLine(model: playbook.resolvedModel, provider: playbook.provider, known: known) ?? "",
      isUsageOn ? "" : usageOffWarning,
    ]
    return paragraphs.filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  /// The detail pane's Needs review note: why, when Corc can tell, and the pause it replaced.
  public static func needsReviewNote(for playbook: PlaybookDefinition?, record: PlaybookRecord) -> String {
    let holds = "It does not run on its schedule until you approve the change."
    let why =
      playbook.flatMap { defaultChangeLine(for: $0, record: record) }
      ?? "Its schedule, provider, account, model or time limit changed since you turned it on, in its file or in one of "
      + "the Corc defaults it uses."
    return [why, holds, keptPauseLine(record.pausedBeforeReview)].compactMap { $0 }.joined(separator: " ")
  }

  /// "Claude · Personal", as the usage rows name an account.
  public static func accountText(_ account: Subscription) -> String {
    "\(account.provider.rawValue.capitalized) · \(account.workspace.displayName)"
  }

  /// What Run Now shows before it starts (plan §3.8): the account, the model, the time limit in Turn
  /// On's words (QA pass 5 B8), and that account's usage now. Usage never blocks Run Now; a missing or
  /// unknown reading says so and never reads as 0 %.
  public static func runNowLine(
    account: Subscription?, model: String, timeLimitMinutes: Int, quota: LaunchQuota?
  ) -> String {
    guard let account else { return "This Mac has no account this playbook can use." }
    let runsOn = "Runs on \(accountText(account)) with \(model), up to \(timeLimitMinutes) minutes."
    let ignores = "Run Now ignores the spend limits."
    let percent = PlaybookRunResult.percent
    var windows: [String] = []
    if let quota, quota.facts.freshness != .unknown {
      if quota.hasFiveHourWindow { windows.append("5-hour window \(percent(quota.facts.fiveHourFraction))") }
      if quota.hasWeeklyWindow { windows.append("weekly \(percent(quota.facts.weeklyFraction))") }
    }
    guard let quota, !windows.isEmpty else {
      return "\(runsOn) Usage is off or has no reading for this account, so its numbers are unknown. \(ignores)"
    }
    let label = quota.facts.freshness == .stale ? "Last reading (not fresh)" : "Now"
    return "\(runsOn) \(label): \(windows.joined(separator: ", ")). \(ignores)"
  }

  /// Run Now's whole confirm: `runNowLine`, then a model Corc does not know on its own line (R19).
  public static func runNowConfirm(
    account: Subscription?, model: String, timeLimitMinutes: Int, quota: LaunchQuota?, known: PlaybookKnownModels
  ) -> String {
    let line = runNowLine(account: account, model: model, timeLimitMinutes: timeLimitMinutes, quota: quota)
    guard let account, let warning = PlaybookModelText.confirmLine(model: model, provider: account.provider, known: known)
    else { return line }
    return "\(line)\n\n\(warning)"
  }
}
