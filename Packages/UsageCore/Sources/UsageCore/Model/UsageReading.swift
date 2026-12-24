import Foundation

/// Which of an account's windows a model bucket's window is. A Codex model limit can have a 5-hour
/// and a weekly window; the parser places each by its reported length, or by its slot when it reports
/// none (`CodexWindowPlacement`). Claude's model buckets are all weekly.
public enum UsageWindowPlacement: Sendable, Hashable, Codable {
  case fiveHour
  case weekly
}

/// One rate-limit window as a provider reports it. `usedPercent` is 0–100 CONSUMED.
public struct UsageWindow: Sendable, Equatable, Codable {
  public let usedPercent: Double
  /// When this window next resets. nil = the provider did not say.
  public let resetsAt: Date?
  /// The window's length in minutes, when the provider reports it (Codex does; Claude names it).
  public let windowMinutes: Int?
  /// Which window a model bucket's window is, as its parser placed it. nil on the plan windows —
  /// `UsageReading.fiveHour` / `weekly` already say which they are.
  public let placement: UsageWindowPlacement?

  public init(
    usedPercent: Double, resetsAt: Date? = nil, windowMinutes: Int? = nil, placement: UsageWindowPlacement? = nil
  ) {
    self.usedPercent = usedPercent
    self.resetsAt = resetsAt
    self.windowMinutes = windowMinutes
    self.placement = placement
  }
}

/// Where a reading came from. Only a live CLI answer can ever be `fresh` (A6).
public enum UsageSource: String, Sendable, Equatable, Codable {
  /// The provider CLI answered a probe (Claude `get_usage`, Codex `account/rateLimits/read`).
  case live
  /// Claude's failure fallback: on a 429 or rejected sign-in the CLI replays its last snapshot (up
  /// to 1 h old) as a normal success, with only the `limits` key missing (S0 finding 1). Old data
  /// from a failed fetch — never fresh, and it backs off like a failure.
  case fallbackSnapshot
  /// The newest Codex rollout `token_count` event — passive, possibly old.
  case rollout
}

/// A successful usage reading for one account. Holds numbers and times only — no token, no account
/// id, no email. `fiveHour` is nil when the plan has no 5-hour window (Codex Pro).
public struct UsageReading: Sendable, Equatable {
  public let plan: String?
  public let fiveHour: UsageWindow?
  public let weekly: UsageWindow?
  /// Model-scoped weekly buckets, keyed by a lowercased model name ("opus", "sonnet", "fable").
  public let perModel: [String: UsageWindow]
  /// When the numbers arrived: the probe's finish time, or a rollout event's own timestamp.
  public let observedAt: Date
  /// The provider's own fetch time for the numbers, when it reports one (Claude
  /// `seven_day_breakdown.as_of`, S0 finding 2). A CLI may serve a cached snapshot, so this can be
  /// older than `observedAt`; when present it decides the reading's age.
  public let dataAsOf: Date?
  public let source: UsageSource

  public init(
    plan: String?, fiveHour: UsageWindow?, weekly: UsageWindow?,
    perModel: [String: UsageWindow] = [:], observedAt: Date, dataAsOf: Date? = nil, source: UsageSource
  ) {
    self.plan = plan
    self.fiveHour = fiveHour
    self.weekly = weekly
    self.perModel = perModel
    self.observedAt = observedAt
    self.dataAsOf = dataAsOf
    self.source = source
  }

  /// Every reset time this reading reports — what `PollSchedule` wakes for.
  public var resetDates: [Date] {
    ([fiveHour, weekly] + perModel.values.map(Optional.some)).compactMap { $0?.resetsAt }
  }
}

/// Why an account has no usable reading. `shortReason` is the text after "Usage unavailable — ".
public enum UsageFailure: Sendable, Equatable, Error {
  /// The CLI answered, but no one is signed in to this account (A3). An API-key-only login looks
  /// the same.
  case notSignedIn
  /// Signed in, but the CLI could not read usage and had no recent snapshot (`rate_limits: null`).
  /// This is how a 429 or a rejected sign-in looks from outside (S0 finding 1).
  case usageUnreadable
  /// The provider refused the credential it holds.
  case authRejected
  /// The provider rate-limited the usage request.
  case rateLimited
  /// The probe did not answer before its deadline; it was stopped.
  case timedOut
  /// The configured config folder does not exist, so it is never probed (A4).
  case configDirMissing
  /// The CLI could not be started.
  case launchFailed
  /// The CLI answered with something this parser does not understand.
  case malformed
  /// The CLI reported an error this parser does not classify.
  case providerError

  public var shortReason: String {
    switch self {
    case .notSignedIn: "not signed in"
    case .usageUnreadable: "usage unreadable"
    case .authRejected: "sign-in rejected"
    case .rateLimited: "rate limited"
    case .timedOut: "no answer"
    case .configDirMissing: "account folder missing"
    case .launchFailed: "CLI did not start"
    case .malformed: "unreadable reply"
    case .providerError: "provider error"
    }
  }
}

/// What one probe produced.
public enum ProbeOutcome: Sendable, Equatable {
  case reading(UsageReading)
  /// The provider says this account has no plan limits (`rate_limits_available: false` while
  /// signed in).
  case unsupported
  case failure(UsageFailure)
}
