import Foundation

/// What `MoveQueue.start` answers for one agent.
public enum MoveStart<Agent: Hashable & Sendable>: Sendable, Equatable {
  /// Go: this agent's move to the target runs now.
  case start
  /// Another agent's move to the same target runs, or is first in line; this one waits its turn.
  case waitBehind(Agent)
  /// The fresh check before the start refused the target: the agent left the line and falls back to
  /// waiting for its reset.
  case targetRefused(TargetRefusal)
  /// The check found room, but on a reading from before the last move to this target finished, so that
  /// move's load is not in it. The agent keeps its place; check again with a newer reading.
  case waitForFreshUsage
  /// The agent never asked to move to this target, or already left.
  case notQueued
}

/// The moves to one target that ran back to back, reported once when that target's line empties
/// (A15, I23: one notification per batch, not one per session).
public struct MoveBatch<Agent: Hashable & Sendable>: Sendable, Equatable {
  public let target: Subscription
  /// Moved, in the order they finished.
  public fileprivate(set) var moved: [Agent]
  /// Did not move: refused at the start, or the move rolled back. They wait for their reset.
  public fileprivate(set) var stayed: [Agent]

  init(target: Subscription) {
    self.target = target
    moved = []
    stayed = []
  }

  var isEmpty: Bool { moved.isEmpty && stayed.isEmpty }

  /// "1 session moved to Codex", "3 sessions moved to Codex; 1 session could not move",
  /// "1 session could not move to Codex".
  public func title(targetName: String) -> String {
    let stayedPart = Self.sessions(stayed.count) + " could not move"
    guard !moved.isEmpty else { return "\(stayedPart) to \(targetName)" }
    let movedPart = "\(Self.sessions(moved.count)) moved to \(targetName)"
    return stayed.isEmpty ? movedPart : "\(movedPart); \(stayedPart)"
  }

  private static func sessions(_ count: Int) -> String {
    count == 1 ? "1 session" : "\(count) sessions"
  }
}

/// Usage moves to one target account run one at a time, in the order asked, each after a fresh
/// eligibility check (plan S4 #6, gate A15, I23) on a reading taken after the last move there ended.
/// So when every session on Claude moves at once, the first move's load shows in Codex's usage before
/// the next one starts. Once nothing runs or waits for
/// a target, `drainingBatches()` returns the moves it ran as one `MoveBatch`, for one notification.
/// Pure: the caller keeps the value and replaces it with each answer. `Agent` is the caller's agent
/// identity.
public struct MoveQueue<Agent: Hashable & Sendable>: Sendable, Equatable {
  /// The move running now, per target.
  public private(set) var running: [Subscription: Agent]
  /// The agents waiting, per target, first asked first.
  public private(set) var waiting: [Subscription: [Agent]]
  /// The finished moves of each target's current batch.
  private var batches: [Subscription: MoveBatch<Agent>]
  /// When the last move to each target ended: the next start needs a reading taken after it.
  public private(set) var lastFinishedAt: [Subscription: Date]
  /// The moves to each target that run beside the one running, started outside the line (`joining`).
  public private(set) var alongside: [Subscription: [Agent]]

  public init() {
    running = [:]
    waiting = [:]
    batches = [:]
    lastFinishedAt = [:]
    alongside = [:]
  }

  /// `agent`'s move to `target` runs already, though another runs there (a retried rotation started it): it leaves any
  /// line, holds the next start like the running one, and ends in `target`'s batch.
  public func joining(_ agent: Agent, to target: Subscription) -> MoveQueue {
    var next = withdrawing(agent)
    if !(next.alongside[target] ?? []).contains(agent) { next.alongside[target, default: []].append(agent) }
    return next
  }

  /// The agent asks to move to `target`. It leaves any other target's line; asking again keeps its
  /// place.
  public func requesting(_ agent: Agent, to target: Subscription) -> MoveQueue {
    if running[target] == agent || waiting[target, default: []].contains(agent) { return self }
    var next = withdrawing(agent)
    next.waiting[target, default: []].append(agent)
    return next
  }

  /// The agent's turn to start, if it is first in line and nothing runs to the target. `refusal` is the
  /// check made right now (`FailoverTargetPicker`): nil = the target still has room. `usageObservedAt`
  /// is when the reading behind that check was taken: a "has room" answer must come from a reading
  /// newer than the last move to the target (nil = no reading). A refusal stands on any reading.
  public func start(
    _ agent: Agent, to target: Subscription, refusal: TargetRefusal?, usageObservedAt: Date?
  ) -> (queue: MoveQueue, answer: MoveStart<Agent>) {
    guard let line = waiting[target], line.contains(agent) else {
      return (self, running[target] == agent ? .start : .notQueued)
    }
    if let current = running[target] ?? alongside[target]?.first { return (self, .waitBehind(current)) }
    if let first = line.first, first != agent { return (self, .waitBehind(first)) }
    var next = self
    if let refusal {
      // A refusal needs no newer reading (usage off, excluded): the agent leaves the line at once.
      next.waiting[target] = Array(line.dropFirst())
      next.batches[target, default: MoveBatch(target: target)].stayed.append(agent)
      return (next.tidied(), .targetRefused(refusal))
    }
    // "Has room" must come from a reading taken after the last move here ended.
    if let finished = lastFinishedAt[target], !(usageObservedAt.map { $0 > finished } ?? false) {
      return (self, .waitForFreshUsage)
    }
    next.waiting[target] = Array(line.dropFirst())
    next.running[target] = agent
    return (next.tidied(), .start)
  }

  /// The agent's move ended at `time`: `didMove` when it moved, false when it rolled back or failed.
  /// The next agent in line may start once a reading newer than `time` is in.
  public func finishing(_ agent: Agent, to target: Subscription, didMove: Bool, at time: Date) -> MoveQueue {
    let isAlongside = alongside[target]?.contains(agent) == true
    guard running[target] == agent || isAlongside else { return self }
    var next = self
    if isAlongside {
      next.alongside[target] = alongside[target]?.filter { $0 != agent }
      if next.alongside[target]?.isEmpty == true { next.alongside[target] = nil }
    } else {
      next.running[target] = nil
    }
    next.lastFinishedAt[target] = time
    if didMove {
      next.batches[target, default: MoveBatch(target: target)].moved.append(agent)
    } else {
      next.batches[target, default: MoveBatch(target: target)].stayed.append(agent)
    }
    return next
  }

  /// The agent no longer wants a move (its limit cleared, the owner cancelled, the pane closed). A move
  /// already running is not stopped here: it ends with `finishing`.
  public func withdrawing(_ agent: Agent) -> MoveQueue {
    var next = self
    next.waiting = waiting.mapValues { $0.filter { $0 != agent } }
    return next.tidied()
  }

  /// The batches of the targets nothing runs or waits for any more, each once, by target label.
  public func drainingBatches() -> (queue: MoveQueue, batches: [MoveBatch<Agent>]) {
    let done = batches.filter { target, batch in
      running[target] == nil && waiting[target] == nil && alongside[target] == nil && !batch.isEmpty
    }
    var next = self
    for target in done.keys { next.batches[target] = nil }
    return (next, done.values.sorted { $0.target.label < $1.target.label })
  }

  private func tidied() -> MoveQueue {
    var next = self
    next.waiting = waiting.filter { !$0.value.isEmpty }
    return next
  }
}
