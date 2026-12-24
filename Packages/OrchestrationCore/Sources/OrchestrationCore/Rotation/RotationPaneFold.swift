import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation

/// One agent pane's generation as the rotation reads it (core-three F3 #3): its completed turns and its
/// Working time (never a compaction's own turn's), and whether the CLI compacted it on its own (the budget and
/// compaction triggers; the owner's own `/compact` keeps the session, Chase's Q117), and the activity that
/// stops a running rotation in a predecessor (A9) or drops a held Continue in a successor. A value
/// type: `applying` returns the next fold and what it found.
public struct RotationPaneFold: Sendable, Equatable {
  public let provider: Provider
  public private(set) var turns = 0
  public private(set) var workingTime: TimeInterval = 0
  public private(set) var compacted = false
  private var turnStartedAt: Date?
  /// A compaction finished since the last turn opened or closed: a turn that then ends with no reply was
  /// the compaction's own (Codex `/compact`, C0b2 delta 5), and is no turn for the budget (lane-cx3 (g)),
  /// nor Working time (lane-cl3a).
  private var hasTurnCompacted = false
  /// A Codex compaction in the running turn, not counted yet: its record never says who started it, so the turn's
  /// end does — one that only compacted and ends with no reply was the owner's `/compact` (C0b2 delta 5).
  private var hasUndecidedCompaction = false
  /// That turn was named as one a prompt or a goal started (`isCLIsOwn`): the compaction is Codex's own even if the turn fails or is aborted.
  private var isUndecidedCLIsOwn = false
  /// The newest turn end: clean, failed or aborted.
  private var lastTurnEndAt: Date?
  /// The newest user input the fold has reported (the machine's `lastPromptInputAt`).
  private var lastPromptInputAt: Date?

  /// `seenPromptInputAt`: the pane's newest prompt input when the fold starts; only later input is news.
  public init(provider: Provider, seenPromptInputAt: Date? = nil) {
    self.provider = provider
    lastPromptInputAt = seenPromptInputAt
  }

  /// Folds one drain's events and the pane's newest prompt input (`AgentInputStateMachine.lastPromptInputAt`).
  /// A turn start is reported once, from one source: Claude's `UserPromptSubmit` (its markers are the
  /// prompt's, so the handoff request's own turn is told apart), and a Codex rollout's recorded prompt
  /// (`task_started` carries no prompt). A Codex turn Codex starts on its own — a goal continuation, with
  /// no prompt record — is `turnStartedOnItsOwn`, at its `task_started` (C0b2 R5); a Claude turn Claude
  /// starts on its own for a finished background task is `backgroundTaskTurnStarted`, at its
  /// `<task-notification>` `UserPromptSubmit` (V1h V2), or at its transcript record when that line was
  /// lost (review-cl1b LOW-2; a record read after the turn's end opens no turn) or looked typed (a cron fire,
  /// an auto-continuation: V1j delta 1). A `UserPromptSubmit` with the running turn's prompt id came mid-turn
  /// (V1j delta 2): a notification is `backgroundTaskTurnStarted`, a typed one a prompt. A key, paste or drop
  /// since the last fold is `userInput` — but not one that answered a permission prompt or an
  /// elicitation dialog (review-f3 M4). A transcript record that may be read late — a prompt folded into
  /// a running turn, a background task's record of a turn already over — comes `recorded` with its own
  /// time: a rotation that began after it ignores it (review-cl1b final LOW-2, LOW-f).
  public func applying(
    _ events: [PaneSignalEvent], lastPromptInputAt input: Date?
  ) -> (fold: RotationPaneFold, activity: [AgentActivity]) {
    var next = self
    var activity: [AgentActivity] = []
    if let input, next.lastPromptInputAt.map({ input > $0 }) ?? true {
      next.lastPromptInputAt = input
      activity.append(.userInput)
    }
    for event in events {
      switch event {
      case .signal(let signal):
        if let found = next.apply(signal) { activity.append(found) }
      case .codexThreadSwitched:
        // What was counted of the thread it left is no part of this one: its turns, its Working time, its compaction (CX8's review, F3).
        next = RotationPaneFold(provider: provider, seenPromptInputAt: next.lastPromptInputAt)
      case .codexGoalTurnStarted:
        // A compaction in a prompt's turn inside a running goal looks like any other until the goal's next turn starts. It was during that goal, so it counts for nothing (Chase's G3 ruling). With no later goal turn it still counts.
        next.compacted = false
        next.hasUndecidedCompaction = false
        next.isUndecidedCLIsOwn = false
      default:
        break
      }
    }
    return (next, activity)
  }

  private mutating func apply(_ signal: AgentSignal) -> AgentActivity? {
    switch signal.kind {
    case .promptSubmitted(_, let markers):
      startTurn(at: signal.at)
      return provider == .claude ? .turnStarted(prompt: Self.promptText(markers)) : nil
    case .automaticPrompt:
      startTurn(at: signal.at)
      return .backgroundTaskTurnStarted
    case .midTurnPrompt(_, let markers, let isAutomatic):
      // A `UserPromptSubmit` with the running turn's prompt id (V1j delta 2): folded into that turn, no turn
      // of its own (one runs, unless its start was missed). A9 hears it as what it is — a background task's
      // notification as a turn Claude started on its own, a prompt typed while busy as a prompt.
      startTurn(at: signal.at)
      return isAutomatic ? .backgroundTaskTurnStarted : .turnStarted(prompt: Self.promptText(markers))
    case .automaticPromptRecorded:
      // A turn that may run now is news whenever it is read; one already over only to a run it is newer than.
      guard lastTurnEndAt.map({ signal.at > $0 }) ?? true else {
        return .recorded(.backgroundTaskTurnStarted, at: signal.at)
      }
      startTurn(at: signal.at)
      return .backgroundTaskTurnStarted
    case .promptAbsorbed(let isAutomatic, let isStamped):
      // A prompt folded into the running turn (V1i N(b)), seen in the transcript: its own
      // `UserPromptSubmit` may have been lost, and the capture refuses that turn's reply either way. A9
      // hears it — a background task's notification as a turn Claude started on its own, the owner's
      // prompt as his input — so the run rolls back for what it is, not at its deadline. It starts no
      // turn: the turn it joined runs on (review-cl1b LOW-iii). Its record can be read after that turn's end
      // and the quiet window, once a new run began: stamped, that run ignores it (review-cl1b final LOW-2).
      // Never `signal.at > lastTurnEndAt` here: a late record of the request's own turn would then be lost,
      // and the run would fail at its deadline (LOW-iii again). A record with no time of its own can't be
      // placed, so it is news to no run (review-cl1b final INFO): its prompt's own `UserPromptSubmit` and the
      // owner's keys still reach A9, and the capture still refuses that turn's reply.
      guard isStamped else { return nil }
      return .recorded(isAutomatic ? .backgroundTaskTurnStarted : .userInput, at: signal.at)
    case .promptRecorded(let markers):
      return provider == .codex ? .turnStarted(prompt: Self.promptText(markers)) : nil
    case .turnStarted(_, let isContinuation):
      startTurn(at: signal.at)
      // Its opening message is Codex's own, no recorded prompt (C0b2 delta 2): the start is the news.
      return provider == .codex && isContinuation ? .turnStartedOnItsOwn : nil
    case .turnEnded(let end):
      // Only its end tells a compaction's own turn apart: while it runs, its time counts up to now (`work`).
      let isCompactionOnly = hasTurnCompacted && end.replyHead == nil
      if !isCompactionOnly { turns += 1 }
      decideCompaction(isOwners: isCompactionOnly)
      endTurn(at: signal.at, isWork: !isCompactionOnly)
      return nil
    case .turnFailed:
      decideCompaction(isOwners: !isUndecidedCLIsOwn)
      endTurn(at: signal.at)
      return nil
    case .turnAborted:
      // No turn end, but the turn is over: its Working time stops here (review-cxr NIT).
      decideCompaction(isOwners: !isUndecidedCLIsOwn)
      endTurn(at: signal.at)
      return nil
    case .compactionFinished(_, let byOwner, let isCLIsOwn, let isDuringGoal):
      hasTurnCompacted = true
      // Only a compaction the CLI started on its own marks the session for rotation; the owner's own `/compact`
      // leaves it alone (Chase's Q117, 2026-10-12). Claude says whose it was (`PostCompact.trigger`). A Codex
      // record never does, so it waits for its turn's end. What can't be told leaves the session alone (CX8): no turn open,
      // or a turn with no trigger (0.164's `/compact` has none) that ends with no clean reply. One in a goal's own turn counts for nothing,
      // then or after the goal ends: the session carries on, and rotates at the marks (Chase's G3 refinement, 2026-11-04).
      guard provider == .codex else {
        if !byOwner { compacted = true }
        return nil
      }
      if turnStartedAt != nil, !isDuringGoal {
        hasUndecidedCompaction = true
        isUndecidedCLIsOwn = isCLIsOwn
      }
      return nil
    default:
      return nil
    }
  }

  /// The running turn's Codex compaction, at that turn's end: the owner's `/compact` when the turn only compacted
  /// (no reply), else Codex's own. A failed or aborted turn says only through its trigger (`isUndecidedCLIsOwn`).
  private mutating func decideCompaction(isOwners: Bool) {
    if hasUndecidedCompaction, !isOwners { compacted = true }
    hasUndecidedCompaction = false
    isUndecidedCLIsOwn = false
  }

  /// The generation's work so far; a running turn counts up to `now`.
  public func work(now: Date) -> GenerationWork {
    let running = turnStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
    return GenerationWork(turns: turns, workingTime: workingTime + running, compacted: compacted)
  }

  private mutating func startTurn(at time: Date) {
    guard turnStartedAt == nil else { return }
    turnStartedAt = time
    hasTurnCompacted = false
  }

  /// `isWork`: the turn's time is Working time (not a compaction's own turn).
  private mutating func endTurn(at time: Date, isWork: Bool = true) {
    hasTurnCompacted = false
    lastTurnEndAt = max(time, lastTurnEndAt ?? time)
    guard let started = turnStartedAt else { return }
    if isWork { workingTime += max(0, time.timeIntervalSince(started)) }
    turnStartedAt = nil
  }

  /// The recorded markers stand for the prompt: the coordinator only looks for its nonce in it.
  private static func promptText(_ markers: [String]) -> String {
    markers.joined(separator: " ")
  }
}
