import Foundation

/// The pure routing advice for the launch bar (plan §4, S4.1). Given the chosen provider, the
/// accounts this Mac has, the current account pick, the chosen model and each account's quota, it
/// returns headroom badges, a suggested account and one-line hints. No I/O.
///
/// Rules (§10 binding amendments and the S0 contract):
/// - Only `.exact` facts carry a number. Stale or unknown facts give a "usage stale" / "usage unknown"
///   badge and never suggest, hint or warn.
/// - Headroom is the tightest window the plan HAS, plus the chosen model's own bucket: a Fable agent
///   has no more room than Fable's bucket. A missing 5-hour window is not headroom; a missing weekly
///   window means no usable number at all. Neither does a NaN or infinite fraction (fail closed).
/// - The suggestion stays on the current pick's side of the personal/work line (A9). Each `Workspace`
///   is its own side today, so a suggestion can only confirm the pick until a provider has two
///   accounts on one side. A new `Workspace` case therefore under-suggests until it is classed —
///   it never crosses.
/// - Usage off → `LaunchAdvice.off`.
public struct LaunchAdvisor: Sendable {
  private let thresholds: LaunchAdviceThresholds

  public init(thresholds: LaunchAdviceThresholds = LaunchAdviceThresholds()) {
    self.thresholds = thresholds
  }

  public func advise(
    provider: Provider, accounts: [Subscription], currentPick: Workspace?, model: String,
    quotas: [Subscription: LaunchQuota], isUsageOn: Bool
  ) -> LaunchAdvice {
    guard isUsageOn else { return .off }
    let chosen = accounts.filter { $0.provider == provider }
    let badges = chosen.map { AccountBadge(workspace: $0.workspace, headroom: headroom(quotas[$0], model: model)) }
    let pick = currentPick.map { Subscription(provider: provider, workspace: $0) }
    return LaunchAdvice(
      badges: badges,
      suggestion: suggestion(among: chosen, anchor: currentPick, model: model, quotas: quotas),
      providerHint: providerHint(
        provider: provider, accounts: accounts, anchor: currentPick, model: model, quotas: quotas),
      modelHint: pick.flatMap { modelHint(model: model, quota: quotas[$0]) },
      limitWarning: pick.flatMap { limitWarning(for: $0, model: model, quota: quotas[$0]) })
  }

  /// The providers whose every account in `accounts` is at 100 % of a plan window it has (R12: the ask
  /// then hides "Use <provider>"). Exact facts only, judged on the plan's windows (the session would take
  /// the provider's default model, so no model bucket counts). Usage off, a provider with no account, or
  /// any account without an exact reading: its limit is unknown, so it is not in the set.
  public func providersAtLimit(
    accounts: [Subscription], quotas: [Subscription: LaunchQuota], isUsageOn: Bool
  ) -> Set<Provider> {
    guard isUsageOn else { return [] }
    return Set(
      Provider.allCases.filter { provider in
        let own = accounts.filter { $0.provider == provider }
        return !own.isEmpty
          && own.allSatisfy { limitReading(of: quotas[$0], isUsageOn: isUsageOn) == .atLimit }
      })
  }

  /// One account's own limit, judged as `providersAtLimit` judges each of its accounts (and the same
  /// way, with the plan's windows alone): `.atLimit` when an exact reading shows 100 % of a plan window
  /// it has, `.belowLimit` for an exact reading below that, else `.unknown` — usage off, no reading, a
  /// stale or unknown one, or a number that is not finite. Public so Corc's answers (step 6) judge an
  /// account without a copy of this rule.
  public func limitReading(of quota: LaunchQuota?, isUsageOn: Bool) -> AccountLimitReading {
    guard isUsageOn, let used = mostUsed(quota, model: nil) else { return .unknown }
    return used >= 1.0 ? .atLimit : .belowLimit
  }

  // MARK: Reading one account

  /// One window an account is judged on: a plan window, or the chosen model's own bucket.
  private struct UsedWindow {
    /// "5h", "weekly", "Fable weekly", "Spark 5h" — or "Spark" when the bucket's length is unknown.
    let name: String
    let used: Double
    let isModelBucket: Bool
  }

  /// The consumed fraction of each window this reading has — the plan's windows plus `model`'s own
  /// bucket — or nil when it carries no usable number. `model` nil judges the plan windows alone.
  private func usedWindows(_ quota: LaunchQuota?, model: String?) -> [UsedWindow]? {
    guard let quota, quota.facts.freshness == .exact, quota.hasWeeklyWindow else { return nil }
    let fiveHour = UsedWindow(name: "5h", used: quota.facts.fiveHourFraction, isModelBucket: false)
    let weekly = UsedWindow(name: "weekly", used: quota.facts.weeklyFraction, isModelBucket: false)
    let bucket = model.flatMap { modelBucket($0, in: quota) }
    let windows = (quota.hasFiveHourWindow ? [fiveHour] : []) + [weekly] + (bucket.map { [$0] } ?? [])
    // A NaN or infinite fraction is no number: the whole reading is unknown, never a made-up percent.
    return windows.allSatisfy(\.used.isFinite) ? windows : nil
  }

  /// The chosen model's own bucket, as a window this reading is judged on.
  private func modelBucket(_ model: String, in quota: LaunchQuota) -> UsedWindow? {
    guard let bucket = Self.modelBucket(for: model, in: quota.facts.perModelFraction) else { return nil }
    let displayName = Self.bucketDisplayName(bucket.name)
    let windowName = quota.modelBucketWindows[bucket.name].map { "\(displayName) \($0)" } ?? displayName
    return UsedWindow(name: windowName, used: bucket.used, isModelBucket: true)
  }

  /// The model's own bucket in `perModelFraction`: the fullest one whose name is a run of whole parts
  /// of the model's name ("fable" in "claude-fable-5-1"), or that the model's name is an alias of
  /// ("haiku" for "haiku 4.5"). A false match is not safe: it moves the badge, the suggestion and the
  /// provider hint, so an alias may add only versions (`isAlias`). A non-finite fraction counts as
  /// fullest, so a broken bucket makes the reading unknown rather than being passed over. Ties go to
  /// the first name. Public for the Playbooks spend guard (its plan, A9): an exact-key lookup never
  /// finds "opus" for "claude-opus-5-5".
  public static func modelBucket(for model: String, in perModelFraction: [String: Double]) -> ModelBucketUsage? {
    let modelTokens = tokens(model)
    let matches = perModelFraction.sorted { $0.key < $1.key }.filter { name, _ in
      let bucketTokens = tokens(name)
      return contains(modelTokens, bucketTokens) || isAlias(modelTokens, of: bucketTokens)
    }
    guard let (name, used) = matches.max(by: { isLessFull($0.value, $1.value) }) else { return nil }
    return ModelBucketUsage(name: name, used: used)
  }

  /// The most consumed window this reading has for `model`; nil when it has no usable number.
  private func mostUsed(_ quota: LaunchQuota?, model: String?) -> Double? {
    usedWindows(quota, model: model)?.map(\.used).max()
  }

  private func headroom(_ quota: LaunchQuota?, model: String) -> Headroom {
    if let used = mostUsed(quota, model: model) {
      return used >= 1.0 ? .atLimit : .left(percent: 100 - Self.percent(used))
    }
    let isStale = quota.map { $0.facts.freshness == .stale && $0.hasWeeklyWindow } ?? false
    return isStale ? .stale : .unknown
  }

  // MARK: Suggestion

  /// The account with the most room for `model` on the anchor's side of the personal/work line; the
  /// earlier account wins a tie. An account at its limit — on a plan window or the model's own bucket —
  /// is never suggested.
  private func suggestion(
    among chosen: [Subscription], anchor: Workspace?, model: String, quotas: [Subscription: LaunchQuota]
  ) -> Workspace? {
    guard let anchor else { return nil }
    let candidates = chosen.filter { $0.workspace == anchor }.compactMap { sub -> (Workspace, Double)? in
      guard let used = mostUsed(quotas[sub], model: model), used < 1.0 else { return nil }
      return (sub.workspace, used)
    }
    return candidates.min { $0.1 < $1.1 }?.0
  }

  // MARK: Hints

  /// Q5: every account of the chosen provider is known busy for `model` (as its badge shows), and the
  /// other provider has an account on the pick's side of the line that is not. The model is the chosen
  /// provider's, so the other provider is judged on its plan windows alone.
  private func providerHint(
    provider: Provider, accounts: [Subscription], anchor: Workspace?, model: String,
    quotas: [Subscription: LaunchQuota]
  ) -> String? {
    let chosen = accounts.filter { $0.provider == provider }
    guard let anchor, !chosen.isEmpty else { return nil }
    let allBusy = chosen.allSatisfy { sub in
      mostUsed(quotas[sub], model: model).map { $0 >= thresholds.providerBusy } ?? false
    }
    guard allBusy else { return nil }
    let others = accounts.filter { $0.provider != provider && $0.workspace == anchor }
    guard
      let roomy = others.first(where: {
        mostUsed(quotas[$0], model: nil).map { $0 < thresholds.providerBusy } ?? false
      })
    else { return nil }
    return "\(roomy.provider.rawValue.capitalized) has more room"
  }

  /// The chosen model's own bucket, when this account reports one and it is nearly full: "Fable weekly
  /// at 92%", "Spark 5h at 95%".
  private func modelHint(model: String, quota: LaunchQuota?) -> String? {
    guard let bucket = usedWindows(quota, model: model)?.first(where: \.isModelBucket),
      bucket.used >= thresholds.modelBucket
    else { return nil }
    return "\(bucket.name) at \(Self.percent(bucket.used))%"
  }

  /// The selected account at 100 % on a window it has, the chosen model's bucket included.
  private func limitWarning(for pick: Subscription, model: String, quota: LaunchQuota?) -> String? {
    let full = (usedWindows(quota, model: model) ?? []).filter { $0.used >= 1.0 }.map(\.name)
    guard let last = full.last else { return nil }
    let limits = full.count == 1 ? "\(last) limit" : "\(full.dropLast().joined(separator: ", ")) and \(last) limits"
    return "\(pick.workspace.displayName) is at its \(limits)"
  }

  // MARK: Text

  /// A consumed fraction as a whole percent, 0…100, rounded down like the usage sidebar
  /// (`UsageFormat.percent`) so a badge and its sidebar row agree. The nudge undoes float error
  /// from the percent → fraction mapping (29 / 100 × 100 is 28.999…). Only finite fractions reach
  /// here: `usedWindows` turns any other reading into "unknown".
  private static func percent(_ fraction: Double) -> Int {
    Int((min(max(fraction, 0), 1) * 100 + percentEpsilon).rounded(.down))
  }

  private static let percentEpsilon = 1e-9

  /// Orders fractions by fullness, a non-finite one fullest of all.
  private static func isLessFull(_ lhs: Double, _ rhs: Double) -> Bool {
    lhs.isFinite && (!rhs.isFinite || lhs < rhs)
  }

  /// A model name's word parts, lowercased: "claude-fable-5-1" → ["claude", "fable", "5", "1"].
  private static func tokens(_ name: String) -> [String] {
    name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  /// Whether `needle` appears as a run of whole parts in `haystack` — "fable" is in
  /// "claude-fable-5-1", but not in "fablesque".
  private static func contains(_ haystack: [String], _ needle: [String]) -> Bool {
    guard !needle.isEmpty, needle.count <= haystack.count else { return false }
    return (0...(haystack.count - needle.count)).contains { start in
      Array(haystack[start..<(start + needle.count)]) == needle
    }
  }

  /// Whether `model` is an alias of the bucket name `bucket`: the model's parts as a run, with only
  /// version numbers or the vendor word "claude" around them — "haiku" for "haiku 4.5", "fable" for
  /// "claude fable". Any other word names another model: "gpt" is no alias of "gpt-5.3-codex-spark".
  private static func isAlias(_ model: [String], of bucket: [String]) -> Bool {
    guard !model.isEmpty, model.count <= bucket.count else { return false }
    return (0...(bucket.count - model.count)).contains { start in
      guard Array(bucket[start..<(start + model.count)]) == model else { return false }
      let rest = bucket[..<start] + bucket[(start + model.count)...]
      return rest.allSatisfy { $0.allSatisfy(\.isNumber) || $0 == aliasVendorWord }
    }
  }

  /// The one name word a bucket may add around an alias: Claude buckets may carry the vendor name.
  private static let aliasVendorWord = "claude"

  /// A lowercased bucket name as a title, the way the usage sidebar shows it (`UsageFormat.modelName`):
  /// "fable" → "Fable", "sonnet 4.5" → "Sonnet 4.5", "gpt-5-codex-spark" → "Gpt-5-codex-spark".
  private static func bucketDisplayName(_ name: String) -> String {
    name.prefix(1).uppercased() + name.dropFirst()
  }
}
