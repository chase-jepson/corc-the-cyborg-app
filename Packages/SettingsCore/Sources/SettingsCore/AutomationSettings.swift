import SessionAllocation

/// Rotation: Automatic · Ask first · Off (core-three plan §4, P1-Q1).
public enum RotationMode: String, CaseIterable, Identifiable, Sendable {
  /// At the next pause, after the pending banner's notice.
  case automatic
  /// The banner waits for Rotate Now, also past the forced threshold.
  case ask
  /// The meter only.
  case off

  public var id: String { rawValue }
}

/// When a session hits its usage limit (plan §6, P3-Q1, PF1).
public enum LimitPolicySetting: String, CaseIterable, Identifiable, Sendable {
  /// Claude's own auto-continue resumes; a Hand Off button is offered.
  case waitAndResume
  /// Hand off to the other subscription on its own.
  case keepWorking
  /// Buttons only.
  case ask

  public var id: String { rawValue }
}

/// The exact CLI versions an older build allowed writes on, stored as `"<provider> <version>"` strings. Writes run on every
/// version Corc can read now (Chase's 2026-10-23 ruling, H1, CX6): what is stored is read safely, kept as it is, and acted
/// on by nothing. An older build reading the same defaults still finds its list.
public struct AllowedVersions: Equatable, Sendable {
  public private(set) var versions: [Provider: Set<String>]

  public init(_ versions: [Provider: Set<String>]) {
    self.versions = versions.filter { !$0.value.isEmpty }
  }

  /// The stored form, sorted, so an unchanged list is never written again.
  var stored: [String] {
    versions.flatMap { provider, versions in versions.map { "\(provider.rawValue) \($0)" } }.sorted()
  }

  /// The entries of `stored` that read as a known provider and an exact version; any other is dropped.
  init(stored: [String]) {
    var versions: [Provider: Set<String>] = [:]
    for entry in stored {
      let parts = entry.split(separator: " ", maxSplits: 1).map(String.init)
      guard parts.count == 2, let provider = Provider(rawValue: parts[0]),
            case .success(let version) = ExactVersionRule.validate(parts[1])
      else { continue }
      versions[provider, default: []].insert(version)
    }
    self.init(versions)
  }
}

/// Settings ▸ Automation (plan §4–§7): rotation, messages, usage limits and the write gates. Every value
/// is in range once read (`normalized`); each default is provisional and pending Chase (§7).
public struct AutomationSettings: Equatable, Sendable {
  public var rotation: RotationMode
  /// "Show rotation pending at" this percent of the reported window.
  public var rotationPendingPercent: Int
  /// "Rotate anyway at": at least `rotationPendingPercent` + 5.
  public var rotationForcePercent: Int
  /// "Also rotate past" this many tokens; nil is off (PF4).
  public var rotationTokenCap: Int?
  /// The least notice before an automatic rotation (PF14).
  public var rotationNoticeMinutes: Int
  /// For a session with no reading: rotate after this many turns…
  public var rotationBudgetTurns: Int
  /// …or this much Working time.
  public var rotationBudgetWorkingMinutes: Int
  /// "Use Claude's status line for the context meter" (PF5).
  public var usesClaudeStatusLine: Bool
  /// "Messages between agents" (P2-Q2): off removes the tool from new launches.
  public var messagesEnabled: Bool
  public var limitPolicy: LimitPolicySetting
  /// "Offer a handoff at" this percent of the 5-hour window (PF2).
  public var preemptPercent: Int
  /// Hand off automatically near the limit (PF2).
  public var preemptsAutomatically: Bool
  /// Usage moves per agent per day (PF8).
  public var usageMovesPerDay: Int
  public var allowedVersions: AllowedVersions
  /// Codex writes (typing, the MCP server): off until the owner clicks Settings ▸ Automation's "Type into Codex sessions"
  /// (CX7), and read from the stored setting only. `SettingsStore.typesIntoCodexSessions` is the one writer. On this value
  /// the flag has no setter and no init takes it: App code that writes it here does not compile, and a key path to it stays
  /// read-only even when cast at run time (one to an `internal(set)` flag, cast to `WritableKeyPath`, wrote it).
  /// `CodexWritesSealSourceTests`.
  public var codexWritesEnabled: Bool { storedCodexWritesEnabled }
  /// The flag's storage, SettingsCore's only: `init(reading:)` sets it from the stored setting.
  var storedCodexWritesEnabled: Bool
  /// The Codex limit "continue"'s own switch (CX5, A2, Chase's Q4): off until a real limit screen is captured and checked, then on by
  /// default, before the release. Sealed as `codexWritesEnabled` is: only a stored setting turns it on, no init takes it, a whole-value
  /// write keeps the store's. With it off, a Codex limit gets the owner's banner. `CodexLimitContinueSealSourceTests`.
  public var codexLimitContinue: Bool { storedCodexLimitContinue }
  /// The switch's storage, SettingsCore's only.
  var storedCodexLimitContinue: Bool

  /// Rotation starts on Ask first (Chase's Q112, 2026-10-12): a setup with no saved Rotation choice waits for
  /// Rotate Now.
  public static let standard = AutomationSettings(
    rotation: .ask,
    rotationPendingPercent: 70,
    rotationForcePercent: 90,
    rotationTokenCap: nil,
    rotationNoticeMinutes: 2,
    rotationBudgetTurns: 40,
    rotationBudgetWorkingMinutes: 120,
    usesClaudeStatusLine: true,
    messagesEnabled: true,
    limitPolicy: .waitAndResume,
    preemptPercent: 90,
    preemptsAutomatically: false,
    usageMovesPerDay: 2,
    allowedVersions: AllowedVersions([:]))

  /// Codex writes off: only the stored setting turns them on (A20), and only the toggle stores it (CX7).
  public init(
    rotation: RotationMode, rotationPendingPercent: Int, rotationForcePercent: Int, rotationTokenCap: Int?,
    rotationNoticeMinutes: Int, rotationBudgetTurns: Int, rotationBudgetWorkingMinutes: Int,
    usesClaudeStatusLine: Bool, messagesEnabled: Bool, limitPolicy: LimitPolicySetting, preemptPercent: Int,
    preemptsAutomatically: Bool, usageMovesPerDay: Int, allowedVersions: AllowedVersions
  ) {
    self.rotation = rotation
    self.rotationPendingPercent = rotationPendingPercent
    self.rotationForcePercent = rotationForcePercent
    self.rotationTokenCap = rotationTokenCap
    self.rotationNoticeMinutes = rotationNoticeMinutes
    self.rotationBudgetTurns = rotationBudgetTurns
    self.rotationBudgetWorkingMinutes = rotationBudgetWorkingMinutes
    self.usesClaudeStatusLine = usesClaudeStatusLine
    self.messagesEnabled = messagesEnabled
    self.limitPolicy = limitPolicy
    self.preemptPercent = preemptPercent
    self.preemptsAutomatically = preemptsAutomatically
    self.usageMovesPerDay = usageMovesPerDay
    self.allowedVersions = allowedVersions
    self.storedCodexWritesEnabled = false
    self.storedCodexLimitContinue = false
  }

  /// This value with `current`'s Codex write flag: a whole value written to the store keeps the store's
  /// own flag, so a stale copy (one from before Reset Settings) or another store's value never carries
  /// it in, on or off (A20, review-hard MUST-2).
  func keepingCodexWrites(of current: AutomationSettings) -> AutomationSettings {
    var next = self
    next.storedCodexWritesEnabled = current.storedCodexWritesEnabled
    next.storedCodexLimitContinue = current.storedCodexLimitContinue
    return next
  }

  /// Every number clamped to its range; the forced threshold at least 5 points above the pending one.
  public func normalized() -> AutomationSettings {
    var next = self
    let ranges = AutomationRanges.self
    next.rotationPendingPercent = ranges.clamp(rotationPendingPercent, to: ranges.pendingPercent)
    next.rotationForcePercent = ranges.clamp(
      rotationForcePercent, to: ranges.forcePercent(pending: next.rotationPendingPercent))
    next.rotationTokenCap = rotationTokenCap.map { ranges.clamp($0, to: ranges.tokenCap) }
    next.rotationNoticeMinutes = ranges.clamp(rotationNoticeMinutes, to: ranges.noticeMinutes)
    next.rotationBudgetTurns = ranges.clamp(rotationBudgetTurns, to: ranges.budgetTurns)
    next.rotationBudgetWorkingMinutes = ranges.clamp(rotationBudgetWorkingMinutes, to: ranges.budgetWorkingMinutes)
    next.preemptPercent = ranges.step(preemptPercent, by: ranges.preemptStep, in: ranges.preemptPercent)
    next.usageMovesPerDay = ranges.clamp(usageMovesPerDay, to: ranges.usageMovesPerDay)
    return next
  }
}

/// The ranges Settings ▸ Automation offers; a stored value outside one is clamped into it.
public enum AutomationRanges {
  /// "Show rotation pending at" 50–85 % (plan §4).
  public static let pendingPercent = 50...85
  /// The forced threshold sits 5 points above the pending one at least.
  public static let forceGapPercent = 5
  public static let forceCeilingPercent = 95
  /// A token cap, when on (PF4: Chase picks the number; the window is 1M on this account).
  public static let tokenCap = 50_000...1_000_000
  public static let noticeMinutes = 0...30
  public static let budgetTurns = 5...500
  public static let budgetWorkingMinutes = 15...720
  /// "Offer a handoff at" 50–95 %, in steps of 5 (review-f6 B6): both ends are on a step, so the
  /// stepper never leaves them (it went 95 → 99 → 94 with a 99 ceiling).
  public static let preemptPercent = 50...95
  public static let preemptStep = 5
  public static let usageMovesPerDay = 0...10

  /// "Rotate anyway at": pending + 5 … 95.
  public static func forcePercent(pending: Int) -> ClosedRange<Int> {
    min(pending + forceGapPercent, forceCeilingPercent)...forceCeilingPercent
  }

  static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }

  /// `value` clamped into `range`, then moved to the nearest step from its lower end (a half step up).
  static func step(_ value: Int, by step: Int, in range: ClosedRange<Int>) -> Int {
    let offset = clamp(value, to: range) - range.lowerBound
    return clamp(range.lowerBound + (offset + step / 2) / step * step, to: range)
  }
}
