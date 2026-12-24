import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import TerminalCore
import WorktreeCore

/// What a successful launch hands back: the new pane's id, plus a non-blocking warning when the agent
/// is running but its relaunch intent could not be saved (e.g. the saved sessions file is unreadable).
public struct AgentLaunchOutcome: Sendable {
  public let id: UUID
  public let persistenceWarning: String?
}

/// Live agent-launch service (WS-E v1, extended for WS-agent-depth v1): resolves a subscription + model
/// into a `SessionLaunchRequest` via `OrchestrationCore`'s pure resolver, then spawns it through the
/// SAME `SessionRegistry`/`SessionLauncher` plumbing WS-B proved (`SessionPaneCore`) — a REAL
/// claude/codex CLI, never a shell. Owns its OWN registry, kept disjoint from `SessionsLane`'s
/// shell-session registry: different concern (real agent CLIs vs. an arbitrary local shell), different
/// lifecycle. This is the ONE agent-launch path: `AppModel` builds a single instance and hands it to both
/// the "Agents…" sheet and `SessionsLane`, so every agent is tracked and persisted the same way.
///
/// Also owns the multi-agent bookkeeping for THIS APP RUN (`AgentSessionTracker`, pure/tested in
/// OrchestrationCore) and the cross-run persistence of launch INTENT (`AgentSessionDescriptorStore`,
/// pure/tested in SessionPaneCore). See `AgentSessionDescriptor`'s doc comment for the honesty
/// constraint: a stopped/killed session's descriptor stays around for a one-tap RELAUNCH, never a
/// resurrect/reconnect of the process. Relaunch starts a NEW process that RESUMES the same CLI
/// conversation (Chase ruling 2026-09-24) — or fails with a plain message, never a silent fresh start.
public final class AgentLauncher: @unchecked Sendable {
  let registry: SessionRegistry
  let toolchain: AgentToolchain
  let resolver: AgentLaunchResolver
  private let resumePlanner = AgentResumePlanner()
  let tracker = AgentSessionTracker()
  let reservations = ConversationReservations()
  private let ownCopyLaunches = OwnCopyLaunches()
  let descriptorStore: AgentSessionDescriptorStore
  private let worktreeCreator: WorktreeCreator
  let worktreeLocker: WorktreeLocker
  /// Whether the installed Codex takes `--no-daemon` (asked once per installed binary), in this app's environment
  /// with a Debug run's Codex test home (CX0).
  private let codexProbe: CodexCLIProbe
  /// Codex conversation lookups (the per-session binder and every Relaunch's live check + lookup +
  /// claim) run here, one at a time and off the main thread — a rollout folder scan can be slow, and
  /// two lookups must never both take the same conversation. A Relaunch's claim then lives in
  /// `reservations` until its new session is recorded (or its start fails), so nothing that runs
  /// between the lookup and the start — the binder included — can take that conversation too.
  let codexLookupQueue = DispatchQueue(label: "CommandOS.codex-conversation-lookup", qos: .utility)
  /// Every read-modify-write of the saved sessions file, from any thread.
  let descriptorQueue = DispatchQueue(label: "CommandOS.saved-agent-sessions")
  /// How often a running Codex session is checked for the conversation it started.
  static let codexBindingInterval: TimeInterval = 5
  /// How often a resumed Codex session is checked for being on the conversation it resumed.
  static let codexResumeCheckInterval: TimeInterval = 2
  /// How long a Codex session resumed through Codex's server is watched for a fork of its
  /// conversation (Codex offers the fork only while the conversation is starting).
  static let codexDaemonForkWatchWindow: TimeInterval = 10 * 60
  /// How often an Own-copy agent is checked for exit, to release its copy's lock.
  static let exitCheckInterval: TimeInterval = 2
  /// Exit checks for Own-copy agents run here, off the main thread.
  let exitCheckQueue = DispatchQueue(label: "CommandOS.own-copy-exit-check", qos: .utility)
  /// What an agent inherits — read for the ids already in its `ECC_DISABLED_HOOKS`.
  let launchEnvironment: ProcessLaunchEnvironment
  private let isPostingWaitingBanners = LockedValue(false)
  /// Relaunches from "Previous sessions" whose old pane is still a cell: its grid moves the new pane
  /// into that cell.
  let cellReplacements = PaneReplacements()
  /// Each launch's number, picked and held under one lock until the agent is in the grid.
  let nameReservations = AgentNameReservations()
  /// The agents a relaunch is starting, from its identity decision until its pane is tracked (I1).
  private let launchingAgents = AgentLaunchClaims()
  /// What every launch asks for its automation (core-three §3.6): the arguments, the agent's folder, the
  /// journal record. nil (a snapshot run) launches without automation.
  let automation: (any AgentAutomationLaunching)?
  /// Rotation and failover successors nobody sees until adopt (core-three A6, I22).
  let staging = SuccessorStaging()
  /// The agent panes as every consumer sees them: the registry without the staged successors.
  let paneCollection: AgentPaneCollection
  /// Every agent pane's CLI process, tracked from its spawn: the bridge's peer identity (A12) and
  /// retiring by signal (A8).
  let processes = AgentPaneProcesses()
  /// Predecessors a successor has replaced: their close runs the retirement, never the SIGHUP teardown.
  let retiringPanes = LockedValue<Set<UUID>>([])
  let replayGate = LockedValue<(any AdoptedSuccessorReplay)?>(nil)
  /// Each staged pane's headless terminal, as its `stop()`: the last frame sequence it read.
  let stagedReaders = LockedValue<[UUID: @Sendable () -> UInt64?]>([:])

  /// `probesCodexAtLaunch`: ask the installed Codex for its options now, off the main thread, so the
  /// first launch need not wait; a snapshot run (`Snapshot/`) runs no Codex at all.
  init(
    launchEnvironment: ProcessLaunchEnvironment,
    descriptorStore: AgentSessionDescriptorStore = AgentLauncher.defaultDescriptorStore(),
    probesCodexAtLaunch: Bool = true, automation: (any AgentAutomationLaunching)? = nil,
    toolchain: AgentToolchain = AgentToolchainConfiguration.current
  ) {
    self.registry = SessionRegistry(
      launcher: SessionLauncher(
        launchEnvironment: launchEnvironment, environmentAtLaunch: TerminalThemeState.launchEnvironment))
    self.paneCollection = AgentPaneCollection(registry: registry, staging: staging)
    self.launchEnvironment = launchEnvironment
    self.toolchain = toolchain
    self.codexProbe = CodexCLIProbe(environment: toolchain.codexCheckEnvironment(ProcessInfo.processInfo.environment))
    self.resolver = AgentLaunchResolver(toolchain: toolchain)
    self.descriptorStore = descriptorStore
    self.worktreeCreator = WorktreeCreator(launchEnvironment: launchEnvironment)
    self.worktreeLocker = WorktreeLocker(launchEnvironment: launchEnvironment)
    self.automation = automation
    if probesCodexAtLaunch {
      codexProbe.warm(executablePath: toolchain.codexExecutablePath)
    }
  }

  /// Snapshot runs only (`Snapshot/`): a scripted process shown as an agent tile in `project`'s grid,
  /// so agent states (Working, Waiting) can be pictured without a real agent. Never a claude or codex
  /// CLI; never tracked in the Agents list or saved for relaunch.
  @discardableResult
  func launchStandIn(_ request: SessionLaunchRequest, label: String, project: ProjectContext) throws -> UUID {
    try registry.create(
      request: request, metadata: SessionPaneMetadata(kind: .agent, label: label, projectID: project.id))
  }

  /// Whether Corc can post its own waiting banner on screen — alerts on and macOS shows them
  /// (`AgentBannerEnvironment.canPostWaitingBanners`), kept current by `WaitingAlertMonitor`. Every
  /// launch and relaunch reads it: while it is true, the agent quiets Claude's own banners. Held here
  /// because a relaunch starts off the main thread, where the settings store and the permission
  /// cannot be read. False until set: the worst case is two banners, never none.
  public var canPostWaitingBanners: Bool {
    get { isPostingWaitingBanners.value }
    set { isPostingWaitingBanners.set(newValue) }
  }

  /// Resolve and launch. Fail-closed: an unsupported subscription/blank model/missing executable path
  /// throws from the resolver before anything is spawned; a launch failure (bad executable, spawn
  /// error) throws from the registry. Either way, no silent fallback to a shell.
  ///
  /// On success, records the session for the multi-agent list AND persists its launch intent to disk
  /// (best-effort — see `persistDescriptor`) so it can be offered for relaunch on the next app open.
  ///
  /// A new Claude conversation is given its session id up front (`--session-id`) so Relaunch can
  /// resume it; a Codex conversation cannot take one, so its id is found while it runs (see
  /// `bindCodexConversation`) and written into the record and the saved entry. Codex runs with
  /// `--no-daemon` whenever the installed CLI offers it: codex-cli 0.157 otherwise runs the
  /// conversation in a shared background server, and the pane's own process never writes it.
  ///
  /// It starts on a thread of its own, as a relaunch starts off the main thread (K1c): its automation reads
  /// the CLI's version as it is now (`AgentAutomationLaunchPlanner.launchVersion`). Claude rewrites its own
  /// binary, at the same version too, and the main thread may only read the cache, where the first launch
  /// after a rewrite would find "unknown" and run with no writes, no message tools and no team hooks for
  /// its life. The check takes milliseconds; one that fails or times out is "unknown", as before.
  @discardableResult
  public func launch(
    subscription: Subscription, model: String, project: ProjectContext
  ) async throws -> AgentLaunchOutcome {
    let id = UUID()
    let sessionID = UUID()
    return try await OwnThread.run { [self] in
      // Its launch lookups as on the main thread before K1c: none waited for (corc4's B9 rule).
      try start(
        subscription: subscription, model: model, project: project,
        launch: .new(sessionID: sessionID), conversation: Self.newConversation(subscription, sessionID: sessionID),
        id: id, decision: .firstLaunch(paneID: id), nameModel: nil, lookupWait: .never)
    }
  }

  /// Launch into the agent's OWN COPY of the repository: a new `cos/…` worktree next to it, made from
  /// the folder's current commit (uncommitted and ignored files are not copied). Order and failure
  /// handling are `OwnCopyLaunch`'s (tested in OrchestrationCore): the saved sessions file must be
  /// readable, the copy is recorded before it is made, locked for the agent, then the agent starts —
  /// and a failure unlocks, rolls the unused copy back, and forgets it. `onQueued` fires when another
  /// copy of the same repository is still being made.
  public func launchInOwnCopy(
    subscription: Subscription, model: String, project: ProjectContext, taskName: String?,
    onQueued: @escaping @Sendable () -> Void
  ) async throws -> AgentLaunchOutcome {
    let id = UUID()
    let sessionID = UUID()
    let conversation = Self.newConversation(subscription, sessionID: sessionID)
    let warning = LockedValue<String?>(nil)
    // Review L1: the agent counts as running from the copy's record to its live pane (`runningAgentIDs`).
    let launched = try await ownCopyLaunches.during(id) {
      try await OwnCopyLaunch.run(
        OwnCopyLaunchSteps(
          checkSavedSessions: { [descriptorStore] in _ = try descriptorStore.load() },
          createCopy: { [worktreeCreator, descriptorStore, automation] record in
            // Every copy a saved session records — removed ones too — keeps its folder and branch, so a
            // new copy never takes over a removed one's name (O1).
            let reserved = try descriptorStore.load().compactMap { saved in
              saved.worktree.map { ReservedCopy(path: $0.path, branch: $0.branch) }
            }
            let request = WorktreeRequest(
              projectFolder: project.url, taskName: taskName, provider: subscription.provider.rawValue, date: Date(),
              reserved: reserved)
            let created = try await worktreeCreator.create(
              request, onQueued: onQueued, beforeCreating: { try await record(Self.agentWorktree($0)) })
            let worktree = Self.agentWorktree(created)
            // Its launch lookups (status line, MED-4) are read while the copy is locked (review-f2 B9).
            automation?.warmLaunchLookups(launchDirectories: [worktree.launchDirectory])
            return worktree
          },
          saveDescriptor: { [self] worktree in
            try saveDescriptor(
              AgentSessionDescriptor(
                id: id, subscription: subscription, model: model, project: project, conversation: conversation,
                worktree: worktree))
          },
          forgetDescriptor: { [self] in try forgetDescriptor(id) },
          lockCopy: { [self] worktree in try await lock(worktree, for: id) },
          unlockCopy: { [self] worktree in try await unlock(worktree, for: id) },
          rollBackCopy: { [worktreeCreator] worktree in try await worktreeCreator.rollback(Self.createdWorktree(worktree)) },
          spawn: { [self] worktree in
            // On a thread of its own: its version check never holds a pool thread (review-kickoff LOW-5).
            let outcome = try await OwnThread.run { [self] in
              try start(
                subscription: subscription, model: model, project: project, launch: .new(sessionID: sessionID),
                conversation: conversation, worktree: worktree, id: id, decision: .firstLaunch(paneID: id),
                nameModel: nil, lookupWait: .briefly)
            }
            warning.set(outcome.persistenceWarning)
            return outcome.id
          },
          createLeftCopyBehind: Self.createLeftCopyBehind))
    }
    return AgentLaunchOutcome(id: launched.id, persistenceWarning: warning.value)
  }

  /// A launch form targets `launchDirectory`: its launch lookups (status line, MED-4) are read ahead, off
  /// the main thread (review-f2 B9).
  public func warmLaunchLookups(launchDirectory: String) {
    automation?.warmLaunchLookups(launchDirectories: [launchDirectory])
  }

  /// A new conversation: Claude is told its id up front; Codex's is found while it runs.
  static func newConversation(_ subscription: Subscription, sessionID: UUID) -> AgentConversation {
    AgentConversation(
      sessionID: subscription.provider == .claude ? sessionID.uuidString.lowercased() : nil, startedAt: Date())
  }

  /// Relaunch an exited agent pane: resume its conversation in a new pane. The old pane stays
  /// registered — the caller swaps it out of its layout, then `close`s it, so a refresh in between can
  /// never drop the slot. Throws when the conversation cannot be resumed. Runs off the main thread: an
  /// unidentified Codex session's lookup scans its rollout folder.
  public func relaunch(_ id: UUID) async throws -> AgentLaunchOutcome {
    guard let record = tracker.record(for: id), let pane = registry.pane(id) else {
      throw SessionRegistryError.unknownPane(id)
    }
    return try await resume(
      paneID: id, saved: record.descriptor, subscription: record.subscription, model: record.model,
      project: record.project, worktree: record.worktree, conversation: record.conversation,
      endedAt: Self.wallClock(ofExit: pane.activity.snapshot()), nameOrdinal: record.nameOrdinal,
      nameModel: record.nameModel)
  }

  /// Relaunch a saved session ("Previous sessions"): resume its conversation. When the session ran in
  /// THIS app run and its pane is still registered, its known exit time and latest conversation are
  /// used; otherwise the exit time was never saved, so a Codex session whose conversation was not
  /// identified while it ran fails plainly instead of searching up to now. Off the main thread, like
  /// `relaunch(_:)`. When that pane is still a cell (it exited this app run), the new pane takes its
  /// cell (`takeCellReplacements`), as a Relaunch from the cell does — never a cell of its own.
  public func relaunch(descriptor saved: AgentSessionDescriptor) async throws -> AgentLaunchOutcome {
    // After a crash past a won cutover the entry can still name the predecessor: the journal (read after
    // launch recovery) names the successor, its conversation and account (I8, review-f3 B1).
    let lineage = await automation?.lineage(
      of: saved.agentID, expectingHistory: AgentRelaunchPlan.expectsHistory(saved)) ?? .empty
    let (descriptor, isRebuilt) = RecoveredDescriptor.forRelaunch(saved, lineage: lineage)
    let pane = registry.pane(descriptor.id)
    let latest = isRebuilt ? nil : tracker.record(for: descriptor.id)?.conversation
    return try await resume(
      paneID: descriptor.id, saved: descriptor, subscription: descriptor.subscription, model: descriptor.model,
      project: descriptor.project, worktree: descriptor.worktree, isWorktreeRemoved: descriptor.isWorktreeRemoved,
      conversation: latest ?? descriptor.conversation,
      endedAt: pane.flatMap { Self.wallClock(ofExit: $0.activity.snapshot()) },
      nameOrdinal: tracker.record(for: descriptor.id)?.nameOrdinal ?? descriptor.nameOrdinal,
      nameModel: descriptor.nameModel, replacesCell: pane != nil)
  }

  /// History's Resume This Session (CT-151): an old generation's conversation in a NEW pane of
  /// `runningPane`'s project and Own copy, through this same resume, as a new agent — its own saved entry
  /// (`HistoryResume.Resume.savedEntry`) and lineage. Never rebuilt onto the running session: that is
  /// Relaunch's step (`RecoveredDescriptor`), and its entry and lineage stay as they are.
  public func resumeFromHistory(_ old: HistoryResume.Resume, besides runningPane: UUID) async throws -> AgentLaunchOutcome {
    guard let running = tracker.record(for: runningPane) else { throw SessionRegistryError.unknownPane(runningPane) }
    let saved = old.savedEntry(id: UUID(), besides: running)
    return try await resume(
      paneID: saved.id, saved: saved, subscription: saved.subscription, model: saved.model, project: saved.project,
      worktree: saved.worktree, conversation: saved.conversation, endedAt: nil, nameOrdinal: nil,
      nameModel: saved.nameModel, asNewAgent: true)
  }

  /// Project `projectID`'s relaunches from "Previous sessions" whose old pane is still a cell, for its
  /// grid to swap in (each is handed out once).
  public func takeCellReplacements(projectID: String) -> [PaneReplacements.Replacement] {
    cellReplacements.take(projectID: projectID)
  }

  /// `paneID` is the session being resumed — the one session whose conversation is not a claim
  /// against itself. An Own-copy session resumes inside its copy (never the main folder — see
  /// `AgentResumePlanner.resumeDirectory`); its old lock is released (that agent has exited) and the
  /// copy is locked again for the new one. The copy itself is never rolled back here: it holds the
  /// agent's work. `nameOrdinal`: the session's number, which the new pane takes back while it is free;
  /// `nameModel`: the model its name shows (`AgentSessionRecord.nameModel`; nil: `model`).
  /// `saved`: the session's entry — its agent's lineage decides whether the relaunch is the same agent's
  /// next generation or, for a retired generation, a new agent (I1). `asNewAgent` (History's Resume This
  /// Session): a new agent's first launch, whatever the lineage says; nothing of `saved`'s agent rolls back
  /// or carries over.
  private func resume(
    paneID: UUID, saved: AgentSessionDescriptor, subscription: Subscription, model: String, project: ProjectContext,
    worktree: AgentWorktree?, isWorktreeRemoved: Bool = false, conversation: AgentConversation?, endedAt: Date?,
    nameOrdinal: Int?, nameModel: String?, replacesCell: Bool = false, asNewAgent: Bool = false
  ) async throws -> AgentLaunchOutcome {
    let directory = try AgentResumePlanner.resumeDirectory(
      project: project, worktree: worktree, isWorktreeRemoved: isWorktreeRemoved,
      directoryExists: SessionLauncher.isDirectory)
    // Live check + lookup + route + claim in ONE lookup-queue step; the claim holds until the start
    // is done. An Own-copy launch in progress counts as running (`OwnCopyLaunches.isRunning`).
    let (sessionID, codexRoute) = try await onLookupQueue { [self] in
      if ownCopyLaunches.isRunning(paneID, live: { livePaneIDs }) {
        throw AgentResumeError.conversationStillRunning(subscription.provider)
      }
      var codexRoute: CodexResumeRoute?
      let sessionID = try reservations.claim(subscription.provider, alreadyRunning: liveConversationIDs) {
        let sessionID = try resumeSessionID(
          paneID: paneID, subscription: subscription, directory: directory, conversation: conversation,
          endedAt: endedAt)
        if subscription.provider == .codex {
          codexRoute = try codexResumeRoute(
            sessionID, subscription: subscription, liveConversationIDs: liveConversationIDs)
        }
        return sessionID
      }
      return (sessionID, codexRoute)
    }
    let newPaneID = UUID()
    let decision: AgentRelaunchDecision
    if asNewAgent {
      decision = .firstLaunch(paneID: newPaneID)
    } else {
      // A rotation of the exited session rolls back first: its staged successor would keep the agent and
      // its name number until the rotation ended (review-i1c N-E).
      await automation?.relaunching(saved.agent)
      decision = await relaunchDecision(of: saved, newPaneID: newPaneID)
    }
    defer { launchingAgents.release(decision.identity.agent.agentID) }
    if !asNewAgent, case .newAgent(let agent) = decision.identity {
      automation?.relaunched(saved.agentID, asNewAgent: agent.agentID)
    }
    let outcome = try await reservations.launch(sessionID) {
      try await startResumed(
        sessionID, paneID: paneID, newPaneID: newPaneID, decision: decision, subscription: subscription,
        model: model, project: project, worktree: worktree, codexRoute: codexRoute, nameOrdinal: nameOrdinal,
        nameModel: nameModel, replacesCell: replacesCell, isRelaunch: !asNewAgent)
    }
    // The limit watch looks for the wait this conversation had (#86 I8).
    automation?.resumedPaneStarted(outcome.id)
    return outcome
  }

  /// Who a relaunch of `saved` is (I1), by `AgentRelaunchPlan` from its agent's lineage — read off the main
  /// thread — and the agents this process runs or is starting. The decided agent is held in
  /// `launchingAgents` until the caller releases it (its pane is tracked by then), so two relaunches never
  /// both start one agent.
  private func relaunchDecision(of saved: AgentSessionDescriptor, newPaneID: UUID) async -> AgentRelaunchDecision {
    let lineage = await automation?.lineage(
      of: saved.agentID, expectingHistory: AgentRelaunchPlan.expectsHistory(saved)) ?? .empty
    return launchingAgents.claim { launching in
      AgentRelaunchPlan.decide(
        saved: saved, lineage: lineage, liveAgents: liveAgentIDs.union(launching), newAgentID: AgentID(newPaneID))
    }
  }

  /// The agents a live pane of this process runs (MED-5) — a hidden successor's too: it runs its agent
  /// though no listing shows it.
  private var liveAgentIDs: Set<AgentID> {
    let live = livePaneIDs
    return Set(tracker.allRecords.filter { live.contains($0.id) }.map(\.agent.agentID))
      .union(staging.all.map(\.agent.agentID))
  }

  /// How to resume Codex conversation `sessionID`, from who holds it open right now (see
  /// `CodexResumeRoute`): one running in a Corc session says so first; only a verified Codex
  /// server of this account is resumed through; any other holder fails the relaunch plainly.
  private func codexResumeRoute(
    _ sessionID: String, subscription: Subscription, liveConversationIDs: Set<String>
  ) throws -> CodexResumeRoute {
    let daemonPID = toolchain.codexHomeByWorkspace[subscription.workspace].flatMap {
      CodexDaemonRecord.runningDaemonPID(codexHome: URL(fileURLWithPath: $0))
    }
    return try CodexResumeRoute.decide(
      sessionID: sessionID, liveConversationIDs: liveConversationIDs,
      holders: CodexConversationLocator.pidsHoldingForWrite(conversation: sessionID), daemonPID: daemonPID)
  }

  private func startResumed(
    _ sessionID: String, paneID: UUID, newPaneID id: UUID, decision: AgentRelaunchDecision,
    subscription: Subscription, model: String, project: ProjectContext, worktree: AgentWorktree?,
    codexRoute: CodexResumeRoute?, nameOrdinal: Int?, nameModel: String?, replacesCell: Bool, isRelaunch: Bool
  ) async throws -> AgentLaunchOutcome {
    let resumed = AgentConversation(sessionID: sessionID, startedAt: Date())
    // On a thread of its own: its version check never holds a pool thread (review-kickoff LOW-5).
    guard let worktree else {
      return try await OwnThread.run { [self] in
        try start(
          subscription: subscription, model: model, project: project, launch: .resume(sessionID: sessionID),
          conversation: resumed, id: id, decision: decision, replacing: [paneID],
          codexRoute: codexRoute, preferredOrdinal: nameOrdinal, nameModel: nameModel, lookupWait: .briefly,
          replacesCellOf: replacesCell ? paneID : nil, isRelaunch: isRelaunch)
      }
    }
    try? await unlock(worktree, for: paneID)
    try await lock(worktree, for: id)
    do {
      return try await OwnThread.run { [self] in
        try start(
          subscription: subscription, model: model, project: project, launch: .resume(sessionID: sessionID),
          conversation: resumed, worktree: worktree, id: id, decision: decision,
          replacing: [paneID], codexRoute: codexRoute, preferredOrdinal: nameOrdinal, nameModel: nameModel,
          lookupWait: .briefly, replacesCellOf: replacesCell ? paneID : nil, isRelaunch: isRelaunch)
      }
    } catch {
      try? await unlock(worktree, for: id)
      throw error
    }
  }

  /// Runs `body` on `codexLookupQueue`: a Codex lookup can scan a whole rollout folder, and two
  /// lookups must never both take the same unclaimed conversation.
  private func onLookupQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      codexLookupQueue.async { continuation.resume(with: Result { try body() }) }
    }
  }

  private func resumeSessionID(
    paneID: UUID, subscription: Subscription, directory: String, conversation: AgentConversation?,
    endedAt: Date?
  ) throws -> String {
    try resumePlanner.resumeSessionID(
      provider: subscription.provider, conversation: conversation, projectDirectory: directory,
      endedAt: endedAt, liveConversationIDs: liveConversationIDs,
      claudeTranscriptExists: { [toolchain] id in
        guard let configDir = toolchain.claudeConfigDirByWorkspace[subscription.workspace] else { return false }
        return ClaudeConversationLocator.transcriptExists(
          configDirectory: URL(fileURLWithPath: configDir), sessionID: id)
      },
      codexClaims: { [self] in
        try codexClaims(
          for: paneID, subscription: subscription, projectDirectory: directory,
          excludingRolloutsHeldOpenElsewhere: true)
      },
      codexMetas: { [self] in
        guard let conversation else { return [] }
        return codexFolderMetas(subscription: subscription, since: conversation.startedAt)
      })
  }

  /// `replacing`: the saved session a relaunch continues — its saved entry is updated in place, never
  /// duplicated (see `AgentSessionPersistence.upsert`). `worktree`: the agent's own copy — it runs in
  /// the copy's `launchDirectory` but stays in `project`'s grid, with the copy's branch on its tile.
  /// `codexRoute`: how a Codex resume runs (see `CodexResumeRoute`). `preferredOrdinal`: a relaunch's
  /// number, kept while no other agent of its kind in the project has it (`AgentName`). `nameModel`: the
  /// model its name shows, and so its kind for the number (`AgentSessionRecord.nameModel`; nil: `model`).
  /// `lookupWait`: how long its launch lookups may take (`LaunchLookupWait`: a New Session waits for none).
  /// `replacesCellOf`: the old pane whose cell the new one takes (a relaunch from "Previous sessions"),
  /// recorded as soon as the new pane exists, so no grid refresh shows it in a cell of its own.
  /// `decision`: the agent and generation this pane runs and why (launch or relaunch), whether its journal
  /// should hold earlier generations (A23), and whether its lineage lets automation write (MED-6).
  /// `isRelaunch`: a Relaunch of this agent's own conversation, which keeps its effort. History's Resume carries nothing.
  private func start(
    subscription: Subscription, model: String, project: ProjectContext, launch: AgentConversationLaunch,
    conversation: AgentConversation, worktree: AgentWorktree? = nil, id: UUID, decision: AgentRelaunchDecision,
    replacing: Set<UUID> = [], codexRoute: CodexResumeRoute? = nil,
    preferredOrdinal: Int? = nil, nameModel: String?, lookupWait: LaunchLookupWait, replacesCellOf oldPaneID: UUID? = nil,
    isRelaunch: Bool = false
  ) throws -> AgentLaunchOutcome {
    let name = AgentName.reserve(
      id, subscription: subscription, model: model, nameModel: nameModel, projectID: project.id,
      preferred: preferredOrdinal, among: { [tracker, registry] in tracker.allRecords.filter { registry.pane($0.id) != nil } },
      excluding: replacing, in: nameReservations)
    // Held until this agent is in the grid (recorded below), or its start failed.
    defer { nameReservations.release(id) }
    let record = AgentSessionRecord(
      id: id, subscription: subscription, model: model, project: project, conversation: conversation,
      worktree: worktree, nameOrdinal: name.ordinal, agent: decision.identity.agent, savedAgent: decision.savedAgent,
      resumesConversation: launch.isResume, nameModel: name.nameModel)
    let isCodex = subscription.provider == .codex
    let codexLaunch = isCodex ? codexLaunchChoice(launch, route: codexRoute) : nil
    // ONE read of the login environment for this launch: the banner rule and the spawn use the same
    // base, even if a second try at a slow login shell switches it in between (review-envretry L2).
    let baseEnvironment = launchEnvironment.baseEnvironment
    // Makes `agents/<id>/` before the CLI can run a hook (the hook never makes it), §3.6.
    let automationArguments = automation?.prepareLaunch(
      agent: decision.identity.agent, subscription: subscription, launchDirectory: record.launchDirectory, kickoff: nil,
      lineage: decision.lineage, runsThroughCodexDaemon: isCodex && !(codexLaunch?.withoutDaemon ?? false),
      lookupWait: lookupWait)
    // A Relaunch keeps its effort, as a rotation's fresh session does (CX8d). Nothing about permissions: `codex resume` restores them itself (`CodexRelaunchCarry`). With typing off it goes as it did.
    let effort = isRelaunch && isCodex && automationArguments?.parts.writes == true ? codexRelaunchEffort(launch, subscription: subscription, model: model) : nil
    let request = try resolver.resolve(
      subscription: subscription, model: model, projectDirectory: record.launchDirectory, conversation: launch,
      setsWorkingDirectory: worktree != nil, codexWithoutDaemon: codexLaunch?.withoutDaemon ?? false,
      banners: .agent(canPostWaitingBanners: canPostWaitingBanners, baseEnvironment: baseEnvironment),
      automation: automationArguments, codexEffort: effort)
    let metadata = SessionPaneMetadata(
      kind: .agent, label: record.name, projectID: project.id, worktreeBranch: worktree?.branch)
    // Codex never draws if its start-up color queries wait for the view (see
    // `TerminalColorQueryResponder`); they are answered from the read loop instead, with the colors
    // the pane's view has (the theme's, live). Claude's are left to the view: it waits for the view's
    // DA1 answer anyway (themes plan A2).
    if isCodex {
      try registry.create(
        request: request, metadata: metadata, id: id, baseEnvironment: baseEnvironment,
        answeringColorQueriesFrom: TerminalThemeState.liveColors)
    } else {
      try registry.create(request: request, metadata: metadata, id: id, baseEnvironment: baseEnvironment)
    }
    if let oldPaneID {
      cellReplacements.record(old: oldPaneID, new: id, projectID: project.id)
    }
    tracker.record(record)
    // Its process, tracked for retirement and the bridge's caller check (`AgentLauncher+Successor`).
    trackProcess(of: id, agent: decision.identity.agent)
    let process = automationArguments == nil ? nil : spawnedProcess(of: id)
    let warning = persistDescriptor(record.descriptor, replacing: replacing)
    // After the save: the entry moves to the new generation only once its start is in the journal.
    if automationArguments != nil {
      recordGenerationStart(
        record, process: process, reason: decision.identity.reason, expectsHistory: decision.expectsHistory)
    }
    if isCodex, conversation.sessionID == nil {
      scheduleCodexBinding(id)
    }
    if isCodex, case .resume(let sessionID) = launch {
      if codexLaunch?.withoutDaemon == true {
        scheduleCodexResumeCheck(id, expected: sessionID)
      } else {
        scheduleCodexForkWatch(id, expected: sessionID, launchedAt: conversation.startedAt)
      }
    }
    if let worktree {
      scheduleExitCheck(id, worktree: worktree)
    }
    // Started off the main thread: its view is made on the next main-queue turn, off window. Its frames wait in the pane's log.
    DispatchQueue.main.async { [self] in
      MainActor.assumeIsolated { makeViewAtStart(of: id, provider: subscription.provider) }
    }
    let warnings = [codexLaunch?.warning, warning].compactMap { $0 }
    return AgentLaunchOutcome(id: id, persistenceWarning: warnings.isEmpty ? nil : warnings.joined(separator: " "))
  }

  /// Pane `id`'s CLI process, read right after the spawn, so launch recovery can end a survivor by its
  /// identity (I8).
  private func spawnedProcess(of id: UUID) -> AgentProcessIdentity? {
    guard let pane = registry.pane(id) else { return nil }
    return ProcessStartIdentity.read(pid: pane.session.childPID).map {
      AgentProcessIdentity(pid: $0.pid, startMicroseconds: $0.startMicroseconds)
    }
  }

  /// The generation's start in its agent's journal, off the main thread; only for a launch that got
  /// automation (no journal write otherwise). Once the start landed, the saved entry names the new
  /// generation (`generationRecorded`); until then, and for good when it never lands, the one it resumed
  /// (review-i1a LOW-1).
  private func recordGenerationStart(
    _ record: AgentSessionRecord, process: AgentProcessIdentity?, reason: GenerationReason, expectsHistory: Bool
  ) {
    guard let automation else { return }
    let start = GenerationStart(
      generation: record.agent.generation, reason: reason, account: record.subscription, model: record.model,
      conversation: record.conversation?.sessionID.flatMap(ConversationID.init))
    Task.detached(priority: .utility) { [weak self] in
      let load = await automation.recordLaunch(
        start, of: record.agent.agentID, process: process, expectingHistory: expectsHistory)
      guard AgentLaunchRecord.landed(start.generation, in: load) else { return }
      self?.generationRecorded(record.id)
    }
  }

  /// Session `id`'s generation is in its agent's journal: its saved entry names it now — only an entry
  /// still saved, and never an older generation (`AgentSessionPersistence.recordGeneration`).
  private func generationRecorded(_ id: UUID) {
    guard let recorded = tracker.launchRecorded(id) else { return }
    do {
      try descriptorQueue.sync {
        try AgentSessionPersistence.recordGeneration(
          recorded.agent, of: id, load: descriptorStore.load, save: descriptorStore.save)
      }
    } catch {
      NSLog("Corc: couldn't save a session's new generation: \(message(for: error))")
    }
  }

  /// The effort a Relaunch of a Codex conversation keeps, from its own rollout (`CodexRelaunchCarry`). Nil for a new conversation. Reads the disk.
  private func codexRelaunchEffort(_ launch: AgentConversationLaunch, subscription: Subscription, model: String) -> String? {
    guard case .resume(let sessionID) = launch, let home = toolchain.codexHomeByWorkspace[subscription.workspace] else { return nil }
    let sessions = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("sessions", isDirectory: true)
    return CodexRelaunchCarry.effort(sessionsDirectory: sessions, conversation: sessionID, model: model)
  }

  /// Whether a Codex launch passes `--no-daemon`, and what to tell Chase when that couldn't be
  /// checked. A new conversation needs the flag to be bound at all (the pane's own process must
  /// write it); a resume uses it only when nobody holds the conversation (`CodexResumeRoute`).
  func codexLaunchChoice(
    _ launch: AgentConversationLaunch, route: CodexResumeRoute?
  ) -> (withoutDaemon: Bool, warning: String?) {
    let options = codexProbe.options(executablePath: toolchain.codexExecutablePath)
    switch launch {
    case .new:
      guard let options else {
        return (false, "Corc couldn't check this Codex's options, so Relaunch may not find this conversation.")
      }
      return (options.launchOffersNoDaemon, nil)
    case .resume:
      return ((route ?? .ownProcess) == .ownProcess && options?.resumeOffersNoDaemon == true, nil)
    }
  }

  /// Why a Codex session on `account` can't start unseen in `folder` (`CodexSuccessorCheck`): the installed
  /// Codex would run without `--no-daemon`, or the account's Codex config does not trust the folder. nil
  /// for Claude. Reads the config file.
  func codexSuccessorRefusal(account: Subscription, folder: String) async -> String? {
    guard account.provider == .codex else { return nil }
    let runsWithoutDaemon = codexLaunchChoice(.new(sessionID: UUID()), route: nil).withoutDaemon
    let folderRefusal: String?
    if let codexHome = toolchain.codexHomeByWorkspace[account.workspace] {
      // Under `-p`, a trust answer lives in Corc's file (CX2): read it as a layer only when this launch will load it.
      let automation = automation
      let usesProfile = await OwnThread.run {
        automation?.launchLoadsCodexProfile(
          subscription: account, launchDirectory: folder, runsThroughCodexDaemon: !runsWithoutDaemon) ?? false
      }
      // git runs on a thread of its own (review-cx3 L2).
      folderRefusal = await CodexProjectTrust.refusal(folder: folder, codexHome: codexHome, usesProfile: usesProfile)
    } else {
      folderRefusal = CodexProjectTrust.notTrustedReason  // no Codex home: refused too
    }
    return CodexSuccessorCheck.refusal(runsWithoutDaemon: runsWithoutDaemon, folderRefusal: folderRefusal)
  }

  /// Why a Claude session on `account` can't start unseen in `folder` (CT-78, review-f3 B2): the account's
  /// Claude never trusted the folder, or asks about it again for its own settings, so the fresh session
  /// would wait at its trust dialog and roll back after 5 minutes; or its config can't be read for sure
  /// (fail closed). Each has its own reason (`ClaudeProjectTrust.refusal`). nil for Codex. Reads the
  /// account's config file — only its projects' trust — and the folder's own settings files.
  func claudeSuccessorRefusal(account: Subscription, folder: String) -> String? {
    guard account.provider == .claude else { return nil }
    let name = AccountName.of(account, among: toolchain.accounts.map(\.subscription))
    let file = ClaudeProjectTrust.configFile(for: account, toolchain: toolchain, home: NSHomeDirectory())
    return ClaudeProjectTrust.refusal(ClaudeProjectTrust.verdict(folder: folder, configFile: file), account: name)
  }

  /// Every agent that is running right now, as the folder it runs in — to tell whether another agent
  /// is already working in a folder (`WorkspaceOverlap`). `excluded`: a pane that never counts — the
  /// exited session a Relaunch ask's "Use <other>" takes the place of (review-hres S7).
  public func liveLaunchDirectories(excluding excluded: UUID? = nil) -> [String] {
    let live = livePaneIDs
    return tracker.allRecords.filter { live.contains($0.id) && $0.id != excluded }.map(\.launchDirectory)
  }

  private static func agentWorktree(_ created: CreatedWorktree) -> AgentWorktree {
    AgentWorktree(
      path: created.path, branch: created.branch, baseCommit: created.baseCommit, baseBranch: created.baseBranch,
      launchDirectory: created.launchDirectory, repositoryToplevel: created.repositoryToplevel)
  }

  private static func createdWorktree(_ worktree: AgentWorktree) -> CreatedWorktree {
    CreatedWorktree(
      path: worktree.path, branch: worktree.branch, baseCommit: worktree.baseCommit, baseBranch: worktree.baseBranch,
      launchDirectory: worktree.launchDirectory, repositoryToplevel: worktree.repositoryToplevel)
  }

  /// A failed create that may have left our branch or folder behind — its record is then kept, so the
  /// leftover stays known as Corc's.
  private static func createLeftCopyBehind(_ error: Error) -> Bool {
    switch error as? WorktreeError {
    case .createLeftovers?, .rollbackFailed?: true
    case .createBlockedByExistingFolder(_, let leftoverBranch, _)?: leftoverBranch != nil
    default: false
    }
  }

  /// Plain-English text for any launch/relaunch/saved-session error, naming the saved sessions file
  /// (home shown as `~`) when the error is about it.
  public func message(for error: Error) -> String {
    AgentLaunchMessage.text(
      for: error,
      savedSessionsFile: AgentLaunchMessage.abbreviatingHome(
        descriptorStore.fileURL.path, home: NSHomeDirectory()))
  }

  /// A shown agent pane; nil for a staged successor (I22).
  public func pane(_ id: UUID) -> SessionPane? {
    paneCollection.pane(id)
  }

  /// The own copy agent `id` runs in; nil when it runs in the project folder (or isn't tracked).
  public func worktree(of id: UUID) -> AgentWorktree? {
    tracker.record(for: id)?.worktree
  }

  /// The account agent `id` runs on — the one its Relaunch resumes on; a staged successor's too, for the
  /// signals that watch it; nil when it isn't tracked.
  public func subscription(of id: UUID) -> Subscription? {
    tracker.record(for: id)?.subscription ?? staging.successor(id)?.record.subscription
  }

  /// The agent and generation pane `id` runs — a staged successor's too, for the signals that watch it;
  /// nil when it isn't tracked.
  public func agent(of id: UUID) -> AgentRef? {
    tracker.record(for: id)?.agent ?? staging.successor(id)?.agent
  }

  /// Agent `id` runs in an Own copy whose folder is gone, so its Relaunch can only fail, by the rule the
  /// resume itself uses (`AgentResumePlanner.resumeDirectory`). Reads the disk: call it off the main
  /// thread.
  public func ownCopyIsGone(_ id: UUID) -> Bool {
    guard let record = tracker.record(for: id), record.worktree != nil else { return false }
    let directory = try? AgentResumePlanner.resumeDirectory(
      project: record.project, worktree: record.worktree, directoryExists: SessionLauncher.isDirectory)
    return directory == nil
  }

  /// This project's agent panes (running or exited), oldest launch first. Never a staged successor
  /// (I22): every listing below goes through `paneCollection`.
  public func panes(projectID: String) -> [SessionPane] {
    paneCollection.panes(projectID: projectID)
  }

  /// Every agent pane, across all projects (the waiting-alert monitor and the attention dots watch them
  /// all).
  public var allPanes: [SessionPane] {
    paneCollection.allPanes
  }

  /// Every agent pane id, across all projects.
  public var activeSessionIDs: Set<UUID> {
    paneCollection.activeSessionIDs
  }

  /// Stops the live process and drops it from the multi-agent list. Deliberately does NOT remove the
  /// persisted descriptor — stopping is not discarding launch intent; the whole point of persistence is
  /// that a stopped session stays offerable for relaunch (see the type's honesty-constraint doc).
  /// The pane leaves every list at once; its teardown (bounded, up to ~750 ms) runs off the main thread.
  /// A predecessor a successor replaced (its grid closes it) is retired first (A8): SIGTERM, up to 3 s,
  /// then the SIGKILL sweep of its tracked tree, waiting for the rotation's own retirement if that runs.
  /// Only then the pane's own teardown runs, which finds nothing left unless the sweep missed a process
  /// (review-i1c B3's honest limit). Either way the tracked process is forgotten after it.
  public func close(_ id: UUID) {
    let agent = agentOfPane(id)
    // A replaced predecessor's record is gone: its copy is its agent's, which its successor runs in.
    let worktree = tracker.record(for: id)?.worktree ?? agent.flatMap { copy(ofAgent: $0, besides: id) }
    tracker.remove(id)
    guard let pane = registry.detach(id) else { return }
    guard retiringPanes.value.contains(id) else {
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        pane.close()
        processes.forget(id)
        // Only after the process is gone: the lock guards a copy an agent is using.
        if let worktree { unlockAfterExit(worktree, for: id, agent: agent) }
      }
      return
    }
    // lane-mark15 item 1 (d): the copy's lock follows the agent to its fresh session now, never released here, so a CLI held for a `git` keeps no lock from anyone.
    if let worktree { unlockAfterExit(worktree, for: id, agent: agent, mayRelease: false) }
    Task.detached { [self] in
      // The rotation's own retirement may be running: the tree ends one at a time, then has nothing left. lane-mark14: as retire ends it, never a `git` and never a spared
      // orphan; and while the CLI is held for a `git` (left running, lane-mark16 item 2), the pane's teardown waits, since it would end that `git` with the CLI's group.
      // lane-mark16 item 3: also past 15 minutes of that; this task holds the pane until then, so the app's quit still finds it and ends it.
      await processes.endKeepingGit(id)
      pane.close()
      processes.forget(id)
      retiringPanes.update { $0.remove(id) }
      if let worktree { unlockAfterExit(worktree, for: id, agent: agent) }
    }
  }

  /// The multi-agent list for this app run: every launched session's metadata paired with a
  /// running/exited status. Running = the pane is registered and its drain thread has not recorded an
  /// exit — exact, and still correct after the child is reaped (a `kill(pid, 0)` probe is not).
  public func sessions() -> [AgentSessionListItem] {
    tracker.sessions(isRunning: { [registry] id in
      guard let pane = registry.pane(id) else { return false }
      return pane.activity.snapshot().exit == nil
    })
  }

  public func select(_ id: UUID) {
    tracker.select(id)
  }

  public var selectedID: UUID? {
    tracker.currentSelectedID
  }

  /// Agent panes whose process is still running. Private: what counts as running also includes the
  /// Own-copy launches in progress (`runningAgentIDs`, `liveDescriptorIDs`).
  private var livePaneIDs: Set<UUID> {
    paneCollection.livePaneIDs
  }

  /// What the Worktrees sheet counts as running: the live panes, plus every Own-copy launch in progress
  /// (its copy is recorded and made before its pane is live — review L1), read so none is missed.
  public var runningAgentIDs: Set<UUID> {
    ownCopyLaunches.runningAgentIDs(live: { livePaneIDs })
  }

  /// The saved sessions running right now, an Own-copy launch in progress included: the Agents sheet
  /// disables Relaunch for them (`OwnCopyLaunches.liveDescriptorIDs`).
  public func liveDescriptorIDs(_ descriptors: [AgentSessionDescriptor]) -> Set<UUID> {
    ownCopyLaunches.liveDescriptorIDs(descriptors, live: { livePaneIDs }, liveConversationIDs: liveConversationIDs)
  }

  /// Conversations a live agent pane is running right now, or a relaunch is starting — Relaunch never
  /// starts a second process on one of these.
  ///
  /// Read order matters: a relaunch's id moves from `reservations` to a live record (recorded, THEN
  /// released). Reading reservations first, then live panes, then records means an id in the middle
  /// of that move is seen in one place or the other — never in neither. A hidden successor's
  /// conversation counts too (review-i1c N-B); it moves to a record in one main-actor step at adopt,
  /// so it is read before and after the records.
  public var liveConversationIDs: Set<String> {
    let staged = stagedConversationIDs
    let reserved = reservations.ids
    let live = livePaneIDs
    let running = tracker.allRecords.filter { live.contains($0.id) }.compactMap { $0.conversation?.sessionID }
    return reserved.union(running).union(staged).union(stagedConversationIDs)
  }

}

/// A value read and written from more than one thread: the launch's non-blocking warning carried out
/// of the `spawn` step, whether Corc can post waiting banners, read by off-main relaunches, and the
/// successor bookkeeping (`AgentLauncher+Successor`).
final class LockedValue<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) { stored = value }

  var value: Value { lock.withLock { stored } }
  func set(_ newValue: Value) { lock.withLock { stored = newValue } }
  func update(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}
