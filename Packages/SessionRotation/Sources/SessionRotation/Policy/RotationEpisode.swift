import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation

/// One stretch of "a rotation is due" for the current generation: from the first observation with a
/// trigger until no trigger is left or the generation changes. Owner clicks hold for the episode.
public struct RotationEpisode: Sendable, Equatable {
  /// When the pending banner first showed; the minimum notice counts from here.
  public let pendingSince: Date?
  /// Not Now or Cancel: hold until the forced threshold.
  public let isHeldByOwner: Bool
  /// Rotate Anyway: the background processes the banner named at the click no longer hold this episode; any other process, and the git index lock, still do (corc4's ruling on
  /// review-f3 M3). Each by its identity, its kind, pid and start time (lane-mark10 item 7): a pid a new process reuses is another process, and holds. Never git: a passed
  /// process that execs into git keeps its pid and start time, and holds as git always does (`passes`). Not Now and Cancel take the pass back.
  public let overriddenProcesses: Set<ProtectedOperation.Identity>
  /// Rotate Anyway on the sub-agents banner: the teammates, sub-agents and scheduled tasks it named at the
  /// click no longer hold this episode. More of any kind than that holds again (review-install S1). Not Now
  /// and Cancel take the pass back.
  public let overriddenDependents: SessionDependents?
  /// The CLI's own hooks or other helpers a run went back for, as they still ran when its wait for them ended (lane-mark4 item 1): the safe point holds while the newest scan still
  /// lists one (`RotationObservation.cliHelpers`) that Rotate Anyway did not pass. Not Now and Cancel take it back, as they take the passes.
  public internal(set) var heldHelpers: [ProtectedOperation]

  public init(
    pendingSince: Date? = nil, isHeldByOwner: Bool = false, overriddenProcesses: Set<ProtectedOperation.Identity> = [],
    overriddenDependents: SessionDependents? = nil, heldHelpers: [ProtectedOperation] = []
  ) {
    self.pendingSince = pendingSince
    self.isHeldByOwner = isHeldByOwner
    self.overriddenProcesses = overriddenProcesses
    self.overriddenDependents = overriddenDependents
    self.heldHelpers = heldHelpers
  }

  public static let none = RotationEpisode()

  func starting(at now: Date) -> RotationEpisode {
    pendingSince == nil
      ? RotationEpisode(
        pendingSince: now, isHeldByOwner: isHeldByOwner, overriddenProcesses: overriddenProcesses,
        overriddenDependents: overriddenDependents, heldHelpers: heldHelpers)
      : self
  }

  /// A run went back for `helpers`, the CLI's own, that still ran when its wait for them ended: they hold the safe point until they end (lane-mark4 item 1).
  func holding(helpers: [ProtectedOperation]) -> RotationEpisode {
    var next = self
    next.heldHelpers = helpers
    return next
  }

  /// What of `heldHelpers` still holds: each one the newest scan still lists (`cliHelpers`), but those Rotate Anyway passed. The mark never passes one.
  func helpersStillHolding(in cliHelpers: [ProtectedOperation]) -> [ProtectedOperation] {
    heldHelpers.filter { helper in
      guard cliHelpers.contains(helper) else { return false }
      return !passes(helper)
    }
  }

  /// What the CLI started between the agent's turns that the newest scan lists (`cliHelpers`), but those Rotate Anyway passed (lane-mark11 item 3): it holds the safe point before
  /// any request, as the agent's work does, in the hook's words. A server the CLI restarted between turns that never ends holds until that click, at the mark too. Git holds as git.
  func betweenTurnsHolding(in cliHelpers: [ProtectedOperation]) -> [ProtectedOperation] {
    cliHelpers.filter { $0.cliOwn == .betweenTurns && !$0.isGit && !passes($0) }
  }

  /// Whether Rotate Anyway passed `operation` this episode: the very process its banner named, by identity, and never git (lane-mark10 item 7).
  public func passes(_ operation: ProtectedOperation) -> Bool {
    operation.kind == .process && operation.pid != nil && !operation.isGit && overriddenProcesses.contains(operation.identity)
  }

  func applying(_ command: OwnerCommand) -> RotationEpisode {
    switch command {
    case .notNow, .cancel:
      // He thought again: both Rotate Anyway passes go with it (review-hold MUST, corc's ruling). A rotation
      // that is forced later — Cancel does not hold a forced one — asks on its banner again, and never ends
      // his teammates or his processes on a pass he took back.
      RotationEpisode(pendingSince: pendingSince, isHeldByOwner: true)
    case .rotateAnyway, .rotateNow, .startFreshSession, .tryAgain:
      self
    }
  }

  /// Rotate Anyway, clicked while `operations` held the rotation: their processes no longer hold it.
  func overriding(_ operations: [ProtectedOperation]) -> RotationEpisode {
    let passed = operations.filter { $0.kind == .process && $0.pid != nil && !$0.isGit }.map(\.identity)
    return RotationEpisode(
      pendingSince: pendingSince, isHeldByOwner: isHeldByOwner, overriddenProcesses: overriddenProcesses.union(passed),
      overriddenDependents: overriddenDependents, heldHelpers: heldHelpers)
  }

  /// Rotate Anyway, clicked on the banner that named `dependents`: that many of each kind no longer hold.
  func overriding(_ dependents: SessionDependents) -> RotationEpisode {
    RotationEpisode(
      pendingSince: pendingSince, isHeldByOwner: isHeldByOwner, overriddenProcesses: overriddenProcesses,
      overriddenDependents: dependents, heldHelpers: heldHelpers)
  }

  /// What still holds of `dependents`: all of them, unless Rotate Anyway passed at least that many of each kind.
  func holding(_ dependents: SessionDependents) -> SessionDependents? {
    dependents.exceeds(overriddenDependents) ? dependents : nil
  }
}

/// What keeps automatic rotation from looping or retrying forever (I16, plan §4). Manual rotation
/// (Rotate Now, Start Fresh Session, Rotate To…) is never held by these.
public struct RotationGuards: Sendable, Equatable {
  /// Start times of automatic rotations and usage moves, for the hourly cap.
  public let automaticStarts: [Date]
  /// Failed rotations in a row.
  public let consecutiveFailures: Int
  /// "You typed in this session — rotation stopped": automatic rotation waits for Try Again.
  public let isStoppedByUser: Bool
  /// The first live reading of the current generation, when it is a successor: at or above the
  /// pending threshold, the handoff was large and automatic rotation holds.
  public let successorFirstFraction: Double?
  /// The generation that first reading belongs to; the hold applies to that generation only.
  public let successorFirstGeneration: Generation?
  /// Rollbacks the run follows with a try of its own — the agent started another turn on its own: a Codex goal
  /// (C0b2 R5) or a turn Claude started for a finished background task (V1h V2) or a scheduled one (a cron or
  /// `/loop` fire, an auto-continuation: V1j, review-cl3b SHOULD-2); or work started during the handoff
  /// (`ownHoldWords`, lane-proc R1) — counted together, in this rotation episode: a won
  /// rotation, Try Again, Cancel and an episode that closed on a live reading each start it over (review-cl1b LOW-1); other
  /// rollbacks in between don't. Each cost a handoff turn; at `goalRollbacksBeforeHold` every rotation,
  /// Chase's own too, holds until Try Again (`retryHold`). Before, a background task's rollback never counted,
  /// and Chase's own rotation re-ran a handoff turn for every one of a Monitor's events.
  public let goalRollbacks: Int
  /// The latest of those rollbacks was a turn Claude started: the hold says so in its own words.
  public let isLastOwnTurnABackgroundTask: Bool
  /// Work that started during the handoff counts in `goalRollbacks` too (lane-proc R1): background processes no
  /// banner had named (`backgroundProcessesStarted`), or teammates, sub-agents and scheduled tasks
  /// (`dependentsStarted`). The run goes back and tries again by itself after each, so they share the one bound.
  /// This is the hold's words when the latest counted rollback has words of its own — one of those, or the
  /// session's own work after its handoff (`keptWorkingAfterHandoff`, Q121); nil for any other own turn.
  public let ownHoldWords: RotationWait?

  public init(
    automaticStarts: [Date] = [], consecutiveFailures: Int = 0, isStoppedByUser: Bool = false,
    successorFirstFraction: Double? = nil, successorFirstGeneration: Generation? = nil, goalRollbacks: Int = 0,
    isLastOwnTurnABackgroundTask: Bool = false, ownHoldWords: RotationWait? = nil
  ) {
    self.automaticStarts = automaticStarts
    self.consecutiveFailures = consecutiveFailures
    self.isStoppedByUser = isStoppedByUser
    self.successorFirstFraction = successorFirstFraction
    self.successorFirstGeneration = successorFirstGeneration
    self.goalRollbacks = goalRollbacks
    self.isLastOwnTurnABackgroundTask = isLastOwnTurnABackgroundTask
    self.ownHoldWords = ownHoldWords
  }

  static let goalRollbacksBeforeHold = 2
  /// Rollbacks in a row after which an owner's click at the mark pauses for Try Again too (`RotationTriggerPolicy`, review-holds round 4, R4c): the mark passes the pause above for it
  /// only until then.
  static let markRollbacksBeforeHold = 3

  /// The run went back and tried again by itself this often: rotation waits for Try Again.
  var isHeldForGoal: Bool { goalRollbacks >= Self.goalRollbacksBeforeHold }

  /// That hold, in the latest counted rollback's own words; nil below the count. It holds EVERY plan, also in a
  /// session that can't run a turn — full, or at its usage limit (b6's ruling of 2026-10-11, which replaces
  /// review-cx3 L1's gate). Such a session does start turns, and they fail at once: a teammate's idle notice, a
  /// finished background task, a cron or `/loop` fire; and a process needs no turn to start. Gated on "the agent
  /// can run a turn", a full session started a fresh session for every such rollback, with no hold — for the
  /// owner's own request without even the hourly cap (review-proc MUST-1, P3). L1's intent stands another way:
  /// Start Fresh Session is the owner's own try and starts this count over (`RotationCoordinator.apply`).
  var retryHold: RotationWait? {
    guard isHeldForGoal else { return nil }
    if let ownHoldWords { return ownHoldWords }
    return isLastOwnTurnABackgroundTask ? .backgroundTasksKeepWorking : .goalKeepsWorking
  }

  /// The hold's own words for a rollback over work that started during the handoff, or over the session's own
  /// work after its handoff (Q121); nil for any other rollback.
  static func ownHoldWords(for rollback: RotationRollback) -> RotationWait? {
    switch rollback {
    case .backgroundProcessesStarted(let operations): .processesKeepStarting(operations)
    case .cliHelpersStillRunning(let helpers): .cliHelpersKeepRunning(helpers)
    case .dependentsStarted(let dependents): .dependentsKeepStarting(dependents)
    case .keptWorkingAfterHandoff: .keptWorkingAfterHandoff
    default: nil
    }
  }

  /// The large-handoff fraction when it belongs to `generation`.
  func firstFraction(of generation: Generation) -> Double? {
    successorFirstGeneration == generation ? successorFirstFraction : nil
  }

  public static let none = RotationGuards()

  static let hour: TimeInterval = 60 * 60

  func startsInLastHour(before now: Date) -> Int {
    automaticStarts.filter { now.timeIntervalSince($0) < Self.hour }.count
  }

  func recordingStart(at now: Date) -> RotationGuards {
    RotationGuards(
      automaticStarts: automaticStarts.filter { now.timeIntervalSince($0) < Self.hour } + [now],
      consecutiveFailures: consecutiveFailures, isStoppedByUser: isStoppedByUser,
      successorFirstFraction: successorFirstFraction, successorFirstGeneration: successorFirstGeneration,
      goalRollbacks: goalRollbacks, isLastOwnTurnABackgroundTask: isLastOwnTurnABackgroundTask,
      ownHoldWords: ownHoldWords)
  }

  /// The start at `time` was no try after all (CX8d: the owner's toggle ended it). Nothing else moves.
  func forgettingStart(at time: Date?) -> RotationGuards {
    guard let time, let index = automaticStarts.lastIndex(of: time) else { return self }
    var starts = automaticStarts
    starts.remove(at: index)
    return RotationGuards(
      automaticStarts: starts, consecutiveFailures: consecutiveFailures, isStoppedByUser: isStoppedByUser,
      successorFirstFraction: successorFirstFraction, successorFirstGeneration: successorFirstGeneration,
      goalRollbacks: goalRollbacks, isLastOwnTurnABackgroundTask: isLastOwnTurnABackgroundTask,
      ownHoldWords: ownHoldWords)
  }

  func recordingRollback(_ rollback: RotationRollback) -> RotationGuards {
    // A Claude turn still running at a look counts with them (review-cl4 3e): each try may cost a handoff turn
    // and a launch, so the second in a row holds until Try Again, in Claude's words.
    // The session's own work after its handoff is one too (Q121), in its own words.
    let isOwnTurn = rollback == .turnStartedOnItsOwn || rollback == .backgroundTaskTurn || rollback == .turnStillRunning
      || rollback == .keptWorkingAfterHandoff
    // Work that started during the handoff counts with them (lane-proc R1): the run retries by itself after it
    // too, and each try costs a handoff turn and a fresh session.
    let words = Self.ownHoldWords(for: rollback)
    let isRetried = isOwnTurn || words != nil
    return RotationGuards(
      automaticStarts: automaticStarts,
      consecutiveFailures: rollback.countsAsFailure ? consecutiveFailures + 1 : consecutiveFailures,
      isStoppedByUser: isStoppedByUser || rollback.isOwnersInput,
      successorFirstFraction: successorFirstFraction, successorFirstGeneration: successorFirstGeneration,
      goalRollbacks: isRetried ? goalRollbacks + 1 : goalRollbacks,
      isLastOwnTurnABackgroundTask: isOwnTurn ? rollback != .turnStartedOnItsOwn : isLastOwnTurnABackgroundTask,
      ownHoldWords: isRetried ? words : ownHoldWords)
  }

  /// A rotation finished: a new generation starts with no failures and no first reading yet.
  func recordingSuccess() -> RotationGuards {
    RotationGuards(automaticStarts: automaticStarts)
  }

  func clearingPause() -> RotationGuards {
    RotationGuards(
      automaticStarts: automaticStarts, successorFirstFraction: successorFirstFraction,
      successorFirstGeneration: successorFirstGeneration)
  }

  /// The rotation episode ended (Cancel, or no rotation is due on a live reading): its own-turn rollbacks no longer
  /// count. Two unrelated background tasks hours apart are no loop (review-cl1b LOW-1).
  func endingEpisode() -> RotationGuards {
    RotationGuards(
      automaticStarts: automaticStarts, consecutiveFailures: consecutiveFailures, isStoppedByUser: isStoppedByUser,
      successorFirstFraction: successorFirstFraction, successorFirstGeneration: successorFirstGeneration)
  }

  func withSuccessorFirstFraction(_ fraction: Double, of generation: Generation) -> RotationGuards {
    RotationGuards(
      automaticStarts: automaticStarts, consecutiveFailures: consecutiveFailures,
      isStoppedByUser: isStoppedByUser, successorFirstFraction: fraction, successorFirstGeneration: generation,
      goalRollbacks: goalRollbacks, isLastOwnTurnABackgroundTask: isLastOwnTurnABackgroundTask,
      ownHoldWords: ownHoldWords)
  }
}
