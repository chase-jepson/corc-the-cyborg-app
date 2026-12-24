import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import OSLog
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SessionRotation
import TerminalCore
import TerminalTheming
import WorktreeCore

/// What adopt asks of the terminal views (I1b's `PaneTerminalCoordinator`), so a staged and then adopted
/// successor answers each startup query once (I28). A staged pane's headless terminal
/// (`StagedPaneTerminal`) reads its frames from its spawn; adopt stops it and takes the last sequence it
/// read. The pane is never hidden, so the view's first attach (`SessionPane.focus(sink:)`) replays its
/// output from frame 0. The view drops its own answers to the frames up to that sequence — the headless
/// terminal answered or skipped their queries — and answers every frame after it, replayed or live: the
/// headless terminal never read those (corc4's ruling). The views' store conforms (I1b's
/// `PaneTerminalCoordinator` path), and `AppModel` hands it to `AgentLauncher.adoptedSuccessorReplay`.
protocol AdoptedSuccessorReplay: Sendable {
  /// Called once per adopted successor whose headless terminal read anything, off the main actor,
  /// AFTER that terminal stopped and BEFORE the pane shows in any listing — so before any view of it can
  /// attach.
  func dropQueryAnswersInFirstReplay(of paneID: UUID, throughSequence: UInt64)
}

/// Why a successor did not start, in plain words (the rotation's rollback banner shows it).
enum SuccessorLaunchError: Error, LocalizedError {
  case predecessorNotRunning
  case automationOff
  /// `adoptedSuccessorReplay` is not wired: the fresh session could never be shown safely (I28).
  case noReplaySeam
  /// A Codex successor that can't run unseen (`CodexSuccessorCheck`): no `--no-daemon`, or a folder the
  /// account's Codex config does not trust.
  case codexRefused(String)
  /// A Claude successor in a folder the account's Claude never trusted (`ClaudeProjectTrust`, CT-78).
  case claudeRefused(String)
  /// The launch would start with other message tools than the kickoff names, either way (`KickoffToolsMismatch`):
  /// gone since (Settings ▸ Messages turned off during the rotation, say; review-f3b MF-2), or there though the
  /// kickoff says it has none (K1).
  case messageToolsChanged(KickoffToolsMismatch)

  var errorDescription: String? {
    switch self {
    case .predecessorNotRunning: "The session to hand off from isn't running here any more."
    case .automationOff: "Automation is off for this session, so a fresh session can't start from its handoff."
    case .noReplaySeam: "This build of Corc can't show a fresh session in the cell safely yet."
    case .codexRefused(let reason): reason
    case .claudeRefused(let reason): reason
    case .messageToolsChanged(.startsWithoutThem):
      "Its first prompt names its message tools, but it would start without them now."
    case .messageToolsChanged(.startsWithThem):
      "Its first prompt says it has no message tools, but it would start with them now."
    }
  }
}

/// One agent pane automation watches, shown or staged: the agent and generation it runs, and the account
/// (limit hits name it; the provider picks the transcript or rollout parsers).
struct AutomationPane: Sendable {
  let paneID: UUID
  let agent: AgentRef
  let subscription: Subscription
  let pane: SessionPane
}

/// Rotation's and failover's successors (core-three I1c, §3.8): a hidden pane with the kickoff as its
/// argv prompt (A7), adopt into the predecessor's cell, discard, and retirement by signal (A8). The
/// staged pane is in no listing, the tracker, the saved sessions or the name numbers until adopt (I22).
extension AgentLauncher: SuccessorLauncher {
  /// Starts `request.successor` in a hidden pane at its predecessor's cell size, in the predecessor's
  /// folder or Own copy, on a new conversation, with the kickoff as its initial prompt. Nothing is ever
  /// typed into it. Its generation and process go in the journal from the handle (the coordinator's
  /// `processAttached`), never from here.
  public func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle {
    // Refused before anything starts, so the rotation rolls back cleanly: without the views' replay seam
    // its adopt would have to refuse after the cutover (I28).
    guard canLaunchSuccessor else { throw SuccessorLaunchError.noReplaySeam }
    guard let predecessor = tracker.allRecords.first(where: { $0.agent == request.predecessor }),
      let predecessorPane = registry.pane(predecessor.id), predecessorPane.activity.snapshot().exit == nil
    else { throw SuccessorLaunchError.predecessorNotRunning }
    let (account, model) = (request.target.account, request.target.model)
    // A hidden Codex must run in its own process, in a folder it trusts (`CodexSuccessorCheck`).
    if let refusal = await codexSuccessorRefusal(account: account, folder: predecessor.launchDirectory) {
      throw SuccessorLaunchError.codexRefused(refusal)
    }
    // A hidden Claude must start in a folder its account trusts, or it waits at the trust dialog (CT-78).
    if let refusal = claudeSuccessorRefusal(account: account, folder: predecessor.launchDirectory) {
      throw SuccessorLaunchError.claudeRefused(refusal)
    }
    // Only a lineage that loaded lets the launch write (MED-6): otherwise the kickoff is refused below.
    let lineage = SuccessorAdoption.lineageUse(
      await automation?.lineage(of: request.successor.agentID, expectingHistory: true) ?? .empty)
    let sessionID = UUID()
    let paneID = UUID()
    // A carried `/model` change keeps the name the pane showed, and its number (K2).
    let nameModel = SuccessorAdoption.nameModel(
      keepsName: request.keepsName, account: account, model: model, replacing: predecessor)
    // Its number is held while it is staged: a launch of its kind meanwhile takes the next one (fix 2).
    let ordinal = SuccessorAdoption.reserveOrdinal(
      for: paneID, account: account, model: nameModel, replacing: predecessor,
      among: tracker.allRecords.filter { registry.pane($0.id) != nil }, in: nameReservations)
    let record = SuccessorAdoption.record(
      paneID: paneID, successor: request.successor, account: account, model: model, nameModel: nameModel,
      conversation: Self.newConversation(account, sessionID: sessionID), replacing: predecessor, ordinal: ordinal)
    do {
      // Staged BEFORE it is registered: no listing ever sees it (I22).
      try staging.stage(StagedSuccessor(record: record, predecessor: request.predecessor, predecessorPaneID: predecessor.id))
      do {
        let size = predecessorPane.session.windowSize()
        // On a thread of its own: its version check never holds a pool thread (review-kickoff LOW-5).
        try await OwnThread.run { [self] in
          try startStaged(
            record, sessionID: sessionID, kickoff: request.kickoff, lineage: lineage, size: size,
            expectsMessageTools: request.expectsMessageTools, permissionMode: request.permissionMode,
            effort: request.effort, codexPermissions: request.codexPermissions)
        }
      } catch {
        _ = staging.take(record.id)
        throw error
      }
    } catch {
      nameReservations.release(paneID)
      throw error
    }
    return SuccessorHandle(
      agent: request.successor, paneID: record.id, process: trackProcess(of: record.id, agent: request.successor),
      conversation: record.conversation?.sessionID.flatMap(ConversationID.init))
  }

  /// Asked before the rotation holds, types or starts anything: a Codex successor that can't run unseen,
  /// or a Claude one in a folder its account never trusted, is refused up front, with the same reason
  /// `launch` would give (`CodexSuccessorCheck`, `ClaudeProjectTrust`).
  public func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String? {
    guard let record = tracker.allRecords.first(where: { $0.agent == predecessor }) else {
      return "This pane runs no agent Corc launched."
    }
    return await codexSuccessorRefusal(account: target.account, folder: record.launchDirectory)
      ?? claudeSuccessorRefusal(account: target.account, folder: record.launchDirectory)
  }

  /// Whether a successor on `target` would launch with the message tools now — decided as `startStaged`'s
  /// launch decides them (`AgentAutomationLaunching.launchesWithMessageTools`) — so its kickoff names
  /// unconfirmed messages only when it can read them (review-cx D2). No automation: none.
  public func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool {
    guard let automation, let record = tracker.allRecords.first(where: { $0.agent == predecessor }) else { return false }
    let isCodex = target.account.provider == .codex
    let codexLaunch = isCodex ? codexLaunchChoice(.new(sessionID: UUID()), route: nil) : nil
    let runsThroughCodexDaemon = isCodex && !(codexLaunch?.withoutDaemon ?? false)
    // On a thread of its own, as the successor's launch: its version check never holds a pool thread.
    return await OwnThread.run { [launchDirectory = record.launchDirectory] in
      automation.launchesWithMessageTools(
        subscription: target.account, launchDirectory: launchDirectory, runsThroughCodexDaemon: runsThroughCodexDaemon)
    }
  }

  /// The folder `launch` starts a successor for `predecessor` in: its own folder or Own copy. The kickoff names it so the fresh session checks this project's processes alone (headed-89 U8).
  public func launchFolder(replacing predecessor: AgentRef) async -> String? {
    tracker.allRecords.first(where: { $0.agent == predecessor })?.launchDirectory
  }

  /// The conversation a Codex successor holds open now (its rollout, after its first turn); a Claude
  /// successor's is known from its launch.
  public func boundConversation(of successor: SuccessorHandle) async -> ConversationID? {
    if let known = successor.conversation { return known }
    guard let pane = registry.pane(successor.paneID) else { return nil }
    // Only the rollouts its own process tree holds open: no claim against other sessions is needed.
    let held = await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(
          returning: CodexConversationLocator.metasOfOpenRollouts(heldBy: pane.session.childPID)
            .filter(CodexConversationLocator.isResumable).map(\.id))
      }
    }
    guard held.count == 1 else { return nil }
    return ConversationID(held[0])
  }

  /// After a won cutover, in this order (§3.8, review-i1c fix 1): the saved entry, rebuilt from the
  /// journal (A23), replaces the predecessor's — so a quit from here on still relaunches the successor's
  /// conversation; the headless terminal stops and the views learn its bound (I28); the successor takes
  /// the predecessor's cell (`PaneReplacements`, which the grid carries out); the Own copy's lock moves.
  /// The predecessor's close then retires it by signal (A8). Refused, before anything is saved or
  /// stopped, when no view seam is wired (a view would answer its startup queries a second time,
  /// review-i1c N-B) or when the pane is not this rotation's staged one.
  public func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome {
    guard let replay = replayGate.value else { return .refused(Self.noReplaySeamReason) }
    guard let staged = staging.successor(successor.paneID), staged.agent == successor.agent,
      staged.predecessor == predecessor
    else {
      Self.rotationLog.error("adopt refused: no staged pane for \(successor.agent, privacy: .private) replacing \(predecessor, privacy: .private); nothing adopted")
      return .refused(Self.notStagedReason)
    }
    let lineage = await automation?.lineage(of: staged.agent.agentID, expectingHistory: true).lineage
    let (descriptor, saveWarning) = saveAdopted(staged.record, rebuiltFrom: lineage, replacing: staged.predecessorPaneID)
    let record = staged.record.with(conversation: descriptor.conversation)
    // The headless terminal stops first, then its bound is read (one step in `stop()`): every frame after
    // the bound is the view's to answer (I28).
    if let bound = stopStagedReader(of: record.id) {
      replay.dropQueryAnswersInFirstReplay(of: record.id, throughSequence: bound)
    }
    let isAdopted = await MainActor.run { show(record, replacing: staged.predecessorPaneID) }
    guard isAdopted else { return .refused(Self.notStagedReason) }
    var lockWarning: String?
    if let worktree = record.worktree {
      lockWarning = await handOver(worktree, from: staged.predecessorPaneID, to: record.id)
    }
    let warnings = [saveWarning, lockWarning].compactMap { $0 }
    return .adopted(warning: warnings.isEmpty ? nil : warnings.joined(separator: " "))
  }

  /// Adopt's one read-modify-write of the saved sessions file (`SuccessorAdoption.rebuildAndSave`). A
  /// failure is the warning a launch shows, and the entry is still rebuilt for the record.
  private func saveAdopted(
    _ record: AgentSessionRecord, rebuiltFrom lineage: AgentLineage?, replacing predecessorPaneID: UUID
  ) -> (AgentSessionDescriptor, warning: String?) {
    do {
      let saved = try descriptorQueue.sync {
        try SuccessorAdoption.rebuildAndSave(
          record, rebuiltFrom: lineage, replacing: predecessorPaneID, load: descriptorStore.load, save: descriptorStore.save)
      }
      return (saved, nil)
    } catch {
      let warning = Self.notSavedWarning(message(for: error))
      Self.rotationLog.error("adopt warning: \(warning, privacy: .private)")
      return (SuccessorAdoption.descriptor(of: record, rebuiltFrom: lineage, keeping: nil), warning)
    }
  }

  /// A refused adopt's reason, in plain words: the pane left staging (it was discarded) or was never
  /// this rotation's.
  static let notStagedReason = "the fresh session isn't waiting to take over any more"
  /// No view seam is wired (`adoptedSuccessorReplay`): showing the pane would answer its startup
  /// queries twice (I28).
  static let noReplaySeamReason = "this build can't show the fresh session in the cell safely yet"

  /// Closes a hidden pane this launcher staged and has not adopted, ending its tree by signal; any other
  /// id — a shown pane, the predecessor's — is left alone. True when no such staged pane runs any more.
  public func discard(_ paneID: UUID) async -> Bool {
    await discard(paneID, sparing: [])
  }

  /// `discard(_:)`, sparing what retire spares.
  ///
  /// `sparing`: what left the CLI's tree from one of its own trees (lane-mark14 item 6, review-mark5 F7): a rollback after the launch ends the fresh session as retire ends the
  /// old one, never a `git` (`.eachChild`), and never a spared orphan. The CLI itself is left running at once while a `git` runs in its group or tree, and ends in the background
  /// once that `git` is gone (`AgentPaneProcesses.endKeepingGit`): a rollback unlocks the owner's pane after this end, so it never waits for that `git` here.
  public func discard(_ paneID: UUID, sparing: [ProcessStartIdentity]) async -> Bool {
    let (wasStaged, pane) = await MainActor.run { unstage(paneID) }
    guard wasStaged else { return true }
    nameReservations.release(paneID)
    _ = stopStagedReader(of: paneID)
    let isGone =
      processes.root(ofPane: paneID) != nil
      ? await processes.end(paneID, sparing: sparing, neverGit: .eachChild, rootGitWait: 0) : pane.map { $0.activity.snapshot().exit != nil } ?? true
    Self.rotationLog.notice(
      "discard ended a staged pane: tree ended \(isGone, privacy: .public), spared \(sparing.count, privacy: .public) process(es) pid \(sparing.map { String($0.pid) }.joined(separator: ","), privacy: .public)")
    guard let pane else {
      processes.forget(paneID)
      return isGone
    }
    // After the tree is gone this only stops the pane's frames. With no identity on record (its process ended before it could be read) it is the pane's own bounded teardown, by
    // signal too.
    guard processes.isRootRunning(ofPane: paneID) else {
      DispatchQueue.global(qos: .userInitiated).async { pane.close() }
      processes.forget(paneID)
      return isGone
    }
    // lane-mark14 items 3 and 6: the CLI was held for a `git` its end would reach. Its pane closes only once it is not (`AgentPaneProcesses.endKeepingGit`), also past 15
    // minutes of that (lane-mark16 item 3); this task holds the pane until then, so the app's quit still finds it and ends it.
    Task.detached { [self] in
      await processes.endKeepingGit(paneID)
      pane.close()
      processes.forget(paneID)
    }
    return isGone
  }
}

extension AgentLauncher {
  /// Rotation's post-mortem lines. Safe fields (pids, process names, counts, states) are marked `.public`
  /// so `log show` can read them; paths, errors and agent ids stay private.
  static let rotationLog = Logger(subsystem: "dev.commandos.app", category: "rotation")

  /// Where adopt tells the views about a successor's replay (I1b's API, wired by corc4).
  var adoptedSuccessorReplay: (any AdoptedSuccessorReplay)? {
    get { replayGate.value }
    set { replayGate.set(newValue) }
  }

  /// Whether a successor can be staged and later shown at all: only with the views' replay seam wired
  /// (I28). F3's availability asks it, so no rotation types a handoff request when it couldn't stage
  /// the fresh session (review-i1c N-D).
  var canLaunchSuccessor: Bool {
    replayGate.value != nil
  }

  /// Whether this pane is being retired by signal — a replaced predecessor from its adopt until its close
  /// has ended it. The signals keep such a pane's input lock until then (I7).
  func isRetiring(_ paneID: UUID) -> Bool {
    retiringPanes.value.contains(paneID)
  }

  /// The conversations hidden successors are writing (a Claude successor's is known at its launch), so
  /// an in-run Relaunch never resumes one of them (review-i1c N-B).
  var stagedConversationIDs: Set<String> {
    Set(staging.all.compactMap { $0.record.conversation?.sessionID })
  }

  /// For `RotationSessionControl.end(_:)`: ends exactly `agent`'s pane by signal — SIGTERM, up to 3 s,
  /// then the SIGKILL sweep of its tracked tree (A8). A staged successor is discarded; a shown pane stays
  /// in its cell (its grid closes it through the replacement). Never types. True when it is gone. `sparing`: what left the CLI's tree from one of its own trees, never ended
  /// here (lane-mark10 item 6).
  ///
  /// The report says what the end left running for a `git` (lane-mark14 items 3 and 5): the run's stopped note names only what was ended, and a CLI left running for a `git`
  /// in its group or tree is written to the system log with that `git` named. The journal says `.retired` only for a tree that ended.
  func retire(_ agent: AgentRef, sparing: [ProcessStartIdentity] = []) async -> TrackedProcessTree.EndReport {
    if let staged = staging.successor(of: agent) { return TrackedProcessTree.EndReport(isEnded: await discard(staged.paneID, sparing: sparing)) }
    guard let paneID = processes.paneID(of: agent) else {
      // Never tracked: gone when no pane of that generation runs here.
      guard let record = tracker.allRecords.first(where: { $0.agent == agent }), let pane = registry.pane(record.id)
      else { return TrackedProcessTree.EndReport(isEnded: true) }
      return TrackedProcessTree.EndReport(isEnded: pane.activity.snapshot().exit != nil)
    }
    retiringPanes.update { $0.insert(paneID) }
    // Never git (lane-mark13 item 1): each direct child of the CLI with a `git` in its tree is left running, read right before each signal.
    let report = await processes.endReport(paneID, sparing: sparing, neverGit: .eachChild)
    if report.isRootLeft {
      let gits = report.gits.sorted { $0.key < $1.key }.map { "\($0.value) (pid \($0.key))" }.joined(separator: ", ")
      // lane-mark16 item 2: a CLI held for git is never stopped, and none of its other processes is signalled until that git ends.
      Self.rotationLog.notice(
        "retire left the old CLI of \(agent, privacy: .private) running, with its other processes, while \(gits, privacy: .public) still runs. It ends once that git ends.")
    }
    return report
  }

  /// What left pane `paneID`'s CLI tree and still runs, each with the CLI's direct child it came under (lane-mark10 item 6). Any thread: the tracked trees lock.
  func orphans(ofPane paneID: UUID) -> [TrackedProcessTree.Orphan] {
    processes.orphans(ofPane: paneID)
  }

  /// The pane `agent`'s generation runs in, as its tracked tree knows it (lane-mark12 item 1): retire reads that pane's orphans before it takes any look. Any thread.
  func trackedPane(of agent: AgentRef) -> UUID? {
    processes.paneID(of: agent)
  }

  /// For `RotationSessionControl.end(process:)` (launch recovery, I8): ends the process with this saved
  /// identity, only while its pid still has that start time.
  func end(process: AgentProcessIdentity) async -> Bool {
    await processes.end(process: process)
  }

  /// For `RotationSessionControl.endHook(_:)` (Rotate Anyway's end of a Stop-phase hook, lane-mark12 item 9): as `end(process:)`, but never a `git` (lane-mark13 item 1): with
  /// one anywhere in the hook's tree nothing is signalled, and one born during the grace stops every further signal. True only for a hook that still ran as the end began
  /// (lane-mark16): the done note names it.
  func endHook(process: AgentProcessIdentity) async -> Bool {
    await processes.endHook(process: process)
  }

  /// The bridge's caller check over this launcher's panes (A12, A14).
  var processDirectory: AgentProcessDirectoryAdapter {
    AgentProcessDirectoryAdapter(processes: processes)
  }

  /// Every agent pane automation watches (I1b's signals): the shown ones, then the staged successors.
  var automationPanes: [AutomationPane] {
    let shown = tracker.allRecords.compactMap { record in paneCollection.pane(record.id).map { (record, $0) } }
    let staged = staging.all.compactMap { successor in
      paneCollection.stagedPane(successor.paneID).map { (successor.record, $0) }
    }
    return (shown + staged).map { record, pane in
      AutomationPane(paneID: record.id, agent: record.agent, subscription: record.subscription, pane: pane)
    }
  }

  /// The CLI process of pane `id`, read right after the spawn and tracked from then on, for its
  /// retirement (A8) and the bridge's caller check (A12). nil when it can't be read, or when another
  /// pane or generation already holds that identity: such an identity is never recorded (S3).
  @discardableResult
  func trackProcess(of id: UUID, agent: AgentRef) -> AgentProcessIdentity? {
    guard let pane = registry.pane(id), let read = ProcessStartIdentity.read(pid: pane.session.childPID) else {
      return nil
    }
    let process = AgentProcessIdentity(pid: read.pid, startMicroseconds: read.startMicroseconds)
    return processes.track(paneID: id, agent: agent, root: process) ? process : nil
  }

  /// A new PTY's own size, for a predecessor whose size can't be read.
  private static let unknownCellSize: (rows: UInt16, columns: UInt16) = (24, 80)
  /// How long the staged terminal's cursor report may take to go into the PTY.
  private static let answerWriteSeconds: TimeInterval = 1

  /// The hidden pane: resolved like any agent launch, the kickoff last after `--`. It starts at its
  /// predecessor's cell size, with a headless terminal as its only reader until a view attaches: that
  /// terminal answers a Codex pane's cursor-position report and nothing else (A6a); colors stay with the
  /// read loop's responder, as for every Codex pane.
  private func startStaged(
    _ record: AgentSessionRecord, sessionID: UUID, kickoff: String, lineage: AgentLineageUse,
    size: (rows: UInt16, columns: UInt16)?, expectsMessageTools: Bool, permissionMode: String?, effort: String?,
    codexPermissions: CodexPermissions?
  ) throws {
    let isCodex = record.subscription.provider == .codex
    let codexLaunch = isCodex ? codexLaunchChoice(.new(sessionID: sessionID), route: nil) : nil
    let baseEnvironment = launchEnvironment.baseEnvironment
    guard
      let arguments = automation?.prepareLaunch(
        agent: record.agent, subscription: record.subscription, launchDirectory: record.launchDirectory, kickoff: kickoff,
        lineage: lineage, runsThroughCodexDaemon: isCodex && !(codexLaunch?.withoutDaemon ?? false),
        lookupWait: .briefly)
    else { throw SuccessorLaunchError.automationOff }
    // The kickoff went by the rotation's one answer about the message tools: the launch carries exactly that answer,
    // or it never starts — with them or without them (K1).
    if let mismatch = KickoffToolsMismatch.of(kickoffNamesTools: expectsMessageTools, launch: arguments.parts) {
      throw SuccessorLaunchError.messageToolsChanged(mismatch)
    }
    let request = try resolver.resolve(
      subscription: record.subscription, model: record.model, projectDirectory: record.launchDirectory,
      conversation: .new(sessionID: sessionID), setsWorkingDirectory: record.worktree != nil,
      codexWithoutDaemon: codexLaunch?.withoutDaemon ?? false,
      banners: .agent(canPostWaitingBanners: canPostWaitingBanners, baseEnvironment: baseEnvironment),
      automation: arguments, permissionMode: permissionMode, codexEffort: effort, codexPermissions: codexPermissions)
    let metadata = SessionPaneMetadata(
      kind: .agent, label: record.name, projectID: record.project.id, worktreeBranch: record.worktree?.branch)
    let (rows, columns) = size ?? Self.unknownCellSize
    // At the cell's size from its spawn: the CLI never reads a default size first (review-i1c B6).
    let cell = PaneSize(rows: rows, columns: columns)
    if isCodex {
      try registry.create(
        request: request, metadata: metadata, id: record.id, baseEnvironment: baseEnvironment,
        answeringColorQueriesFrom: TerminalThemeState.liveColors, size: cell)
    } else {
      try registry.create(request: request, metadata: metadata, id: record.id, baseEnvironment: baseEnvironment, size: cell)
    }
    guard let pane = registry.pane(record.id) else { return }
    // Its answer is written within a bound, as every automation write is (I1b): the read loop that
    // delivers the frame never wedges on a child that stopped reading.
    let terminal = StagedPaneTerminal(rows: rows, columns: columns, answersCursorPosition: isCodex) { [weak pane] row, column in
      try? pane?.answerCursorPosition(row: row, column: column, within: Self.answerWriteSeconds)
    }
    stagedReaders.update { $0[record.id] = terminal.stop }
    // Never hidden first: the view's own attach then replays from the start (`AdoptedSuccessorReplay`).
    pane.focus(sink: terminal.feed)
  }

  /// Stops the staged pane's headless terminal and returns the last frame sequence it read; nil when it
  /// read none (or the pane has none).
  private func stopStagedReader(of paneID: UUID) -> UInt64? {
    var stop: (@Sendable () -> UInt64?)?
    stagedReaders.update { stop = $0.removeValue(forKey: paneID) }
    return stop?()
  }

  /// A discard's one main-actor step (review-i1c B1): the pane leaves staging and the registry together,
  /// so no listing — read on the main actor — shows it in between. Not staged: nothing is touched.
  @MainActor
  private func unstage(_ paneID: UUID) -> (wasStaged: Bool, pane: SessionPane?) {
    guard staging.take(paneID) != nil else { return (false, nil) }
    return (true, registry.detach(paneID))
  }

  /// One main-actor step, as the grid refreshes on the main actor: it never sees the successor shown
  /// without its cell's replacement, nor the replacement without the successor shown. The predecessor
  /// is marked retiring first, so the grid's close of it retires it by signal. False when the pane left
  /// staging some other way (discarded meanwhile): nothing is shown.
  @MainActor
  private func show(_ record: AgentSessionRecord, replacing predecessorPaneID: UUID) -> Bool {
    guard staging.take(record.id) != nil else { return false }
    retiringPanes.update { $0.insert(predecessorPaneID) }
    tracker.record(record)
    // Its record holds its number from here on, as a launch's does once it is in the grid.
    nameReservations.release(record.id)
    tracker.remove(predecessorPaneID)
    cellReplacements.record(old: predecessorPaneID, new: record.id, projectID: record.project.id)
    // After its replay's bound is set (`adopt`), and with the staged terminal stopped: its view takes over from here, shown or not (#89).
    makeViewAtStart(of: record.id, provider: record.subscription.provider)
    return true
  }

  /// A pane that needs its view from its start gets it now, off window (`PaneViewStart`, #89). A launch, a Relaunch, a Resume and an adopted successor all come here. A pane gone by now gets none: `pane(_:)` lists no closed or staged pane.
  @MainActor
  func makeViewAtStart(of id: UUID, provider: Provider) {
    guard PaneViewStart.comesWithThePane(provider: provider), let pane = pane(id) else { return }
    TerminalViewStore.shared.startOffWindow(pane)
  }

  /// The Own copy's lock follows the agent to its successor (`WorktreeLocker.handOver`); the successor's
  /// exit later releases it. When it did not move, the predecessor's exit moves it (`unlockAfterExit`,
  /// review-i1c N-A), and the warning says where the lock is until then.
  private func handOver(
    _ worktree: AgentWorktree, from predecessorPaneID: UUID, to successorPaneID: UUID
  ) async -> String? {
    defer { scheduleExitCheck(successorPaneID, worktree: worktree) }
    do {
      let result = try await worktreeLocker.handOver(
        path: worktree.path, repositoryToplevel: worktree.repositoryToplevel, from: predecessorPaneID,
        to: successorPaneID)
      return Self.lockWarning(result)
    } catch {
      Self.rotationLog.error("couldn't move the lock on an agent's copy to its fresh session: \(error.localizedDescription, privacy: .private)")
      guard case .alreadyLocked? = error as? WorktreeError else { return Self.lockWarning(.unknown) }
      return Self.lockedBySomeoneElseWarning
    }
  }

  /// What the pane says about its copy's lock after the hand-over — true for each place it can be.
  static func lockWarning(_ result: WorktreeLocker.HandOverResult) -> String? {
    switch result {
    case .lockedForNext: nil
    case .lockedForPrevious:
      "The lock on this agent's own copy is still the old session's; it moves to the fresh session when the old session ends."
    case .unlocked:
      "This agent's own copy is unlocked for now; it's locked for the fresh session when the old session ends."
    case .unknown:
      "Corc couldn't check the lock on this agent's own copy; it tries again when the old session ends."
    }
  }

  static let lockedBySomeoneElseWarning =
    "This agent's own copy is locked by someone else, so the fresh session runs in it without Corc's lock."

  /// The agent pane `id` runs — from its tracked process, which outlives a replaced predecessor's record,
  /// else from its record.
  func agentOfPane(_ id: UUID) -> AgentID? {
    processes.agent(ofPane: id)?.agentID ?? tracker.record(for: id)?.agent.agentID
  }

  /// The Own copy another pane of `agent` runs in (a replaced predecessor's copy is its successor's).
  func copy(ofAgent agent: AgentID, besides paneID: UUID) -> AgentWorktree? {
    tracker.allRecords.first { $0.agent.agentID == agent && $0.id != paneID && $0.worktree != nil }?.worktree
  }

  /// The shown live agent panes, for where an exited pane's copy lock goes (`OwnCopyLockOnExit`).
  var liveCopyPanes: [OwnCopyLockOnExit.LivePane] {
    let live = paneCollection.livePaneIDs
    return tracker.allRecords.filter { live.contains($0.id) }.map {
      OwnCopyLockOnExit.LivePane(paneID: $0.id, agent: $0.agent.agentID, copyPath: $0.worktree?.path)
    }
  }
}
