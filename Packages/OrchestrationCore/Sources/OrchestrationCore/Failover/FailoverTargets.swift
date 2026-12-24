import AgentStateCore
import Foundation
import SessionAllocation

/// Which accounts can take a moved session now (core-three F5 #1, #4). `FailoverTargetPicker` decides
/// room; this adds the one rule the picker can't know: a Codex successor's launch needs writes, which stay
/// off until the owner turns on "Type into Codex sessions" (CX7). Until then Codex is never a target, and the picker says why.
public enum FailoverTargets {
  /// The Rotate To line of a Codex account with the toggle off.
  public static let codexNotYet = "can't take a session until Type into Codex sessions is on"

  /// Why an account of `provider` can't take a session now; nil when it can.
  public static func providerRefusal(_ provider: Provider, codexWritesEnabled: Bool) -> String? {
    provider == .codex && !codexWritesEnabled ? codexNotYet : nil
  }

  /// The target for a session on `blocked` running `sessionModel`: the picker's choice among the accounts
  /// that can take a session now.
  public static func choose(
    from blocked: Subscription, sessionModel: String, accounts: [Subscription], quotas: [Subscription: LaunchQuota],
    isUsageOn: Bool, models: FailoverModelMapping, codexWritesEnabled: Bool
  ) -> FailoverTargetChoice {
    let able = accounts.filter { providerRefusal($0.provider, codexWritesEnabled: codexWritesEnabled) == nil }
    return FailoverTargetPicker().choose(
      from: blocked, sessionModel: sessionModel, accounts: able, quotas: quotas, isUsageOn: isUsageOn, models: models)
  }

  /// The account the agent's latest move left (History's "Rotate To Claude", §6): the account of the
  /// generation before its newest failover that took over; nil when it never moved. There is no automatic
  /// move back.
  public static func movedFrom(in lineage: AgentLineage) -> Subscription? {
    let moved = lineage.generations.last { $0.start.reason == .failover && ($0.status == .active || $0.status == .superseded) }
    return moved?.predecessor.flatMap(lineage.record(of:))?.start.account
  }

  /// Every other account with its reason, for a refusal: "Codex: can't take a session until Codex writes
  /// are on; Claude Work: usage unknown — turn on usage".
  public static func whyNone(_ options: [RotateToOption]) -> String {
    whyNone(lines: options.filter { !$0.isCurrent }.map(\.line))
  }

  /// The same for Keep working at a limit with no target (`choose`'s answer for a session on `blocked`):
  /// the choice's own refusals, and a Codex account before Codex writes are on, which `choose` leaves out.
  public static func whyNone(
    choice: FailoverTargetChoice, from blocked: Subscription, accounts: [Subscription], codexWritesEnabled: Bool
  ) -> String {
    let lines = accounts.filter { $0 != blocked }.compactMap { account -> String? in
      if let assessment = choice.assessments.first(where: { $0.subscription == account }) { return assessment.line }
      return providerRefusal(account.provider, codexWritesEnabled: codexWritesEnabled)
        .map { "\(AccountName.of(account, among: accounts)): \($0)" }
    }
    return whyNone(lines: lines)
  }

  /// Chase 11-11 (CT-269, "Say why"; "Only the no-room case"): the one sentence a usage-limit banner and Corc's bubble add
  /// when other accounts exist and every one is out for lack of room (its typed refusal is a busy window). nil in every
  /// other case: no other account, or any account out for another reason.
  public static let noRoomSentence = "No other account has room for a Hand Off now."

  public static func noRoomWhy(choice: FailoverTargetChoice, from blocked: Subscription, accounts: [Subscription]) -> String? {
    let others = accounts.filter { $0 != blocked }
    guard !others.isEmpty else { return nil }
    let isAllOutForRoom = others.allSatisfy { account in
      switch choice.assessments.first(where: { $0.subscription == account })?.refusal {
      case .fiveHourBusy, .weeklyBusy, .modelBucketBusy: true
      default: false
      }
    }
    return isAllOutForRoom ? noRoomSentence : nil
  }

  private static func whyNone(lines: [String]) -> String {
    guard !lines.isEmpty else { return "No other account is set up on this Mac." }
    return "No account can take this session now — \(lines.joined(separator: "; "))."
  }
}

/// One account in Rotate To…'s picker (F5 #4): what it is called, the model the session would run there,
/// and the Allocator's word on it ("Codex: usage unknown — turn on usage"). Room is information here: Rotate
/// To is the owner's own move. Only an account that can't start a session at all is off.
public struct RotateToOption: Sendable, Equatable, Identifiable {
  public let subscription: Subscription
  /// "Claude", or "Claude Work" when this Mac has two Claude accounts.
  public let name: String
  /// The model the session runs there unless the owner types another.
  public let model: String
  public let line: String
  /// Why this account can't take the session; nil when it can.
  public let unavailableReason: String?
  public let isCurrent: Bool

  public var id: Subscription { subscription }

  public static func options(
    current: Subscription, sessionModel: String, accounts: [Subscription], quotas: [Subscription: LaunchQuota],
    isUsageOn: Bool, models: FailoverModelMapping, codexWritesEnabled: Bool
  ) -> [RotateToOption] {
    let all = accounts.contains(current) ? accounts : [current] + accounts
    let currentName = AccountName.of(current, among: all)
    let mine = RotateToOption(
      subscription: current, name: currentName, model: sessionModel, line: "\(currentName): this session's account",
      unavailableReason: nil, isCurrent: true)
    let others = FailoverTargetPicker().choose(
      from: current, sessionModel: sessionModel, accounts: all, quotas: quotas, isUsageOn: isUsageOn, models: models
    ).assessments.map { assessment in
      let refusal = FailoverTargets.providerRefusal(assessment.subscription.provider, codexWritesEnabled: codexWritesEnabled)
      return RotateToOption(
        subscription: assessment.subscription, name: assessment.name, model: assessment.model,
        line: refusal.map { "\(assessment.name): \($0)" } ?? assessment.line, unavailableReason: refusal, isCurrent: false)
    }
    return [mine] + others
  }
}

/// `MoveBudget` read from the agent's lineage (A15, PF8, I16), so the bound outlives a restart. A usage move
/// is a failover generation that took over; the hourly count is the coordinator's own (every successor
/// start in the last hour, as `RotationCoordinator` loads its guard).
public enum FailoverBudget {
  public static func allowance(lineage: AgentLineage?, dailyMoves: Int, now: Date) -> MoveAllowance {
    let records = lineage?.generations ?? []
    let moves = records.filter { $0.start.reason == .failover && ($0.status == .active || $0.status == .superseded) }
    let successors = records.filter { $0.start.reason == .rotation || $0.start.reason == .failover }
    return MoveBudget(dailyMoves: dailyMoves).allowance(
      isAutomatic: true, usageMoves: moves.map(\.startedAt), automaticRotations: successors.map(\.startedAt), now: now)
  }
}
