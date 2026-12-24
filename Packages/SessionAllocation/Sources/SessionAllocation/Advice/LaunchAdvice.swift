import Foundation

/// One account's quota as launch advice reads it: the facts, plus which windows the reading had.
/// A plan with no 5-hour window (Codex Pro) is judged on its weekly window alone. A reading with no
/// weekly window has no usable number — its 0 weekly fraction is never "0 % used".
public struct LaunchQuota: Sendable, Equatable {
  public let facts: QuotaFacts
  public let hasFiveHourWindow: Bool
  public let hasWeeklyWindow: Bool
  /// Each model bucket's window as the usage sidebar names it ("weekly", "5h"), keyed like
  /// `facts.perModelFraction`. A bucket missing here has a length the provider did not report, and
  /// advice names no window for it — it never guesses "weekly".
  public let modelBucketWindows: [String: String]

  public init(
    facts: QuotaFacts, hasFiveHourWindow: Bool, hasWeeklyWindow: Bool, modelBucketWindows: [String: String] = [:]
  ) {
    self.facts = facts
    self.hasFiveHourWindow = hasFiveHourWindow
    self.hasWeeklyWindow = hasWeeklyWindow
    self.modelBucketWindows = modelBucketWindows
  }
}

/// A model's own bucket in a reading: the name the reading keys it by, and its consumed fraction
/// (0.0...1.0, or non-finite when the reading is broken).
public struct ModelBucketUsage: Sendable, Equatable {
  public let name: String
  public let used: Double

  public init(name: String, used: Double) {
    self.name = name
    self.used = used
  }
}

/// When launch advice speaks up. Fractions are 0.0...1.0 CONSUMED.
public struct LaunchAdviceThresholds: Sendable, Equatable {
  /// Every account of the chosen provider at or above this on any window → hint the other provider (Q5).
  public let providerBusy: Double
  /// The chosen model's own bucket at or above this → the model hint.
  public let modelBucket: Double

  public init(providerBusy: Double = 0.75, modelBucket: Double = 0.90) {
    self.providerBusy = providerBusy
    self.modelBucket = modelBucket
  }
}

/// One account's own limit, from its exact reading (`LaunchAdvisor.limitReading`).
public enum AccountLimitReading: Sendable, Equatable {
  /// An exact reading shows 100 % of a plan window the account has.
  case atLimit
  /// An exact reading below that.
  case belowLimit
  /// Usage off, no exact reading, or no finite number: never treated as at the limit.
  case unknown
}

/// What an account picker item shows beside the account's name.
public enum Headroom: Sendable, Equatable {
  /// Exact facts: the percent left on the tightest window the plan has (or the chosen model's bucket).
  case left(percent: Int)
  /// Exact facts: a window the plan has, or the chosen model's bucket, is at 100 %. Shown in red
  /// where the view can colour it, and never suggested.
  case atLimit
  /// A reading older than the freshness horizon. No number, and it cannot pre-select.
  case stale
  /// No usable reading.
  case unknown
}

/// One account picker item's badge.
public struct AccountBadge: Sendable, Equatable {
  public let workspace: Workspace
  public let headroom: Headroom

  public init(workspace: Workspace, headroom: Headroom) {
    self.workspace = workspace
    self.headroom = headroom
  }

  /// "Personal · 58% left", "Personal · at limit", "Personal · usage stale", "Personal · usage unknown".
  public var text: String {
    "\(workspace.displayName) · \(headroomText)"
  }

  /// The badge is a warning: show it in red.
  public var isAtLimit: Bool { headroom == .atLimit }

  var headroomText: String {
    switch headroom {
    case .left(let percent): "\(percent)% left"
    case .atLimit: "at limit"
    case .stale: "usage stale"
    case .unknown: "usage unknown"
    }
  }
}

/// The launch bar's routing advice (plan §4). Advice only: nothing here changes the provider or the
/// model, and the account changes only through `LaunchSelectionState`'s rules (A9).
public struct LaunchAdvice: Sendable, Equatable {
  /// One per account of the chosen provider, in the order given. Empty while usage is off.
  public let badges: [AccountBadge]
  /// The account with the most room on the current pick's side of the personal/work line, from
  /// exact facts only. nil = no suggestion.
  public let suggestion: Workspace?
  /// Q5: every account of the chosen provider is busy and the other provider has room.
  public let providerHint: String?
  /// The chosen model's own bucket is nearly full: "Fable weekly at 92%", "Spark 5h at 95%".
  public let modelHint: String?
  /// The selected account is at 100 % on a window: shown inline in red. Launch stays enabled —
  /// the CLI itself reports the limit.
  public let limitWarning: String?

  public init(
    badges: [AccountBadge], suggestion: Workspace?, providerHint: String?, modelHint: String?,
    limitWarning: String?
  ) {
    self.badges = badges
    self.suggestion = suggestion
    self.providerHint = providerHint
    self.modelHint = modelHint
    self.limitWarning = limitWarning
  }

  /// Usage is off: no badges, no suggestion, no hints — the launch bar behaves as it did before.
  public static let off = LaunchAdvice(
    badges: [], suggestion: nil, providerHint: nil, modelHint: nil, limitWarning: nil)

  public func badge(for workspace: Workspace) -> AccountBadge? {
    badges.first { $0.workspace == workspace }
  }

  /// An account picker item's title: its badge, or the plain name while usage is off.
  public func pickerTitle(for workspace: Workspace) -> String {
    badge(for: workspace)?.text ?? workspace.displayName
  }

  /// The one-line reasons, in display order. `suggested` is the account the bar took from advice
  /// (`LaunchSelectionState.suggestedWorkspace`); it is labelled only while this advice still backs it.
  public func reasons(suggested: Workspace?) -> [String] {
    [suggestedReason(suggested), providerHint, modelHint].compactMap { $0 }
  }

  /// "Suggested: Personal (58% left)", while this advice still backs `suggested`.
  private func suggestedReason(_ suggested: Workspace?) -> String? {
    guard let suggested, suggested == suggestion else { return nil }
    guard case .left(let percent) = badge(for: suggested)?.headroom else {
      return "Suggested: \(suggested.displayName)"
    }
    return "Suggested: \(suggested.displayName) (\(percent)% left)"
  }

  /// The badge the compact launch row shows under its narrow account menu: the selected account's.
  /// nil while the advice line already names that account and its room ("Suggested: Personal (58%
  /// left)"), so the row says it once.
  public func compactBadge(selected: Workspace?, suggested: Workspace?) -> AccountBadge? {
    guard let selected, let badge = badge(for: selected) else { return nil }
    let isNamedByAdviceLine = suggested == selected && suggestedReason(suggested) != nil
    return isNamedByAdviceLine ? nil : badge
  }

  /// The advice line under the launch controls, or nil when there is nothing to say.
  public func adviceLine(suggested: Workspace?) -> String? {
    let reasons = reasons(suggested: suggested)
    return reasons.isEmpty ? nil : reasons.joined(separator: " · ")
  }
}

extension Workspace {
  /// The name the account pickers show: "Personal", "Work".
  public var displayName: String { rawValue.capitalized }
}
