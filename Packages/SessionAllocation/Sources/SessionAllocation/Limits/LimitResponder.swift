import Foundation

/// Where a moved session's handoff comes from (the `handoff:` of S3's `rotate(to:model:reason:handoff:)`).
public enum MoveHandoff: Sendable, Equatable {
  /// The agent writes it in a turn Corc asks for (an early handoff, before the limit).
  case agentWritten
  /// Corc builds it from the transcript, labeled as such. At a limit the agent cannot run a turn,
  /// and A1 holds every write into the blocked pane, so nothing is typed to ask for one.
  case commandOSBuilt
}

/// What Corc does about a limit hit. None of these writes into the blocked pane (A1): resuming
/// belongs to `ResumeSchedule` and the session's `ResumeOwner`, which every non-move action carries, so
/// the schedule always runs.
public enum LimitAction: Sendable, Equatable {
  /// Move the session to `target` now.
  case handOff(FailoverTarget, MoveHandoff)
  /// Wait for the reset; `ResumeSchedule` follows it with this owner.
  case waitForReset(ResumeOwner)
  /// Ask me, or the stale path: Corc starts nothing until the owner acts. `ResumeSchedule` still
  /// follows the session with this owner (Claude's own resume, the stale path, the limit screen).
  case askOwner(ResumeOwner)
}

/// The decision for one limit hit: what happens, the banner and its buttons.
public struct LimitResponse: Sendable, Equatable {
  public let action: LimitAction
  public let banner: LimitBanner
  public let buttons: [LimitButton]

  public init(action: LimitAction, banner: LimitBanner, buttons: [LimitButton]) {
    self.action = action
    self.banner = banner
    self.buttons = buttons
  }
}

/// Everything around a limit hit that the decision reads. The caller gathers it; nothing here reads
/// usage, settings or the pane. Who resumes is derived from `capabilities`, never passed in, so a
/// caller cannot hand a Claude session a typed resume.
public struct LimitSituation: Sendable, Equatable {
  /// The accounts on this Mac (for names).
  public let accounts: [Subscription]
  /// `FailoverTargetPicker`'s answer, made now.
  public let target: FailoverTargetChoice
  public let capabilities: ResumeCapabilities
  /// The newest `quota_auto_resume_*` notice from this session, if any.
  public let lastClaudeNotice: ClaudeAutoResumeNotice?
  public let isUsageOn: Bool
  /// `MoveBudget` for an automatic move now (A15).
  public let automaticMove: MoveAllowance

  public init(
    accounts: [Subscription], target: FailoverTargetChoice, capabilities: ResumeCapabilities,
    lastClaudeNotice: ClaudeAutoResumeNotice? = nil, isUsageOn: Bool, automaticMove: MoveAllowance
  ) {
    self.accounts = accounts
    self.target = target
    self.capabilities = capabilities
    self.lastClaudeNotice = lastClaudeNotice
    self.isUsageOn = isUsageOn
    self.automaticMove = automaticMove
  }
}

/// The plan §6 table as a decision (plan S4 #1). Only Keep working moves a session on its own, and only
/// to a target with room while `MoveBudget` allows it; every move at a limit uses a Corc-built
/// handoff (A1). Wait and resume (the default, PF1) offers the target as a button. No decision ever
/// plans a write into the blocked pane.
public struct LimitResponder: Sendable {
  public let policy: LimitPolicy

  public init(policy: LimitPolicy = LimitDefaults.policy) {
    self.policy = policy
  }

  /// Who resumes `hit`'s session under this policy (`ResumeCapabilities.resumeOwner`).
  public func resumeOwner(for hit: UsageLimitHit, in situation: LimitSituation) -> ResumeOwner {
    situation.capabilities.resumeOwner(
      for: hit.subscription.provider, policy: policy, lastClaudeNotice: situation.lastClaudeNotice)
  }

  public func respond(to hit: UsageLimitHit, in situation: LimitSituation) -> LimitResponse {
    let owner = resumeOwner(for: hit, in: situation)
    let target = situation.target.target
    let handOffButton = target.map { [LimitButton.handOffNow($0)] } ?? []
    switch policy {
    case .keepWorking:
      guard let target else { return response(.waitForReset(owner), hit, situation, owner: owner) }
      switch situation.automaticMove {
      case .allowed:
        return LimitResponse(
          action: .handOff(target, .commandOSBuilt),
          banner: banner(hit, situation, .handingOff(to: target.name, model: target.model)), buttons: [])
      case .refused(let refusal):
        return response(
          .waitForReset(owner), hit, situation, owner: owner, buttons: handOffButton, note: refusal.text)
      }
    case .waitAndResume:
      return response(.waitForReset(owner), hit, situation, owner: owner, buttons: handOffButton)
    case .ask:
      return response(.askOwner(owner), hit, situation, owner: owner, buttons: handOffButton + [.doNothing])
    }
  }

  /// A handoff did not finish (no target became ready, or the rotation rolled back): wait for the reset
  /// instead, and say why. No Hand Off button: the same move would fail the same way.
  public func fallBack(to hit: UsageLimitHit, in situation: LimitSituation, handoffFailure: String) -> LimitResponse {
    let owner = resumeOwner(for: hit, in: situation)
    return response(
      .waitForReset(owner), hit, situation, owner: owner, note: "The handoff didn't finish: \(handoffFailure).")
  }

  /// The stale path (`ResumeStep.focusPane`): Claude did not continue on its own. Show Pane only
  /// focuses the pane; the owner chooses there. Hand Off stays offered while a target has room.
  public func claudeDidNotContinue(after hit: UsageLimitHit, in situation: LimitSituation) -> LimitResponse {
    let owner = resumeOwner(for: hit, in: situation)
    let handOff = situation.target.target.map { [LimitButton.handOffNow($0)] } ?? []
    return response(
      .askOwner(owner), hit, situation, owner: owner, detail: .didNotContinue, buttons: [.showPane] + handOff)
  }

  // MARK: Parts

  /// A waiting or asking response: the banner says who resumes and when; Turn On Usage stands where
  /// Hand Off would be while usage is off (P3-Q5).
  private func response(
    _ action: LimitAction, _ hit: UsageLimitHit, _ situation: LimitSituation, owner: ResumeOwner,
    detail: LimitBannerDetail? = nil, buttons: [LimitButton] = [], note: String? = nil
  ) -> LimitResponse {
    let usage: [LimitButton] = situation.isUsageOn ? [] : [.turnOnUsage]
    let detail = detail ?? waitDetail(hit, owner)
    return LimitResponse(action: action, banner: banner(hit, situation, detail, note: note), buttons: buttons + usage)
  }

  /// Who resumes decides the words: "should continue on its own" only while Claude's setting is not
  /// known to be off (fold A). A reset already past at the hit is no reset time (F5).
  private func waitDetail(_ hit: UsageLimitHit, _ owner: ResumeOwner) -> LimitBannerDetail {
    if owner == .limitScreen { return .limitScreen }
    guard let resetsAt = hit.upcomingReset else { return .resetUnknown }
    let reset = LimitResetTime(resetsAt, after: hit.observedAt)
    switch owner {
    case .claudeAutoContinue: return .shouldContinue(reset)
    case .typedContinue: return .resumes(reset)
    case .owner, .limitScreen: return .resets(reset)
    }
  }

  private func banner(
    _ hit: UsageLimitHit, _ situation: LimitSituation, _ detail: LimitBannerDetail, note: String? = nil
  ) -> LimitBanner {
    LimitBanner(
      subject: AccountName.of(hit.subscription, among: situation.accounts), window: hit.window, detail: detail,
      note: note)
  }
}
