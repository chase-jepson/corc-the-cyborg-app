import AgentSignalsCore
import Foundation
import SessionAllocation

/// `LimitWatchPane`'s pure readings of a hit, a usage reading, the status line and a banner: no state of the watch. Moved here from
/// LimitWatchPane.swift unchanged (#86 I8), so that file does not grow with the relaunch's hooks.
extension LimitWatchPane {
  static func upcoming(_ reset: Date?, after hitAt: Date) -> Date? {
    reset.flatMap { $0 > hitAt ? $0 : nil }
  }

  static func fullWindow(_ quota: LaunchQuota) -> UsageLimitWindow? {
    if quota.hasFiveHourWindow, quota.facts.fiveHourFraction >= 1 { return .fiveHour }
    if quota.hasWeeklyWindow, quota.facts.weeklyFraction >= 1 { return .weekly }
    return nil
  }

  static func resetsAt(_ window: UsageLimitWindow, in quota: LaunchQuota) -> Date? {
    switch window {
    case .fiveHour: quota.facts.resets.fiveHourReset
    case .weekly: quota.facts.resets.weeklyReset
    case .modelBucket, .unknown: nil
    }
  }

  /// Once a reset's time has passed, the words don't read as still to come (CX5, I5). Only a Codex wait says "Resets" or "Resumes"; Claude's own words aren't these.
  static func sayingResetPassed(_ shown: LimitShown, now: Date) -> LimitShown {
    let banner = shown.response.banner
    let reset: LimitResetTime
    switch banner.detail {
    case .resets(let time), .resumes(let time): reset = time
    default: return shown
    }
    guard now >= reset.date else { return shown }
    let passed = LimitBanner(subject: banner.subject, window: banner.window, detail: .resetPassed(reset), note: banner.note)
    return LimitShown(LimitResponse(action: shown.response.action, banner: passed, buttons: shown.response.buttons), note: shown.note)
  }

  /// The one note `LimitResponder.respond` ends a banner with: Keep working's own move, refused (`MoveBudget`, A15).
  static func refusal(_ response: LimitResponse, _ move: MoveAllowance) -> LimitBannerNote? {
    guard case .refused(let refusal) = move, response.banner.note == refusal.text else { return nil }
    return .automaticMoveRefused(refusal)
  }

  /// An exact reading observed at or after `since` whose limited window is below full.
  static func showsRoom(_ quota: LaunchQuota?, in window: UsageLimitWindow, readSince since: Date) -> Bool {
    guard let quota, quota.facts.freshness == .exact, quota.facts.observedAt >= since else { return false }
    let facts = quota.facts
    let used: Double?
    switch window {
    case .fiveHour: used = quota.hasFiveHourWindow ? facts.fiveHourFraction : nil
    case .weekly: used = quota.hasWeeklyWindow ? facts.weeklyFraction : nil
    case .modelBucket(let name): used = facts.perModelFraction[name]
    case .unknown: used = quota.hasWeeklyWindow ? max(quota.hasFiveHourWindow ? facts.fiveHourFraction : 0, facts.weeklyFraction) : nil
    }
    return used.map { $0.isFinite && $0 < 1 } ?? false
  }

  /// The capabilities with no typed resume: the owner resumes.
  static func bannerOnly(_ capabilities: ResumeCapabilities) -> ResumeCapabilities {
    ResumeCapabilities(claudeAutoContinue: capabilities.claudeAutoContinue, codexWritesEnabled: false)
  }

  /// The newest 5-hour and weekly windows from the pane's status line (Claude, PF12).
  struct StatusLineLimits: Sendable, Equatable {
    var fiveHour: RateWindowSample?
    var sevenDay: RateWindowSample?

    /// The window the status line shows full for a hit at `hitAt`, if any. A sample whose window had
    /// reset by then — or that names no reset — is about a window that is over (review-f4 B1).
    func fullWindow(after hitAt: Date) -> UsageLimitWindow? {
      func isFull(_ sample: RateWindowSample?) -> Bool {
        guard let sample, let reset = sample.resetsAt, reset > hitAt else { return false }
        return (sample.usedPercentage ?? 0) >= 100
      }
      if isFull(fiveHour) { return .fiveHour }
      if isFull(sevenDay) { return .weekly }
      return nil
    }

    func resetsAt(_ window: UsageLimitWindow) -> Date? {
      switch window {
      case .fiveHour: fiveHour?.resetsAt
      case .weekly: sevenDay?.resetsAt
      case .modelBucket, .unknown: nil
      }
    }
  }
}
