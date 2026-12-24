import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation

/// Why a session moves to another account (core-three §6, AP-8): the identity banner's reason and the
/// rotation's.
public enum FailoverCause: Sendable, Equatable {
  /// At a hard limit (Keep working, or Hand Off on the limit banner).
  case limit(subject: String, window: UsageLimitWindow)
  /// Near the limit: the trigger's reason, "Claude 5-hour usage 91%".
  case nearLimit(String)
  /// Rotate To…, or a Hand Off with no limit in view.
  case owner

  /// "Claude 5-hour limit", "Claude 5-hour usage 91%", "Rotate To".
  public var text: String {
    switch self {
    case .limit(let subject, let window): "\(subject) \(window.label) limit"
    case .nearLimit(let reason): reason
    case .owner: "Rotate To"
    }
  }

  public var rotationReason: RotationReason {
    switch self {
    case .limit: .usageLimit
    case .nearLimit: .usageNear
    case .owner: .owner
    }
  }

  /// review-f5 MF1: an early handoff's cause is over once an exact reading shows the session's account
  /// below every line — its window reset. A missing reading (usage off, a missed poll, a 429 backoff, a
  /// wake) says nothing about the window, so it never ends the cause: the wait deadline bounds the move
  /// (review-f5d S-b, product default PQ3). At the limit it is not over: the move goes on with a
  /// Corc-built handoff (MF2).
  public static func isNearLimitOver(_ verdict: PreemptiveVerdict) -> Bool {
    switch verdict {
    case .quiet(.belowThresholds): true
    case .quiet(.usageOff), .quiet(.noExactUsage), .quiet(.off), .quiet(.limitBlocked), .handled, .noTarget, .offer,
      .handOffAtNextPause:
      false
    }
  }
}

/// Who writes the handoff of a move (A1, fold B): an agent that can't run a turn — at its limit, or with
/// its context full — gets a Corc-built one, and nothing is typed into it; any other agent writes its
/// own at its next pause. Rotate To and Hand Off share this rule.
public enum FailoverHandoff {
  public static func origin(for state: AgentInputState?) -> HandoffOrigin {
    switch state {
    case .limitBlocked?, .contextExhausted?: .commandOSBuilt
    default: .agentWritten
    }
  }
}

/// One usage move, or one Rotate To another account (F5 #1, #3).
public struct FailoverMove: Sendable, Equatable {
  public let agent: AgentID
  public let pane: UUID
  public let from: Subscription
  public let target: FailoverTarget
  public let handoff: HandoffOrigin
  public let cause: FailoverCause
  /// Keep working, or the automatic early handoff: the rotation's own trigger runs it (`UsagePressure`), so
  /// every loop-guard hold applies (I16). An owner's move goes through `rotate(to:…)`.
  public let isAutomatic: Bool
  /// Rotate To another account: the owner picked the account, so no room check holds it (F5 #4).
  public let checksRoom: Bool
  /// The cell's name before the move, for the identity banner: "claude·personal·opus 2".
  public let predecessorName: String

  public init(
    agent: AgentID, pane: UUID, from: Subscription, target: FailoverTarget, handoff: HandoffOrigin,
    cause: FailoverCause, isAutomatic: Bool, checksRoom: Bool = true, predecessorName: String
  ) {
    self.agent = agent
    self.pane = pane
    self.from = from
    self.target = target
    self.handoff = handoff
    self.cause = cause
    self.isAutomatic = isAutomatic
    self.checksRoom = checksRoom
    self.predecessorName = predecessorName
  }

  public var rotationTarget: RotationTarget {
    RotationTarget(account: target.subscription, model: target.model)
  }

  /// What the rotation's trigger gets for an automatic move: a move with a Corc-built handoff runs as
  /// the limit trigger (no notice, forced), an agent-written early handoff as the near one.
  public var pressure: UsagePressure {
    if case .nearLimit = cause, handoff == .agentWritten { return .near(rotationTarget) }
    return .limit(rotationTarget)
  }

  /// The reason the move's rotation runs with: an automatic move's comes from its trigger, an owner's from
  /// its cause.
  public var rotationReason: RotationReason {
    guard isAutomatic else { return cause.rotationReason }
    if case .near = pressure { return .usageNear }
    return .usageLimit
  }

  /// review-f5 MF2: an agent-written move whose pane can no longer run a turn (it hit its limit, or its
  /// context filled, while the move waited for a pause) goes with a Corc-built handoff instead — for
  /// Keep working, with the limit as its `cause` (review-f5d S-a).
  public func withBuiltHandoff(cause: FailoverCause? = nil) -> FailoverMove {
    FailoverMove(
      agent: agent, pane: pane, from: from, target: target, handoff: .commandOSBuilt, cause: cause ?? self.cause,
      isAutomatic: isAutomatic, checksRoom: checksRoom, predecessorName: predecessorName)
  }
}

/// How F5 stops a started move that is not running (review-f5 MF1, MF3), step by step in order.
public enum FailoverStopStep: Sendable, Equatable {
  /// The owner's move withdrawn (`RotationCoordinator.withdraw`): its request is dropped, and a run that
  /// began for it rolls back. Not the pane's Cancel: an owner's Rotate Now sent meanwhile goes on, and the
  /// episode is not held (review-f5d round 3 LOW-2).
  case cancelRequest
  /// The rotation's own trigger (`UsagePressure`) is cleared.
  case clearTrigger
  /// review-f5d S-c: a run the rotation already began for the move rolls back as cancelled. Granted, it
  /// shows its safe-point wait until it spins up (it builds the handoff first), so a trigger cleared alone
  /// would leave it going: a move after F5 said the session stayed.
  case interruptRun
}

extension FailoverMove {
  /// The owner's move: withdrawn. An automatic one: its trigger cleared, and its run interrupted when one
  /// began (review-f5d S-c).
  public var stopSteps: [FailoverStopStep] {
    isAutomatic ? [.clearTrigger, .interruptRun] : [.cancelRequest]
  }
}

/// One started move, as its rotation's statuses show it (F5 #1): it moved, or it ended without moving and
/// why. A handoff request held at the write is neither: the rotation goes back to waiting for its pause.
public struct FailoverRun: Sendable, Equatable {
  /// A move whose rotation showed nothing of it by then did not start: after its start, after a rebuild
  /// (a new plan), and after the minimum notice ended (review-f5d SF-1, SF-2).
  public static let startDeadline: TimeInterval = 30
  public static let didNotStart = "the move didn't start"
  /// Settings ▸ Automation's longest minimum notice (SettingsCore `AutomationRanges.noticeMinutes`): a
  /// notice's end read from a wall clock that jumped is held to it.
  public static let longestNotice: TimeInterval = 30 * 60
  /// A move waiting for its pause holds its target's line (one move at a time, A15); by then it gives the
  /// line up (review-f5 MF1). As long as the rotation waits for a handoff. It counts from the end of the
  /// minimum notice (review-f5d M2, product default PQ1), and again from each return to waiting (M1).
  public static let waitDeadline = RotationCoordinator.handoffDeadline
  public static let didNotPause = "the session didn't pause for the handoff within 10 min"

  public enum End: Sendable, Equatable {
    case moved
    case stayed(String)
  }

  public let startedAt: Date
  /// The start on a monotonic clock: the deadlines count from it, so a wall clock set back can't hold
  /// them off (review-f5 S8).
  public let startedUptime: TimeInterval
  public let isAutomatic: Bool
  /// The move's rotation reason: a pending, waiting or running status of another reason is another
  /// rotation's.
  public private(set) var reason: RotationReason
  /// A status of this run came: before it, a rollback or a Done is an older rotation's (the limit hit's
  /// rollback can land after the move started, B3).
  public private(set) var hasBegun = false
  /// The rotation is in a running phase: it ends by itself (moved, rolled back, or back to waiting when
  /// the injector held its handoff request), and nothing stops it from the outside. Otherwise the move
  /// only waits for its pause.
  public private(set) var isRunning = false
  /// Since when (monotonic) the move waits at its safe point: nil in the minimum notice and while it runs.
  public private(set) var waitingSince: TimeInterval?
  /// By when (monotonic) a status of this move must come: `startDeadline` after its start or a rebuild, or
  /// after its minimum notice ends. nil once it waits at its safe point or runs: those deadlines take over.
  public private(set) var statusDue: TimeInterval?

  public init(startedAt: Date, uptime: TimeInterval, isAutomatic: Bool, reason: RotationReason) {
    self.startedAt = startedAt
    startedUptime = uptime
    self.isAutomatic = isAutomatic
    self.reason = reason
    statusDue = uptime + Self.startDeadline
  }

  /// `status` came at `wall`, and at `now` on the monotonic clock `checking` is given.
  public func noting(
    _ status: RotationStatus, previous: RotationStatus, at wall: Date, uptime now: TimeInterval
  ) -> (run: FailoverRun, end: End?) {
    var next = self
    if let off = status.automationOff { return (next, .stayed(Self.reason(off))) }
    let isThisMove = status.reason == reason
    if status.phase.isRunning || status.phase == .awaitingSafePoint {
      guard isThisMove else { return (next, nil) }
      next.hasBegun = true
      next.statusDue = nil
      // A held handoff write sends the run back to waiting, with no rollback (review-f5d M1): the move
      // can be stopped again, and its wait starts over.
      next.isRunning = status.phase.isRunning
      next.waitingSince = next.isRunning ? nil : (waitingSince ?? now)
      if status.wait == .sessionEnded { return (next, .stayed(Self.reason(RotationWait.sessionEnded.description))) }
      return (next, nil)
    }
    if status.phase == .pending, let wait = status.wait {
      guard isThisMove else { return (next, nil) }
      // The minimum notice before an automatic early handoff (PF14) is the one wait that ends by itself.
      // Once it ended, the move's wait must show: a pane no longer observed never ends it (review-f5d SF-2).
      if case .notice(let until) = wait {
        next.hasBegun = true
        next.statusDue = now + min(max(0, until.timeIntervalSince(wall)), Self.longestNotice) + Self.startDeadline
        return (next, nil)
      }
      return (next, .stayed(Self.reason(wait.description)))
    }
    guard hasBegun else { return (next, nil) }
    if status.phase == .rotated, previous.phase != .rotated { return (next, .moved) }
    if status.phase == .rolledBack, previous.phase != .rolledBack, let rollback = status.lastRollback {
      return (next, .stayed(Self.reason(rollback.description)))
    }
    // The wait ended with no run (review-f5d L1): `nominal`, or `rolledBack` with no rollback shown when a
    // held write came before. Cancel leaves no rollback: the owner's request is gone. An automatic move
    // goes there when Rotation was turned off or the session opted out (review-f5 S2).
    if status.phase == .nominal || status.phase == .rolledBack && status.lastRollback == nil {
      return (next, .stayed(isAutomatic ? Self.reason(RotationWait.rotationOff.description) : RotationRollback.cancelled.description))
    }
    return (next, nil)
  }

  /// The deadlines: no status of this move by `statusDue`, or `waitDeadline` spent waiting for its pause.
  public func checking(atUptime now: TimeInterval) -> End? {
    if let statusDue, now >= statusDue { return .stayed(Self.didNotStart) }
    guard let waitingSince else { return nil }
    return now - waitingSince >= Self.waitDeadline ? .stayed(Self.didNotPause) : nil
  }

  /// How a move whose rotation said Done ended, by the journal's active generation (review-f5 S9): on the
  /// target, moved; on another account, another rotation took over first. A journal that can't be read now
  /// doesn't undo the Done: moved.
  public static func confirmedEnd(activeAccount: Subscription?, target: Subscription) -> End {
    guard let activeAccount, activeAccount != target else { return .moved }
    return .stayed(anotherTookOver)
  }

  public static let anotherTookOver = "another rotation took over first"

  /// The same run, sent again at `now` as a new plan with `reason` (MF2: built at a limit; review-f5d
  /// S-a: Keep working's limit move). Its wait is the new plan's, so the old one's clock stops: the plan's
  /// first waiting status starts its own, and one must come within `startDeadline` (SF-1).
  func rebuilt(reason: RotationReason, uptime now: TimeInterval) -> FailoverRun {
    var next = self
    next.reason = reason
    next.waitingSince = nil
    next.statusDue = now + Self.startDeadline
    return next
  }

  /// A rotation's words as the limit banner's "The handoff didn't finish: <reason>." takes them: no
  /// closing period.
  public static func reason(_ text: String) -> String {
    var trimmed = text.trimmingCharacters(in: .whitespaces)
    while trimmed.hasSuffix(".") { trimmed.removeLast() }
    return trimmed
  }
}
