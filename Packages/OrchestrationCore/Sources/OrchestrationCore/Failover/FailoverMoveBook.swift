import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation

/// Every move Corc was asked for (core-three F5, A15, I12, I23): `MoveQueue` runs them one at a time
/// per target, each after a fresh check, and each target's batch ends in one notification that names every
/// change. Pure: the App keeps the value and replaces it with each answer.
public struct FailoverMoveBook: Sendable, Equatable {
  public private(set) var queue = MoveQueue<AgentID>()
  /// The moves asked for or running, by agent.
  public private(set) var moves: [AgentID: FailoverMove] = [:]
  /// The started moves.
  public private(set) var runs: [AgentID: FailoverRun] = [:]
  /// Each finished move's line for its batch's notification, until the batch drains.
  private var lines: [AgentID: String] = [:]
  /// The owner's last move of each agent that the rotation rolled back or held: its Try Again runs it again (`retrying`).
  private var retriable: [AgentID: FailoverMove] = [:]

  public init() {}

  /// Whether `agent` has a move asked for or running.
  public func isAsked(_ agent: AgentID) -> Bool { moves[agent] != nil }

  /// Asks for `move`. A second ask for the same agent keeps the first.
  public func asking(_ move: FailoverMove) -> FailoverMoveBook {
    guard moves[move.agent] == nil else { return self }
    var next = self
    next.retriable[move.agent] = nil
    next.moves[move.agent] = move
    next.queue = queue.requesting(move.agent, to: move.target.subscription)
    return next
  }

  /// The agents whose turn may have come: first in line for a target nothing runs to.
  public var nextInLine: [AgentID] {
    queue.waiting.compactMap { target, line in queue.running[target] == nil ? line.first : nil }
      .sorted { $0.uuid.uuidString < $1.uuid.uuidString }
  }

  /// `agent`'s turn: the fresh check made now (`refusal` nil = the target still has room) on a reading
  /// taken at `usageObservedAt`. A Rotate To another account skips the room check. `uptime` is now on a
  /// monotonic clock, for the run's deadlines.
  public func starting(
    _ agent: AgentID, refusal: TargetRefusal?, usageObservedAt: Date?, at now: Date, uptime: TimeInterval
  ) -> (book: FailoverMoveBook, answer: MoveStart<AgentID>) {
    guard let move = moves[agent] else { return (self, .notQueued) }
    let checked = move.checksRoom ? (refusal, usageObservedAt) : (nil, now)
    var next = self
    let (queue, answer) = queue.start(
      agent, to: move.target.subscription, refusal: checked.0, usageObservedAt: checked.1)
    next.queue = queue
    switch answer {
    case .start:
      next.runs[agent] = FailoverRun(
        startedAt: now, uptime: uptime, isAutomatic: move.isAutomatic, reason: move.rotationReason)
    case .targetRefused(let refusal):
      next.moves[agent] = nil
      next.lines[agent] = Self.stayedLine(move, reason: "\(move.target.name): \(refusal.text)")
    case .waitBehind, .waitForFreshUsage, .notQueued:
      break
    }
    return (next, answer)
  }

  /// headed-1107d F3, F4: the rotation's Try Again ran the owner's usage move that ended without moving — a run of
  /// `agent` began with that move's reason, and no move of the agent is asked. It is that move again: its end says the
  /// move's own cause and goes in its target's batch, one notification. Any other run of the agent ends the chance.
  /// Only a usage reason tells it for sure: a Rotate To's `owner` is also every Rotate Now's.
  public func retrying(_ agent: AgentID, status: RotationStatus, at now: Date, uptime: TimeInterval) -> FailoverMoveBook {
    guard moves[agent] == nil, let move = retriable[agent], status.phase.isRunning || status.phase == .awaitingSafePoint
    else { return self }
    var next = self
    next.retriable[agent] = nil
    guard status.reason == move.rotationReason, move.rotationReason == .usageLimit || move.rotationReason == .usageNear
    else { return next }
    let asked = next.asking(move)
    let (started, answer) = asked.starting(agent, refusal: nil, usageObservedAt: now, at: now, uptime: uptime)
    guard answer != .start else { return started }
    // The rotation runs it already: behind another move to the same target, it only shares that batch (review-handoff F3).
    var alongside = asked
    alongside.queue = asked.queue.joining(agent, to: move.target.subscription)
    alongside.runs[agent] = FailoverRun(startedAt: now, uptime: uptime, isAutomatic: move.isAutomatic, reason: move.rotationReason)
    return alongside
  }

  /// A status of `agent`'s rotation, as F3 applied it at `wall`, and at `uptime` on the monotonic clock
  /// `starting` was given. The end of a started move, if this is it.
  public func noting(
    _ status: RotationStatus, previous: RotationStatus, of agent: AgentID, at wall: Date, uptime: TimeInterval
  ) -> (book: FailoverMoveBook, end: FailoverRun.End?) {
    guard let run = runs[agent] else { return (self, nil) }
    var next = self
    let (watched, end) = run.noting(status, previous: previous, at: wall, uptime: uptime)
    next.runs[agent] = watched
    // Only the rotation's own rollback leaves a stopped plan for Try Again — rolled back, or its retry hold after a second
    // rollback, whose banner offers Try Again too (review-handoff2 M1); a move Corc stopped (a deadline, a lapse) leaves
    // none (review-handoff F1).
    let isOwnRollback = status.phase == .rolledBack && status.lastRollback != nil
    let isRetryHold = status.phase == .pending && RotationBanners.isRetryHold(status.wait)
    if case .stayed? = end, isOwnRollback || isRetryHold, let move = moves[agent], !move.isAutomatic {
      next.retriable[agent] = move
    }
    return (next, end)
  }

  /// review-f5 MF1, MF3: the moves that no longer apply — `why` names it (the pane left, the limit cleared,
  /// the account is no longer near its limit). An asked move leaves the line; a started one that is not
  /// running is the caller's to stop (Cancel, or the trigger cleared) and end as stayed. A running move
  /// is never stopped here: it ends by itself.
  public func lapsed(
    by why: (FailoverMove) -> String?
  ) -> (book: FailoverMoveBook, started: [(agent: AgentID, reason: String)]) {
    var next = self
    var started: [(agent: AgentID, reason: String)] = []
    for (agent, move) in moves.sorted(by: { $0.key.uuid.uuidString < $1.key.uuid.uuidString }) {
      guard runs[agent]?.isRunning != true, let reason = why(move) else { continue }
      if runs[agent] == nil {
        next = next.withdrawing(agent)
      } else {
        started.append((agent, reason))
      }
    }
    return (next, started)
  }

  /// review-f5 MF2: the started, not running, agent-written moves whose pane can't run a turn any more.
  public func needingBuiltHandoff(state: (FailoverMove) -> AgentInputState?) -> [AgentID] {
    moves.filter { agent, move in
      guard let run = runs[agent], !run.isRunning, move.handoff == .agentWritten else { return false }
      return FailoverHandoff.origin(for: state(move)) == .commandOSBuilt
    }.map(\.key).sorted { $0.uuid.uuidString < $1.uuid.uuidString }
  }

  /// `agent`'s move goes with a Corc-built handoff, sent again at `uptime`; its run waits on with the
  /// rebuilt move's reason.
  public func rebuilding(_ agent: AgentID, uptime: TimeInterval) -> FailoverMoveBook {
    guard let move = moves[agent], let run = runs[agent], !run.isRunning else { return self }
    var next = self
    let rebuilt = move.withBuiltHandoff()
    next.moves[agent] = rebuilt
    next.runs[agent] = run.rebuilt(reason: rebuilt.rotationReason, uptime: uptime)
    return next
  }

  /// review-f5d S-a: Keep working decided at the limit of `limitMove`'s pane while the session's own move
  /// waits there — asked, or started and waiting for its pause (an early handoff whose turn hit the limit).
  /// That move goes on as the limit move: the limit's cause (so its end reaches the limit banner), a
  /// Corc-built handoff, and its run, sent again at `uptime`, follows the new reason. Its target and
  /// its owner stay. nil when there is no such move: none asked, another pane's, or one whose rotation runs.
  public func upgrading(to limitMove: FailoverMove, uptime: TimeInterval) -> FailoverMoveBook? {
    let agent = limitMove.agent
    guard let move = moves[agent], move.pane == limitMove.pane, runs[agent]?.isRunning != true else { return nil }
    var next = self
    let upgraded = move.withBuiltHandoff(cause: limitMove.cause)
    next.moves[agent] = upgraded
    if let run = runs[agent] { next.runs[agent] = run.rebuilt(reason: upgraded.rotationReason, uptime: uptime) }
    return next
  }

  /// The started moves past a deadline, `now` on the monotonic clock `starting` was given.
  public func overdue(atUptime now: TimeInterval) -> [(agent: AgentID, end: FailoverRun.End)] {
    runs.compactMap { agent, run in run.checking(atUptime: now).map { (agent, $0) } }
      .sorted { $0.agent.uuid.uuidString < $1.agent.uuid.uuidString }
  }

  /// `agent`'s started move ended at `time`. `successorName` is the cell's new name after a move. The
  /// notification names the account and the time (§6 "Notifications"), and what the fresh session did not keep
  /// (`note`, `RotationStatus.launchNote`: bypass permissions on another account, review-rq delta L5).
  public func finishing(
    _ agent: AgentID, end: FailoverRun.End, successorName: String?, at time: Date, timeText: LimitTimeText = LimitTimeText(),
    note: String? = nil
  ) -> FailoverMoveBook {
    guard let move = moves[agent], runs[agent] != nil else { return self }
    var next = self
    next.moves[agent] = nil
    next.runs[agent] = nil
    let didMove = end == .moved
    next.queue = queue.finishing(agent, to: move.target.subscription, didMove: didMove, at: time)
    switch end {
    case .moved:
      let line = "\(move.predecessorName) → \(successorName ?? move.target.name) at \(timeText.time(time)) (\(move.cause.text))"
      next.lines[agent] = [line, note].compactMap { $0 }.joined(separator: " ")
    case .stayed(let reason):
      next.lines[agent] = Self.stayedLine(move, reason: reason)
    }
    return next
  }

  /// `agent` no longer wants its move (its limit cleared, the pane closed, the offer's window ended). A
  /// started move is not stopped here: it ends with `finishing`.
  public func withdrawing(_ agent: AgentID) -> FailoverMoveBook {
    guard runs[agent] == nil, moves[agent] != nil else { return self }
    var next = self
    next.moves[agent] = nil
    next.queue = queue.withdrawing(agent)
    return next
  }

  /// One notification per target whose line emptied, naming every change in it (I12, I23).
  public func drainingNotices(targetNames: [Subscription: String]) -> (book: FailoverMoveBook, notices: [FailoverNotice]) {
    var next = self
    let (queue, batches) = queue.drainingBatches()
    next.queue = queue
    let notices = batches.map { batch -> FailoverNotice in
      let agents = batch.moved + batch.stayed
      let body = agents.compactMap { next.lines.removeValue(forKey: $0) }.joined(separator: "\n")
      let name = targetNames[batch.target] ?? batch.target.label
      return FailoverNotice(title: batch.title(targetName: name), body: body)
    }
    return (next, notices)
  }

  /// "claude·personal·opus 3 stayed: Codex: 5-hour usage 80% — needs below 75%".
  static func stayedLine(_ move: FailoverMove, reason: String) -> String {
    "\(move.predecessorName) stayed: \(reason)"
  }
}

/// A batch's notification (agent-notice category).
public struct FailoverNotice: Sendable, Equatable {
  public let title: String
  public let body: String
}
