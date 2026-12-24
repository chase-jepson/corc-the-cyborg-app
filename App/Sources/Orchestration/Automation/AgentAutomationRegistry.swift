import AgentStateCore
import Foundation
import OrchestrationCore
import OSLog
import SessionRotation

/// Every agent's automation state in this process (core-three I1a #5), by the rules AgentStateCore and
/// SessionRotation give their callers:
/// - ONE `FileEventJournal` per agent per process, opened through the layout (its folder paired with its
///   own lock file); a second process opens it read-only.
/// - ONE `AgentAutomationArbiter` per agent (A16), whatever the journal's state.
/// - Journal calls never run on the main actor: this is an actor, and its file work (`pwrite`,
///   `F_FULLFSYNC`) runs on its own executor.
/// - A lineage that is still empty reads as automation off until the launch record lands
///   (`AgentLaunchRecord`), which loads it back.
/// - ONE journal write at a time per agent, in the order asked (review-i1a LOW-4): the actor runs other
///   calls while a write awaits the disk, so a second write would race the first's revision. A Codex
///   conversation found after launch waits (`PendingConversations`) until its generation's start is in.
/// - The cached lineage never goes back to an older load (`LineageCache`, review-f1 B9), and a binding
///   that meets another writer's append reloads and writes again (`ConversationBinder`).
/// - Launch recovery (`RotationRecovery`, I8, F3 #6) runs once per agent per process, before its first
///   lineage read or launch record here: no pane of the agent starts before it.
actor AgentAutomationRegistry {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")

  private let layout: AgentDataLayout
  private var journals: [AgentID: FileEventJournal] = [:]
  private var arbiters: [AgentID: AgentAutomationArbiter] = [:]
  private var lineages: [AgentID: LineageLoad] = [:]
  private var pendingConversations = PendingConversations()
  /// Each agent's latest journal write; the next one waits for it.
  private var lastWrites: [AgentID: Task<Void, Never>] = [:]
  /// Each agent's launch recovery, run once per process.
  private var recoveries: [AgentID: Task<Void, Never>] = [:]
  /// The rotation's pane control, set by F3 before any launch (`RotationService.init`).
  private nonisolated let recoveryControl = RecoveryControl()

  init(layout: AgentDataLayout) {
    self.layout = layout
  }

  /// The agent's arbiter — the one every rotation, failover, resume and delivery step asks first.
  func arbiter(for agent: AgentID) -> AgentAutomationArbiter {
    if let arbiter = arbiters[agent] { return arbiter }
    let arbiter = AgentAutomationArbiter(agent: agent)
    arbiters[agent] = arbiter
    return arbiter
  }

  /// The agent's lineage store over its one journal, opened (and its folders made) the first time.
  func store(for agent: AgentID) throws -> LineageStore {
    if let journal = journals[agent] { return LineageStore(journal: journal) }
    let journal = try layout.openAgentJournal(agent)
    journals[agent] = journal
    return LineageStore(journal: journal)
  }

  /// The agent's lineage, read from its journal now (after its launch recovery). An older load that
  /// finishes after a newer one never replaces it in the cache (B9).
  func lineage(of agent: AgentID, expectingHistory: Bool) async -> LineageLoad {
    await recover(agent, expectingHistory: expectingHistory)
    let load: LineageLoad
    do {
      load = await (try store(for: agent)).load(expectingHistory: expectingHistory)
    } catch {
      load = .unusable(.other(String(describing: error)))
    }
    cache(load, of: agent)
    return load
  }

  /// F3's control for launch recovery's ends by saved identity (I8), set before any launch. With none (a run
  /// with no rotation service) no recovery runs.
  nonisolated func installRecovery(_ control: any RotationSessionControl) {
    recoveryControl.set(control)
  }

  /// Runs `agent`'s launch recovery once (`RotationRecovery.recover`): a rotation the app quit in rolls
  /// back, a survivor of a won cutover ends by its saved identity. Every later call waits for it.
  private func recover(_ agent: AgentID, expectingHistory: Bool) async {
    if let running = recoveries[agent] { return await running.value }
    guard let control = recoveryControl.value, let store = try? store(for: agent) else { return }
    let recovery = Task { () -> Void in
      let outcome = await RotationRecovery(store: store, control: control).recover(expectingHistory: expectingHistory)
      self.recovered(outcome, of: agent)
    }
    recoveries[agent] = recovery
    await recovery.value
  }

  private func recovered(_ outcome: RecoveryOutcome, of agent: AgentID) {
    switch outcome {
    case .fresh: return
    case .automationOff(let problem):
      Self.log.error("recovery: automation off for \(agent.description, privacy: .public): \(problem.detail, privacy: .public)")
      cache(.unusable(problem), of: agent)
    case .recovered(let recovered):
      cache(.loaded(recovered.lineage), of: agent)
      if recovered.rolledBackRotation {
        Self.log.notice("recovery: rolled back the open rotation of \(agent.description, privacy: .public)")
      }
      for generation in recovered.stillRunning {
        Self.log.error(
          "recovery: generation \(generation.rawValue) of \(agent.description, privacy: .public) would not end; next launch tries again")
      }
    }
  }

  /// The cache rule (B9): a loaded lineage older than the cached one is dropped.
  private func cache(_ load: LineageLoad, of agent: AgentID) {
    if LineageCache.keeps(load, over: lineages[agent]) { lineages[agent] = load }
  }

  /// The generation's start and its process, then the lineage loaded back (`AgentLaunchRecord`) — after
  /// the agent's earlier writes; then any conversation that waited for this start.
  @discardableResult
  func recordLaunch(
    _ start: GenerationStart, of agent: AgentID, process: AgentProcessIdentity?, expectingHistory: Bool
  ) async -> LineageLoad {
    let previous = lastWrites[agent]
    let write = Task { () -> LineageLoad in
      await previous?.value
      await self.recover(agent, expectingHistory: expectingHistory)
      return await self.recordLaunchNow(start, of: agent, process: process, expectingHistory: expectingHistory)
    }
    lastWrites[agent] = Task { _ = await write.value }
    return await write.value
  }

  private func recordLaunchNow(
    _ start: GenerationStart, of agent: AgentID, process: AgentProcessIdentity?, expectingHistory: Bool
  ) async -> LineageLoad {
    let load: LineageLoad
    do {
      load = await AgentLaunchRecord.record(
        start, of: agent, process: process, store: try store(for: agent), expectingHistory: expectingHistory,
        at: Date())
    } catch {
      load = .unusable(.other(String(describing: error)))
    }
    cache(load, of: agent)
    if case .unusable(let problem) = load {
      Self.log.error("automation off for agent \(agent.description, privacy: .public): \(problem.detail, privacy: .public)")
      for dropped in pendingConversations.drop(agent) {
        let conversation = dropped.conversation.description
        Self.log.error(
          "conversation \(conversation, privacy: .public) of \(agent.description, privacy: .public) not recorded: journal unusable")
      }
    }
    await bindReadyConversations(of: agent)
    return load
  }

  /// A conversation found after launch (a Codex rollout), on the generation's record — once that
  /// generation's start is in the journal, and after the agent's earlier writes (LOW-4).
  func recordConversation(_ conversation: ConversationID, of agent: AgentRef) async {
    pendingConversations.add(conversation, of: agent)
    let previous = lastWrites[agent.agentID]
    let write = Task {
      await previous?.value
      await self.bindReadyConversations(of: agent.agentID)
    }
    lastWrites[agent.agentID] = write
    await write.value
  }

  /// Writes every waiting conversation whose generation the agent's loaded lineage holds; the rest keep
  /// waiting for their launch record. Runs as one of the agent's serial writes. The cached base can be
  /// behind the journal (a rotation's coordinator appends on its own): one revision conflict reloads and
  /// writes again (B9).
  private func bindReadyConversations(of agent: AgentID) async {
    guard case .loaded(let lineage)? = lineages[agent], let journal = journals[agent] else { return }
    let ready = pendingConversations.takeReady(for: agent, in: lineage)
    guard !ready.isEmpty else { return }
    let outcome = await ConversationBinder.bind(ready, onto: lineage, store: LineageStore(journal: journal), at: Date())
    for dropped in outcome.dropped {
      let conversation = dropped.conversation.description
      Self.log.error(
        "conversation \(conversation, privacy: .public) of \(agent.description, privacy: .public) not recorded: \(outcome.problem ?? "", privacy: .public)")
    }
    cache(outcome.load, of: agent)
  }

  /// The lineage this process last recorded or loaded for `agent`; nil before any.
  func lastLineage(of agent: AgentID) -> LineageLoad? {
    lineages[agent]
  }
}

/// The rotation's pane control, set once from the main actor and read on the registry's executor.
private final class RecoveryControl: @unchecked Sendable {
  private let lock = NSLock()
  private var control: (any RotationSessionControl)?

  var value: (any RotationSessionControl)? { lock.withLock { control } }

  func set(_ control: any RotationSessionControl) {
    lock.withLock { self.control = control }
  }
}
