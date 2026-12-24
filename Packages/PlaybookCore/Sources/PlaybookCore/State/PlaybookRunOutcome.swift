import Foundation

/// What started a run.
public enum RunTrigger: String, Codable, Sendable {
  case scheduled
  /// Chase's Run Now: never blocked by usage (plan §3.8–§3.9).
  case runNow
}

/// How a run ended (plan §3.3). A run that did not complete leaves the ledger unchanged.
public enum PlaybookRunResult: Codable, Equatable, Sendable {
  case completed(FindingsCounts)
  /// The report is saved; Corc never says "no new findings".
  case findingsUnreadable
  case failed(reason: String)
  case timedOut
  /// Stopped by Chase or by quitting Corc — tracked apart from `timedOut`.
  case stopped
  /// A scheduled run stopped because its account's 5-hour window reached the stop line (A9).
  case stoppedForUsage
  /// Found still marked running at launch: a crash or force-quit (A5).
  case interrupted
  /// The spend guard said no; the slot is used up.
  case skipped(reason: String)
  /// The CLI does not know the model the run asked for: a typo, or a retired model (Chase's ruling
  /// R18, 2026-10-02). It pauses an On playbook at once, and it is no fence breach in itself.
  case modelNotFound(model: String)

  /// D9, A9: failed, unreadable findings, timed out and interrupted runs count toward the
  /// self-pause, and so does a model not found. A stop by Chase, a stop for usage and a skip do not.
  public var countsAsFailure: Bool {
    switch self {
    case .failed, .findingsUnreadable, .timedOut, .interrupted, .modelNotFound: true
    case .completed, .stopped, .stoppedForUsage, .skipped: false
    }
  }
}

/// A run's result plus the fence flag, which can ride on any result (plan §3.3).
public struct PlaybookRunOutcome: Codable, Equatable, Sendable {
  public let result: PlaybookRunResult
  public let isFenceBreach: Bool

  public init(_ result: PlaybookRunResult, isFenceBreach: Bool = false) {
    self.result = result
    self.isFenceBreach = isFenceBreach
  }
}
