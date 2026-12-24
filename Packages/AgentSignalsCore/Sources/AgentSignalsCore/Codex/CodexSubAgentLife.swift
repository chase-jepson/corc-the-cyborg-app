import Foundation

/// What one `subAgentThread` record says of a sub-agent (M3; Chase, 2026-11-02: "Hold while a sub-agent runs"). The shapes are the captured
/// ones (`codex/cx9-subagent-rollout.jsonl`, `cx1-0164-rollout-turns.jsonl`) and Codex 0.164's source (`SubAgentActivityKind`, `CollabAgentTool`).
/// A parent's records name a sub-agent and say a tool reached it. They never say it ended: Codex writes `completed` only for a clean end
/// (`agent/control/completion.rs`). So the end is read from the sub-agent's own rollout (`CodexSubAgentTurns`).
public enum CodexSubAgentLife: Sendable, Equatable {
  /// `isV2`: in V2's own namespace (`collaboration.spawn_agent`); V1's is `multi_agent_v1`. Anything else is unknown, which is not V2.
  case spawnCalled(callID: String?, isV2: Bool)
  /// V2's `send_message`: it asks for no turn, though Codex may still wake a sleeping or wake-on-message thread (`session/handlers.rs`).
  case queueOnlyCalled(callID: String?)
  case started(thread: String?)
  /// V2's `followup_task` or `send_message` reached it. The item's `id` is the tool's call id.
  case interacted(thread: String?, callID: String?)
  case interrupted(thread: String?)
  case completed(thread: String?)
  /// V1's item for a spawn, with the threads it made.
  case collabSpawned(threads: [String])
  /// V1's item for any other tool; `wakes`: that tool can start a turn.
  case collabReached(threads: [String], wakes: Bool)
  /// A sub-agent Corc can't name or a record it can't read: a kind no capture holds, a V1 spawn with no thread.
  case endUnseen

  /// From a line's decoded fields; nil for a record that says nothing of a sub-agent.
  static func of(_ fields: [String: JSONValue]) -> CodexSubAgentLife? {
    guard let payload = fields["payload"] else { return nil }
    switch payload["type"]?.stringValue {
    case "function_call":
      switch payload["name"]?.stringValue {
      case "spawn_agent":
        return .spawnCalled(
          callID: payload["call_id"]?.stringValue, isV2: payload["namespace"]?.stringValue == CodexRolloutRecordParser.collaborationNamespace)
      // Only V2's own: the parser reads a server's tool of that name as nothing.
      case CodexRolloutRecordParser.queueOnlyTool: return .queueOnlyCalled(callID: payload["call_id"]?.stringValue)
      default: return nil
      }
    // A thread with legacy history writes these as their own event (0.164 `rollout/policy.rs`; source only, no capture).
    case "sub_agent_activity": return activity(payload)
    case "item_completed":
      guard let item = payload["item"] else { return nil }
      switch item["type"]?.stringValue {
      case "SubAgentActivity": return activity(item)
      case "CollabAgentToolCall": return collab(item)
      default: return nil
      }
    default: return nil
    }
  }

  private static func activity(_ item: JSONValue) -> CodexSubAgentLife {
    let thread = item["agent_thread_id"]?.stringValue
    switch item["kind"]?.stringValue {
    case "started": return .started(thread: thread)
    case "interacted": return .interacted(thread: thread, callID: item["id"]?.stringValue)
    case "interrupted": return .interrupted(thread: thread)
    case "completed": return .completed(thread: thread)
    default: return .endUnseen
    }
  }

  /// V1's tools that never start a turn. Any other tool, a new one included, can (fail closed).
  private static let quietCollabTools: Set<String> = ["wait", "close_agent", "interrupt_agent", "list_agents"]

  private static func collab(_ item: JSONValue) -> CodexSubAgentLife {
    var threads: [String] = []
    if case .array(let ids)? = item["receiver_thread_ids"] { threads = ids.compactMap(\.stringValue) }
    let tool = item["tool"]?.stringValue
    if tool == "spawn_agent" { return threads.isEmpty ? .endUnseen : .collabSpawned(threads: threads) }
    return .collabReached(threads: threads, wakes: tool.map { !quietCollabTools.contains($0) } ?? true)
  }
}

/// What the rollouts say of every Codex sub-agent known to a pane, and whether one may run now. Sets that only grow, so a scan of the file
/// and the tail over the same lines merge in any order. Each sub-agent's own file decides (`liveness(launchedAt:files:readAt:)`).
public struct CodexSubAgentLedger: Sendable, Equatable {
  /// A tool that reached a sub-agent at this time.
  struct Wake: Sendable, Hashable {
    let at: Date?
    let callID: String?
  }

  struct Thread: Sendable, Equatable {
    /// The first time a record named it: where to look for its file. Nil when none had a time.
    var firstAt: Date?
    /// A record says it was made, with that record's time.
    var isStarted = false
    var startedAt: Date?
    var wakes: Set<Wake> = []

    func merged(with other: Thread) -> Thread {
      var next = self
      next.firstAt = [firstAt, other.firstAt].compactMap { $0 }.min()
      next.isStarted = isStarted || other.isStarted
      next.startedAt = [startedAt, other.startedAt].compactMap { $0 }.min()
      next.wakes.formUnion(other.wakes)
      return next
    }
  }

  private var threads: [String: Thread] = [:]
  private var spawnCalls: [String: Date?] = [:]
  private var queueOnlyCalls: Set<String> = []
  private var isUnreadable = false
  /// A record that doesn't positively say V2: V1's, a spawn in another namespace, one Corc can't read (`isEverySubAgentV2(files:)`). From any launch: a V1 view can be opened again.
  private var hasOtherThanV2 = false
  /// A record Corc can't tie to a thread: the newest one's time, and whether one had no time.
  private var newestUnseenAt: Date?
  private var hasUnstampedUnseen = false
  /// A sub-agent was seen at all: the screen check's "this session has had a second thread" (CT-122).
  public private(set) var hasAny = false

  /// A `send_message` that reaches an idle sub-agent asks for no turn. A wake it can cause starts at once, so past this its own file decides.
  static let queueOnlySettleSeconds: TimeInterval = 30
  /// A sub-agent's queued mail starts its next turn right after one ends: for this long, an end proves nothing yet.
  static let endSettleSeconds: TimeInterval = 2

  public init() {}

  /// A history Corc couldn't read to its end: it may hold anything (fail closed).
  static let unreadable: CodexSubAgentLedger = {
    var ledger = CodexSubAgentLedger()
    ledger.hasAny = true
    ledger.isUnreadable = true
    return ledger
  }()

  /// The ledger with one record, stamped `at`.
  func noting(_ life: CodexSubAgentLife?, at: Date? = nil) -> CodexSubAgentLedger {
    var next = self
    next.hasAny = true
    if !Self.isPositivelyV2(life) { next.hasOtherThanV2 = true }
    switch life {
    case .spawnCalled(let call?, _): next.spawnCalls[call] = at
    case .queueOnlyCalled(let call?): next.queueOnlyCalls.insert(call)
    case .queueOnlyCalled(nil): break
    case .started(let thread?): next.mention(thread, at: at) { $0.isStarted = true; $0.startedAt = at }
    case .interacted(let thread?, let call): next.mention(thread, at: at) { $0.wakes.insert(Wake(at: at, callID: call)) }
    case .interrupted(let thread?), .completed(let thread?): next.mention(thread, at: at) { _ in }
    case .collabSpawned(let threads):
      for thread in threads { next.mention(thread, at: at) { $0.isStarted = true; $0.startedAt = at } }
    case .collabReached(let threads, let wakes):
      for thread in threads {
        next.mention(thread, at: at) { if wakes { $0.wakes.insert(Wake(at: at, callID: nil)) } }
      }
    case nil, .endUnseen, .spawnCalled(nil, _), .started(nil), .interacted(nil, _), .interrupted(nil), .completed(nil):
      if let at { next.newestUnseenAt = max(next.newestUnseenAt ?? at, at) } else { next.hasUnstampedUnseen = true }
    }
    return next
  }

  /// The same, for a record in a sub-agent's own file: it names a nested sub-agent, whose own file then decides. Its calls and wakes are
  /// left out: a sub-agent forked with its parent's turns holds a copy of the parent's records, and a real wake shows in the woken file.
  func notingNested(_ life: CodexSubAgentLife?, at: Date?) -> CodexSubAgentLedger {
    var next = self
    if !Self.isPositivelyV2(life) { next.hasOtherThanV2 = true }
    switch life {
    case .spawnCalled, .queueOnlyCalled: return next
    case .started(let thread?), .interrupted(let thread?), .completed(let thread?), .interacted(let thread?, _):
      next.hasAny = true
      next.mention(thread, at: at) { _ in }
      return next
    case .collabSpawned(let threads), .collabReached(let threads, _):
      next.hasAny = true
      for thread in threads { next.mention(thread, at: at) { _ in } }
      return next
    case nil, .endUnseen, .started(nil), .interacted(nil, _), .interrupted(nil), .completed(nil):
      return noting(life, at: at)
    }
  }

  /// This record says V2, by its namespace or its shape (`SubAgentActivity`, with a thread).
  private static func isPositivelyV2(_ life: CodexSubAgentLife?) -> Bool {
    switch life {
    case .spawnCalled(let call, let isV2): call != nil && isV2
    case .queueOnlyCalled, .started(.some), .interacted(.some, _), .interrupted(.some), .completed(.some): true
    default: false
    }
  }

  /// Every sub-agent this session had is V2, positively: no record says otherwise, each spawn has its thread, and each thread's own file says it (`CodexSubAgentTurns.isV2SubAgent`).
  /// Such a thread takes no direct input and always shows `Viewing sub-agent` (0.164: `can_accept_direct_input`, `thread_blocks_direct_input`, `set_parent_owned_thread`), so its view
  /// can't read like main's on a cut row. A V1 sub-agent's can. Anything unknown is not this.
  func isEverySubAgentV2(files: [String: CodexSubAgentFileRead]) -> Bool {
    guard !threads.isEmpty, !hasOtherThanV2, !isUnreadable, spawnCalls.count <= threads.values.filter(\.isStarted).count else { return false }
    return threads.keys.allSatisfy { files[$0]?.turnsSoFar?.isV2SubAgent == true }
  }

  private mutating func mention(_ id: String, at: Date?, _ change: (inout Thread) -> Void) {
    var thread = Thread(firstAt: at)
    change(&thread)
    threads[id] = threads[id]?.merged(with: thread) ?? thread
  }

  /// Both sides' records.
  func merged(with other: CodexSubAgentLedger) -> CodexSubAgentLedger {
    var next = self
    next.threads.merge(other.threads) { $0.merged(with: $1) }
    next.spawnCalls.merge(other.spawnCalls) { first, _ in first }
    next.queueOnlyCalls.formUnion(other.queueOnlyCalls)
    next.isUnreadable = isUnreadable || other.isUnreadable
    next.hasOtherThanV2 = hasOtherThanV2 || other.hasOtherThanV2
    next.newestUnseenAt = [newestUnseenAt, other.newestUnseenAt].compactMap { $0 }.max()
    next.hasUnstampedUnseen = hasUnstampedUnseen || other.hasUnstampedUnseen
    next.hasAny = hasAny || other.hasAny
    return next
  }

  /// Every sub-agent the records name: the files to read.
  var knownThreads: [CodexSubAgentRef] {
    threads.map { CodexSubAgentRef(id: $0.key, firstAt: $0.value.firstAt) }.sorted { $0.id < $1.id }
  }

  /// Whether a sub-agent may run now. `files`: what each one's own rollout says (nothing read, missing, unreadable or still being read all
  /// hold), `readAt`: when that was read. A record from before `launchedAt` is history: that process is gone, so nothing of it runs unless
  /// the file shows a turn started since. A running one wins over one Corc can't tell of, so Deliver Now can't pass a sub-agent known to run.
  func liveness(launchedAt: Date, files: [String: CodexSubAgentFileRead], readAt: Date?) -> CodexSubAgentLiveness {
    let each = threads.map { liveness(of: $0.value, launchedAt: launchedAt, read: files[$0.key] ?? .unread, readAt: readAt) }
    if each.contains(.running) { return .running }
    if each.contains(.cantTell) || hasDoubtOfItsOwn(since: launchedAt) { return .cantTell }
    return .none
  }

  /// What a rotation would end, as far as can be told (CX8): the sub-agents known to run and those Corc can't tell of.
  /// A doubt no thread answers for (an unread history, a record tied to no thread, a spawn with no answer) counts as one.
  func dependents(launchedAt: Date, files: [String: CodexSubAgentFileRead], readAt: Date?) -> SessionDependents {
    let each = threads.map { liveness(of: $0.value, launchedAt: launchedAt, read: files[$0.key] ?? .unread, readAt: readAt) }
    let unclear = each.filter { $0 == .cantTell }.count
    return SessionDependents(
      subAgents: each.filter { $0 == .running }.count,
      unclearSubAgents: unclear > 0 ? unclear : hasDoubtOfItsOwn(since: launchedAt) ? 1 : 0)
  }

  /// A doubt of the ledger's own, with no thread to answer for it.
  private func hasDoubtOfItsOwn(since launchedAt: Date) -> Bool {
    isUnreadable || hasUnseen(since: launchedAt) || hasUnansweredSpawn(since: launchedAt)
  }

  private func liveness(of thread: Thread, launchedAt: Date, read: CodexSubAgentFileRead, readAt: Date?) -> CodexSubAgentLiveness {
    let turns: CodexSubAgentTurns
    let isWhole: Bool
    switch read {
    case .unread, .missing: return .cantTell
    case .failed(let soFar), .reading(let soFar): (turns, isWhole) = (soFar, false)
    case .read(let all): (turns, isWhole) = (all, true)
    }
    if let open = turns.openTurn {
      // No time on its start: it can't be told from history.
      guard let at = open.at else { return .cantTell }
      // A known open turn of this launch runs, whatever else the file may hold: Deliver Now never passes it (Chase, 2026-11-03).
      if at >= launchedAt { return .running }
    }
    guard isWhole, !turns.hasDoubt else { return .cantTell }
    if isWakePending(of: thread, turns: turns, launchedAt: launchedAt, readAt: readAt) { return .cantTell }
    if let end = turns.lastEndAt, end >= launchedAt {
      guard let readAt, readAt.timeIntervalSince(end) >= Self.endSettleSeconds else { return .cantTell }
    }
    // Named this launch, and no turn yet: its first one is about to start, or never will.
    if !turns.hasTurn, Self.isThisLaunch(thread.firstAt, launchedAt) { return .cantTell }
    return .none
  }

  /// A tool of this launch reached it and nothing in its file came since: it may be about to start.
  private func isWakePending(of thread: Thread, turns: CodexSubAgentTurns, launchedAt: Date, readAt: Date?) -> Bool {
    thread.wakes.contains { wake in
      guard Self.isThisLaunch(wake.at, launchedAt) else { return false }
      if let wakeAt = wake.at, let end = turns.lastEndAt, end > wakeAt { return false }
      guard let call = wake.callID, queueOnlyCalls.contains(call), let wakeAt = wake.at, let readAt else { return true }
      return readAt.timeIntervalSince(wakeAt) < Self.queueOnlySettleSeconds
    }
  }

  private func hasUnseen(since launchedAt: Date) -> Bool {
    hasUnstampedUnseen || (newestUnseenAt.map { $0 >= launchedAt } ?? false)
  }

  /// More spawn calls this launch than sub-agents made: one failed, or its item never came. Paired by count: a capture's item may carry no call id.
  private func hasUnansweredSpawn(since launchedAt: Date) -> Bool {
    let calls = spawnCalls.values.filter { Self.isThisLaunch($0, launchedAt) }.count
    let made = threads.values.filter { $0.isStarted && Self.isThisLaunch($0.startedAt, launchedAt) }.count
    return calls > made
  }

  /// A record with no time counts as this launch's (fail closed).
  private static func isThisLaunch(_ at: Date?, _ launchedAt: Date) -> Bool {
    at.map { $0 >= launchedAt } ?? true
  }
}

/// When Corc lets go of its "can't tell" (Chase, 2026-11-05: "Let go after 30 quiet min"). After this long with no activity from the session or its sub-agents, it treats the sub-agent as ended and goes on,
/// and says so. Activity is the newest of a record in the main rollout, a change in any known sub-agent's file, a turn start in the pane and an owner's key (`AgentInputStateMachine.isCodexSubAgentDoubtLetGo`). PTY
/// frames are not: an idle TUI can repaint. New activity starts the time again, and the doubt holds again. Only `.cantTell`: a sub-agent with an open turn of this launch is `.running`, and that is never passed.
///
/// Sleep is not quiet (Chase, 2026-11-05): a sub-agent frozen with the Mac wakes with it, so waking starts the time again. He accepted a small risk from a quiet sub-agent, not from a frozen one.
public enum CodexSubAgentDoubt {
  public static let quietSeconds: TimeInterval = 30 * 60
  /// Wall time ran this much further than awake time between two looks: the Mac slept. A shorter sleep needn't count.
  public static let sleepGap: TimeInterval = 60
  /// The note, where the hold's words are: the message's row, the rotation's banner.
  public static let wentOn = "Corc went on: this session was quiet for 30 minutes and Corc couldn't tell whether its sub-agent had ended."

  /// How long the Mac has slept since it booted, give or take a constant: wall time minus awake time, as `CLOCK_UPTIME_RAW` stops while it sleeps. App Nap stretches a tick on an awake Mac, and this doesn't move.
  public static func sleptSeconds() -> TimeInterval {
    Date().timeIntervalSince1970 - TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
  }
}

/// When a pane's "can't tell" has stood long enough to ask its owner (Chase, 2026-11-03; N8: an ask only for a wait that has stood). It reads the
/// sub-agents alone, so no other hold that comes and goes can flap it. A moment's "can't tell" (a file still being read, a turn about to start) asks
/// nothing, and anything else ends it: no ask while a sub-agent runs.
public struct CodexSubAgentAskGate: Sendable, Equatable {
  public static let askAfterSeconds: TimeInterval = 60
  private var unclearSince: Date?

  public init() {}

  func noting(_ liveness: CodexSubAgentLiveness, at now: Date) -> CodexSubAgentAskGate {
    var next = self
    next.unclearSince = liveness == .cantTell ? unclearSince ?? now : nil
    return next
  }

  func isDue(at now: Date) -> Bool {
    unclearSince.map { now.timeIntervalSince($0) >= Self.askAfterSeconds } ?? false
  }
}

/// A Codex sub-agent's state as a typed write sees it. A sub-agent's approval shows in the main view while the main thread sits at its
/// prompt, and one landing in the last moment before Enter could pick Allow. So Corc types nothing while one may run (M3).
public enum CodexSubAgentLiveness: Sendable, Equatable {
  case none
  /// Its own rollout has a turn this launch started and nothing has ended it.
  case running
  case cantTell
  /// The scan of a followed rollout's earlier records hasn't ended (`CodexThreadWatch`): a moment, and it says.
  case checking

  var hold: InjectionHold? {
    switch self {
    case .none: nil
    case .running: .codexSubAgentRunning
    case .cantTell: .codexSubAgentUnclear
    case .checking: .codexSubAgentChecking
    }
  }
}
