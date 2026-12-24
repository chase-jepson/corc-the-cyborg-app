import Foundation
import struct SessionAllocation.Subscription

/// One decision's inputs. Everything is per call: settings, readings and holds come with it (S3 #2).
public struct PolicyInput: Sendable, Equatable {
  public let observation: RotationObservation
  public let episode: RotationEpisode
  public let guards: RotationGuards
  /// A rotation Chase asked for (Rotate Now, Start Fresh Session) or a caller requested
  /// (`rotate(to:…)`); it skips every automatic hold, never the safe point.
  public let request: RotationPlan?
  public let now: Date
  /// The account the session runs on now; nil when unknown. A request's move to another one is never the 90 % mark's run.
  public let activeAccount: Subscription?
  /// What the CLI started between turns that two observations `ProtectedOperation.heldAfter` apart listed (lane-mark12 item 12): only those hold the safe point before the
  /// request, as the agent's work holds only on two sightings. nil: every one listed holds (a caller that keeps no sightings).
  public let betweenTurnsSeenTwice: Set<ProtectedOperation.Identity>?

  public init(
    observation: RotationObservation, episode: RotationEpisode = .none, guards: RotationGuards = .none,
    request: RotationPlan? = nil, now: Date, activeAccount: Subscription? = nil, betweenTurnsSeenTwice: Set<ProtectedOperation.Identity>? = nil
  ) {
    self.observation = observation
    self.episode = episode
    self.guards = guards
    self.request = request
    self.now = now
    self.activeAccount = activeAccount
    self.betweenTurnsSeenTwice = betweenTurnsSeenTwice
  }
}

public enum PolicyDecision: Sendable, Equatable {
  case nominal
  /// Due, but not now. `phase` is `pending` while a hold keeps it from committing, else
  /// `awaitingSafePoint`.
  case waiting(phase: RotationPhase, plan: RotationPlan, wait: RotationWait, isForced: Bool)
  case start(RotationPlan, isForced: Bool)
}

/// The trigger policy v2 (S3 #3; 09-07 trigger policy carried over, plan §4). Pure.
///
/// Triggers, first match wins: a full context (fold B) → a hard usage limit with Keep working → near
/// the limit with the automatic setting → the forced threshold → the pending threshold → the token cap →
/// for a session with no live reading, the turn or Working-time budget → a compaction. A stale or
/// unavailable reading never fires off its number (I6). A reading that is only paused until the next turn's
/// count is no "no reading": the budget stays out of it (`ReadingPause`).
///
/// Automatic holds, in order: Rotation Off or opted out (a full context still shows, for Start Fresh
/// Session) → Ask first, and a full context on every setting: it never starts on its own, so the owner keeps
/// the choice of `/compact` (Chase's Q115, 2026-10-12) → teammates, sub-agents or scheduled tasks the session still has, until Rotate Anyway
/// (Chase's own request holds there too, once) → stopped by your input → failures in a row → a large handoff (I16) → the
/// hourly cap (I16) → Not Now below the forced threshold → two runs in a row that rolled back and would try
/// again by themselves — for a turn the agent started on its own (a Codex goal, C0b2 R5; Claude's background
/// tasks, V1h V2) or for work that started during the handoff (lane-proc R1); Chase's own
/// request holds there too → the minimum notice (PF14). A hard limit skips the notice only: the agent cannot run a
/// turn anyway. The hold after two retried rollbacks stands there too, for every kind (b6's ruling of 2026-10-11;
/// review-proc MUST-1). Then the safe point (I4).
///
/// The 90 % mark running on its own (`isAtTheMark`; Chase, 2026-11-05: "Stop it at the 90 % mark", any time rotation runs on its own) stops what holds it at the safe point, as Rotate Anyway does:
/// an automatic plan with the live reading at or past Rotate anyway at, whatever its reason, a usage move's too. A full context still always asks (Q115). So a banner-named process holds no longer
/// there, and neither does the hold after two rollbacks for processes that keep starting. Git still holds. Below the mark nothing changes. A usage move near its limit is forced past the mark, so
/// Not Now holds it only until the mark, as it does the context's own.
///
/// A click mustn't be worse than no click (Chase, 2026-11-05): an owner's request that waits only on a banner-named process stops it as the mark does, once the mark would run on its own with this
/// reading (`stopsAtTheMark`). So does the hold after two rollbacks for processes that keep starting, which the mark passes too (review-holds round 2, probe P11), until 3 rollbacks in a row (`RotationGuards.markRollbacksBeforeHold`, round 4, R4c). Not a move to another account or
/// vendor: the mark's run isn't that run. Every other hold of a request stays as it is.
///
/// A goal-driven session (Chase's G3, 2026-11-01) lets the CLI compact by itself near a full context: none of the context's own triggers
/// rotates it, on any setting but Off, and with no Try Again. A full context still asks (Q115), and a limit's move still moves. The owner's own
/// request goes as any request does. Once no goal drives it, it rotates as normal.
public struct RotationTriggerPolicy: Sendable {
  public init() {}

  public func decide(_ input: PolicyInput) -> PolicyDecision {
    let observation = input.observation
    if let request = input.request {
      let plan = observation.isContextFull ? request.with(origin: .commandOSBuilt) : request
      // Chase's own rotation is asked once, on the banner that names what it would end (review-install S1).
      if let dependents = input.episode.holding(observation.dependents) {
        return .waiting(phase: .pending, plan: plan, wait: .subAgentsRunning(dependents), isForced: false)
      }
      if let hold = input.guards.retryHold, !isPassedByQuiet(hold, observation), !isPassedAtTheMark(hold, request: plan, input: input) {
        return .waiting(phase: .pending, plan: plan, wait: hold, isForced: false)
      }
      return atSafePoint(plan, isForced: false, input: input)
    }
    guard let (plan, isForced) = automaticTrigger(observation) else { return .nominal }
    if goalCompacts(plan, observation) { return .nominal }
    if let wait = automaticHold(plan: plan, isForced: isForced, input: input) {
      if wait == .rotationOff, plan.reason != .contextFull { return .nominal }
      return .waiting(phase: .pending, plan: plan, wait: wait, isForced: isForced)
    }
    return atSafePoint(plan, isForced: isForced, input: input)
  }

  // MARK: Triggers

  private func automaticTrigger(_ observation: RotationObservation) -> (RotationPlan, Bool)? {
    let settings = observation.settings
    func plan(_ reason: RotationReason, _ origin: HandoffOrigin = .agentWritten, _ target: RotationTarget? = nil)
      -> RotationPlan
    {
      RotationPlan(reason: reason, origin: origin, target: target, initiator: .automatic)
    }
    if observation.isContextFull { return (plan(.contextFull, .commandOSBuilt), true) }
    switch observation.usagePressure {
    case .limit(let target): return (plan(.usageLimit, .commandOSBuilt, target), true)
    case .near(let target): return (plan(.usageNear, .agentWritten, target), isPastTheMark(observation))
    case nil: break
    }
    if let fraction = observation.liveFraction {
      if fraction >= settings.hardCeiling { return (plan(.context), true) }
      if fraction >= settings.softThreshold { return (plan(.context), false) }
    }
    if let cap = settings.tokenCap, let tokens = observation.liveTokens, tokens >= cap {
      return (plan(.tokens), false)
    }
    if observation.liveFraction == nil, observation.readingPause == nil, budgetReached(observation) { return (plan(.budget), false) }
    if observation.work.compacted, observation.readingPause != .enterSinceLastCount { return (plan(.compaction), false) }
    return nil
  }

  /// A rotation would be due, and a goal drives the session, so it compacts by itself (G3): no rotation is due, no hold, no ask, and nothing to click.
  public func isGoalCompacting(_ observation: RotationObservation) -> Bool {
    guard let (plan, _) = automaticTrigger(observation) else { return false }
    return goalCompacts(plan, observation)
  }

  /// G3: the context's own triggers leave a goal-driven session alone. Rotation Off shows nothing, as it always does.
  private func goalCompacts(_ plan: RotationPlan, _ observation: RotationObservation) -> Bool {
    guard observation.isGoalDriven, observation.settings.mode != .off, !observation.isOptedOut else { return false }
    switch plan.reason {
    case .context, .tokens, .budget, .compaction: return true
    case .contextFull, .usageNear, .usageLimit, .owner: return false
    }
  }

  private func budgetReached(_ observation: RotationObservation) -> Bool {
    let settings = observation.settings
    let turns = settings.budgetTurns.map { observation.work.turns >= $0 } ?? false
    let time = settings.budgetWorkingTime.map { observation.work.workingTime >= $0 } ?? false
    return turns || time
  }

  // MARK: Holds

  private func automaticHold(plan: RotationPlan, isForced: Bool, input: PolicyInput) -> RotationWait? {
    let settings = input.observation.settings
    let guards = input.guards
    if settings.mode == .off || input.observation.isOptedOut { return .rotationOff }
    // A full context always asks — the banner with Start Fresh Session — also on Automatic, where it waits as Ask
    // first does: the owner may still run /compact in the pane instead (Chase's Q115, 2026-10-12). Never a start
    // on its own; his Start Fresh Session then meets the holds a request meets.
    if settings.mode == .askFirst || plan.reason == .contextFull { return .askFirst }
    // Not Now on any pending banner — the sub-agents one too — holds until the forced mark, and shows as the
    // "Rotation held" badge (review-hold LOW 1): asked before the hold below, whose banner would come back.
    if input.episode.isHeldByOwner, !isForced { return .heldByOwner }
    // A rotation ends the session's teammates, sub-agents and scheduled tasks with its process: none starts on
    // its own while there are any — a forced one, a limit move and a full context's built handoff included
    // (review-install S1; Q114, provisional).
    if let dependents = input.episode.holding(input.observation.dependents) { return .subAgentsRunning(dependents) }
    if guards.isStoppedByUser { return .stoppedByYourInput }
    if guards.consecutiveFailures >= settings.failuresBeforePause { return .pausedAfterFailures }
    if let first = guards.firstFraction(of: input.observation.agent.generation), first >= settings.softThreshold {
      return .largeHandoff
    }
    if guards.startsInLastHour(before: input.now) >= settings.automaticPerHour { return .hourlyLimit }
    if input.episode.isHeldByOwner, !isForced { return .heldByOwner }
    if let hold = guards.retryHold, !isPassedAtTheMark(hold, plan: plan, observation: input.observation), !isPassedByQuiet(hold, input.observation) { return hold }
    if !plan.reason.blocksAgentTurns {
      let since = input.episode.pendingSince ?? input.now
      let until = since.addingTimeInterval(settings.minimumNotice)
      if input.now < until { return .notice(until: until) }
    }
    return nil
  }

  /// The hold for a doubt that kept starting says "Click Try Again when it has": after 30 quiet minutes Corc treats that sub-agent as ended (`CodexSubAgentDoubt`). Only that doubt, on its own.
  private func isPassedByQuiet(_ hold: RotationWait, _ observation: RotationObservation) -> Bool {
    guard observation.subAgentDoubtsLetGo > 0, case .dependentsKeepStarting(let dependents) = hold else { return false }
    return dependents.isOnlyUnclear
  }

  /// The live reading is at or past Rotate anyway at.
  private func isPastTheMark(_ observation: RotationObservation) -> Bool {
    observation.liveFraction.map { $0 >= observation.settings.hardCeiling } ?? false
  }

  /// `plan` is the mark running on its own: automatic, with the live reading at or past the mark, whatever its reason but a full context, which always asks (Q115). A click is never this: a
  /// request's plan is the owner's (`stopsAtTheMark`). Off, Ask first and Don't Rotate This Session hold before such a plan can start.
  func isAtTheMark(_ plan: RotationPlan, _ observation: RotationObservation) -> Bool {
    plan.initiator == .automatic && plan.reason != .contextFull && isPastTheMark(observation)
  }

  /// The hold for processes that keep starting says "Click Try Again when they are done": at the mark they stop, so it would only stall the run. Git's own never passes, and no other hold does.
  private func isPassedAtTheMark(_ hold: RotationWait, plan: RotationPlan, observation: RotationObservation) -> Bool {
    isAtTheMark(plan, observation) && isStoppedByTheMark(hold)
  }

  /// The same hold on an owner's request that stands in for the mark (`stopsAtTheMark`): with no click the mark would pass it and go, so a click goes too (review-holds round 2, probe P11).
  /// Only below `markRollbacksBeforeHold` rollbacks in a row (review-holds round 4, R4c): an owner's run is under no hourly cap, and each try costs a handoff turn, so after that many the
  /// click pauses with Try Again, as the automatic path does at its cap.
  private func isPassedAtTheMark(_ hold: RotationWait, request plan: RotationPlan, input: PolicyInput) -> Bool {
    isStoppedByTheMark(hold) && input.guards.goalRollbacks < RotationGuards.markRollbacksBeforeHold
      && stopsAtTheMark(plan, isForced: false, input: input)
  }

  /// The hold for processes that keep starting, over processes the mark may stop: all of them. One git in the list holds it.
  private func isStoppedByTheMark(_ hold: RotationWait) -> Bool {
    guard case .processesKeepStarting(let processes) = hold else { return false }
    return processes.allSatisfy(\.isStoppedAtTheMark)
  }

  /// A run of `plan` stops what holds it, as Rotate Anyway would: it is the 90 % mark running on its own, or an owner's request on the session's own account while the mark would run on its own
  /// with this observation. The coordinator's run then stops what its looks find, and says so (`RotationRun.markPercent`).
  func stopsAtTheMark(_ plan: RotationPlan, isForced: Bool, input: PolicyInput) -> Bool {
    if isAtTheMark(plan, input.observation) { return true }
    guard plan.initiator == .owner, plan.target.map({ $0.account == input.activeAccount }) ?? true else { return false }
    return isMarkOnItsOwn(input)
  }

  /// With no click, this observation would start the mark's own run, or hold it only at the safe point: the reading reached the mark, on Automatic, for this session, and no automatic hold stands.
  private func isMarkOnItsOwn(_ input: PolicyInput) -> Bool {
    guard let (plan, isForced) = automaticTrigger(input.observation), isAtTheMark(plan, input.observation),
          !goalCompacts(plan, input.observation) else { return false }
    return automaticHold(plan: plan, isForced: isForced, input: input) == nil
  }

  private func atSafePoint(_ plan: RotationPlan, isForced: Bool, input: PolicyInput) -> PolicyDecision {
    let stopped = stopsAtTheMark(plan, isForced: isForced, input: input) ? input.observation.protectedOperations.filter(\.isStoppedAtTheMark).map(\.identity) : []
    // The CLI's own hook that a run went back for holds until it ends, at the mark too: Corc ends none by its own choice. Only Rotate Anyway passes it (lane-mark4 item 1).
    // So does what the CLI started between turns that runs as the safe point is read (lane-mark11 item 3, review-mark3 S2): before the request, as the agent's work holds.
    // Seen only by the run's wait after the handoff turn, it cost every episode that turn and 5 minutes before the run went back.
    // Only once two observations 2 s apart listed it (lane-mark12 item 12, lane-mark11 F2): a status line's `sh` caught once between turns held the safe point for a tick.
    let held = input.episode.helpersStillHolding(in: input.observation.cliHelpers)
    let seenTwice = input.episode.betweenTurnsHolding(in: input.observation.cliHelpers).filter { input.betweenTurnsSeenTwice?.contains($0.identity) ?? true }
    var helpers = held + seenTwice.filter { !held.contains($0) }
    // lane-mark15 L1b (headed-mark6 R1, R2b): a `git` in the CLI's own trees keeps its tree's class here too. The scan lists it as a protected operation as well (git always holds),
    // so 0.5 s after a run went back for the CLI's own, "Waiting for git to finish." with Cancel alone took the hold's place, and the owner could not pass the hooks while git ran.
    // While the CLI's own hold, that `git` is named in it, and never makes a banner of its own.
    let ownGit = input.observation.cliHelpers.filter(\.isGit)
    if !helpers.isEmpty { helpers += ownGit.filter { !helpers.contains($0) } }
    let overridden = input.episode.overriddenProcesses.union(stopped)
    let rule = SafePointRule.wait(for: input.observation, origin: plan.origin, overriddenProcesses: overridden)
    let ruleBesidesOwnGit = helpers.isEmpty ? rule : SafePointRule.wait(for: input.observation, origin: plan.origin, overriddenProcesses: overridden, settingAside: ownGit)
    // lane-mark10 item 3 (headed-mark2 M4): while that hook still runs, its banner stays, with Rotate Anyway and Cancel, also while the pane is busy. Claude prints while its Stop
    // hooks run, and the hold words showed for 0.8 s, then "Rotating when the agent pauses." with Cancel alone.
    let wait = helpers.isEmpty || !(ruleBesidesOwnGit == nil || SafePointRule.isBusyInput(ruleBesidesOwnGit)) ? rule : .cliHelpersRunning(helpers)
    guard let wait else { return .start(plan, isForced: isForced) }
    return .waiting(phase: .awaitingSafePoint, plan: plan, wait: wait, isForced: isForced)
  }
}
