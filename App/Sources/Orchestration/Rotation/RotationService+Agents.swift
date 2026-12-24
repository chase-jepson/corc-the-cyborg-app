import AgentStateCore
import AppKit
import CommandOSShell
import CorcAsksCore
import Foundation
import GitPanelCore
import OrchestrationCore
import OSLog
import SessionAllocation
import SessionPaneCore
import SessionRotation

/// The per-agent side of `RotationService`: making each agent's coordinator, applying its statuses
/// (banners, notifications, the lineage cache), Show Handoff and History, and launch recovery's saved
/// entries.
extension RotationService {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")

  // MARK: Coordinators

  /// The agent's coordinator, made once its lineage is loaded with this pane's generation active. A
  /// rotation's own successor keeps the coordinator; a relaunch's generation replaces an idle one
  /// (never one whose refused adopt keeps automation off, N-C).
  func prepareAgent(_ pane: AutomationPane) {
    let agentID = pane.agent.agentID
    if let rotation = agents[agentID], rotation.activeGeneration == pane.agent.generation { return }
    guard !making.contains(agentID), let registry = hub.registry else { return }
    making.insert(agentID)
    Task {
      let load = await registry.lineage(of: agentID, expectingHistory: true)
      keepLineage(load, of: agentID)
      if case .loaded(let lineage) = load, lineage.activeGeneration == pane.agent.generation {
        await adopt(pane.agent, lineage: lineage, registry: registry, pane: pane.paneID)
      }
      making.remove(agentID)
    }
  }

  private func adopt(_ agent: AgentRef, lineage: AgentLineage, registry: AgentAutomationRegistry, pane: UUID) async {
    var planWaitNote: String?
    if let rotation = agents[agent.agentID] {
      let reason = lineage.record(of: agent.generation)?.start.reason
      if reason == .rotation || reason == .failover {
        rotation.activeGeneration = agent.generation
        return
      }
      // A Relaunch resumes the conversation in default mode, so a wait after Plan mode moves to its pane first, whatever comes of the rest. By pane id: that hold stands before signals watch the pane.
      planWaitNote = await rotation.coordinator.planWaitNote
      if planWaitNote != nil {
        hub.signals.setPlanModeWait(true, pane: pane)
        await rotation.coordinator.waitAfterPlanMode(in: agent)
      }
      guard Self.canReplace(rotation.status) else { return }
    }
    // Asked before the old coordinator stops: with no new one to make, it keeps the wait and hears the key.
    guard let environment = await environment(for: agent.agentID, registry: registry) else { return }
    agents[agent.agentID]?.stop()
    agents[agent.agentID] = nil
    let rotation = RotationAgent(agentID: agent.agentID, activeGeneration: agent.generation, environment: environment)
    rotation.onStatus = { [weak self] status, previous in self?.statusChanged(agent.agentID, status, previous: previous) }
    agents[agent.agentID] = rotation
    if let planWaitNote { await rotation.coordinator.waitAfterPlanMode(in: agent, note: planWaitNote) }
    sendWaitingCommands(agent.agentID)
    refreshHandoffFile(agent.agentID)
  }

  /// A coordinator that may be replaced: idle, and not off for a reason only a restart clears.
  static func canReplace(_ status: RotationStatus) -> Bool {
    guard !status.phase.isRunning else { return false }
    return status.automationOff == nil || status.automationOff == RotationBanners.noHistoryYet
  }

  private func environment(
    for agent: AgentID, registry: AgentAutomationRegistry
  ) async -> ((@escaping RotationEnvironment.StatusSink) -> RotationEnvironment)? {
    guard let layout = hub.layout, let launcher = hub.launcher, let store = try? await registry.store(for: agent) else {
      return nil
    }
    let arbiter = await registry.arbiter(for: agent)
    let control = PaneRotationControl(seams: RotationPaneSeamsAdapter(hub: hub))
    // The ledger's, never a stand-in: the conformance is checked when the App compiles.
    let messages = (messaging as RotationMessagesProviding).rotationMessages
    let collector = AgentHandoffInputs(
      hub: hub, runner: launcher.handoffGitRunner(), messages: messages)
    let turnEnds = turnWatch
    return { onStatus in
      RotationEnvironment(
        store: store, arbiter: arbiter, control: control, launcher: PlainSuccessorLauncher(launcher: launcher),
        turnEnds: turnEnds,
        archive: LayoutHandoffArchive(layout: layout), collector: collector, messages: messages,
        makeNonce: RotationNonce.make, onStatus: onStatus)
    }
  }

  // MARK: Statuses

  private func statusChanged(_ agent: AgentID, _ status: RotationStatus, previous: RotationStatus) {
    // Asked before F5 hears the status: its move may end on it (review-f5 MF4).
    let isFailovers = RotationNotices.isFailovers(
      reason: status.reason ?? previous.reason, isFailoverMove: isFailoverMove?(agent) ?? false)
    onStatusChange?(agent, status, previous)
    if let file = status.handoffFile { handoffFiles[agent] = file }
    let name = agentName(agent)
    // The notices' owner in Corc's sweep: the rotation slot of the pane the banner goes on, while this status's banner
    // there is an ask (step 6 U2, review-u2 LOW-1).
    let pane = bannerPane(of: agent)
    let banner = pane.flatMap { RotationBanners.display(status, facts: bannerFacts(agent, pane: $0), time: Self.clockTime).banner }
    if status.phase == .rotated, previous.phase != .rotated {
      if !isFailovers,
        let notice = RotationNotices.done(agentName: name, isOnScreen: isOnScreen(agent), note: status.doneNote)
      {
        AgentNotice.post(
          id: RotationNotices.identifier(agent: "\(agent)"), title: notice.title, body: notice.body, about: .rotated)
      }
      refreshLineage(agent)
    }
    if !isFailovers, let rollback = status.lastRollback, previous.lastRollback == nil,
      let notice = RotationNotices.failed(rollback, agentName: name)
    {
      AgentNotice.post(
        id: RotationNotices.identifier(agent: "\(agent)"), title: notice.title, body: notice.body,
        about: .rotationFailed(pane: pane, banner: banner))
    }
    if let notice = pendingNotice(agent, status, isFailovers: isFailovers, name: name) {
      AgentNotice.post(
        id: RotationNotices.identifier(agent: "\(agent)"), title: notice.title, body: notice.body,
        about: .rotationPending(pane: pane, banner: banner))
    }
    refreshDisplay(agent)
  }

  /// The pane the agent's banner goes on: its active generation's, while that pane runs an agent. `refreshDisplay`
  /// publishes there, and the notices name its slot (review-u2 LOW-11: one rule).
  private func bannerPane(of agent: AgentID) -> UUID? {
    guard let rotation = agents[agent] else { return nil }
    return hub.signals.pane(of: AgentRef(agentID: agent, generation: rotation.activeGeneration))
      .flatMap { hub.agent(ofPane: $0) != nil ? $0 : nil }
  }

  /// Q118: a rotation that became pending tells Chase once per generation and reason, in its banner's words, while
  /// its pane is off screen (`RotationPendingNotices`).
  private func pendingNotice(
    _ agent: AgentID, _ status: RotationStatus, isFailovers: Bool, name: String
  ) -> RotationNotices.Notice? {
    guard let rotation = agents[agent] else { return nil }
    let pane = hub.signals.pane(of: AgentRef(agentID: agent, generation: rotation.activeGeneration))
    let banner = pane.flatMap { RotationBanners.display(status, facts: bannerFacts(agent, pane: $0), time: Self.clockTime).banner }
    var notices = pendingNotices[agent] ?? RotationPendingNotices()
    let notice = notices.notice(
      for: status, banner: banner, generation: rotation.activeGeneration, agentName: name,
      isOnScreen: isOnScreen(agent), isFailovers: isFailovers, now: Date())
    pendingNotices[agent] = notices
    return notice
  }

  /// Whether `agent`'s cell is on screen now (`PanesOnScreen`): any pane it runs, and the pane its banner is on — a
  /// fresh session takes its predecessor's cell, and the grid's last report may name either.
  private func isOnScreen(_ agent: AgentID) -> Bool {
    let running = (hub.launcher?.automationPanes ?? []).filter { $0.agent.agentID == agent }.map(\.paneID)
    let panes = running + (bannerPanes[agent].map { [$0] } ?? [])
    return (panesOnScreen?() ?? PanesOnScreen.nothingVisible).showsAny(of: panes)
  }

  /// After a cutover the registry's cache and this service's copy name the successor (↻ N, B9).
  private func refreshLineage(_ agent: AgentID) {
    guard let registry = hub.registry else { return }
    Task {
      keepLineage(await registry.lineage(of: agent, expectingHistory: true), of: agent)
      guard let load = lineages[agent] else { return refreshDisplay(agent) }
      if let active = load.lineage?.activeGeneration, let rotation = agents[agent],
        load.lineage?.record(of: active)?.start.reason == .rotation || load.lineage?.record(of: active)?.start.reason == .failover
      {
        rotation.activeGeneration = active
      }
      refreshDisplay(agent)
    }
  }

  // MARK: Banners

  func refreshDisplays() {
    for agent in agents.keys { refreshDisplay(agent) }
  }

  /// The agent's banner and badge, on the pane of its active generation; any other pane it was on is
  /// cleared.
  func refreshDisplay(_ agent: AgentID) {
    guard let rotation = agents[agent] else { return }
    let pane = bannerPane(of: agent)
    if let old = bannerPanes[agent], old != pane {
      hub.board.clear(.rotation, pane: old)
      hub.board.clearBadge(.rotation, pane: old)
    }
    bannerPanes[agent] = pane
    guard let pane else { return }
    let facts = bannerFacts(agent, pane: pane)
    let use = hub.liveAutomationUse(of: AgentRef(agentID: agent, generation: rotation.activeGeneration))
    let display = RotationBanners.display(rotation.status, facts: facts, time: Self.clockTime, use: use)
    // The Done banner's 10 s are over: it goes, and is never published again.
    if let banner = display.banner, banner.expiresAt.map({ $0 > Date() }) ?? true {
      if !hub.board.banners(for: pane).contains(banner) { hub.board.publish(banner, pane: pane) }
    } else {
      hub.board.clear(.rotation, pane: pane)
    }
    // A refused adopt or a lost cutover keeps the predecessor locked until a restart: its lock banner
    // says so instead of "until it finishes" (review-f3 M1).
    let isLocked = hub.signals.monitor(of: pane)?.current.isInputLocked ?? false
    if let lock = RotationBanners.lockBanner(rotation.status, isInputLocked: isLocked),
      !hub.board.banners(for: pane).contains(lock)
    {
      hub.board.publish(lock, pane: pane)
    }
    if let badge = display.badge {
      if !hub.board.badges(for: pane).contains(badge) { hub.board.publishBadge(badge, pane: pane) }
    } else {
      hub.board.clearBadge(.rotation, pane: pane)
    }
  }

  /// What the banner needs besides the status, for `agent`'s banner on `pane`.
  private func bannerFacts(_ agent: AgentID, pane: UUID) -> RotationBannerFacts {
    RotationBannerFacts(
      percent: hub.signals.snapshots[pane]?.reading.usedPercent, mode: trigger.mode, rotatedAt: agents[agent]?.rotatedAt,
      hasHandoff: handoffFile(of: agent) != nil, identity: identities[agent],
      provider: hub.launcher?.subscription(of: pane)?.provider ?? .claude)
  }

  /// A clock time as the pane shows it ("3:12 PM").
  private static func clockTime(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
  }

  private func agentName(_ agent: AgentID) -> String {
    guard let pane = bannerPanes[agent], let record = hub.launcher?.rotationRecord(of: pane) else { return "agent" }
    return record.name
  }

  // MARK: Show Handoff and History

  /// The agent's last handoff: this run's, else the newest one saved.
  func handoffFile(of agent: AgentID) -> URL? {
    agents[agent]?.status.handoffFile ?? handoffFiles[agent]
  }

  func refreshHandoffFile(_ agent: AgentID) {
    guard let folder = hub.layout?.handoffsFolder(agent) else { return }
    Task {
      let latest = await OwnThread.run { () -> URL? in
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return HandoffFiles.latestHandoff(in: names).map { folder.appendingPathComponent($0, isDirectory: false) }
      }
      if let latest, handoffFiles[agent] == nil { handoffFiles[agent] = latest }
    }
  }

  func handoff(pane: UUID) async -> AutomationHandoff? {
    guard let agent = hub.agent(ofPane: pane), let file = handoffFile(of: agent.agentID) else { return nil }
    let text = await OwnThread.run { try? String(contentsOf: file, encoding: .utf8) }
    return text.map { AutomationHandoff(file: file, text: $0) }
  }

  /// The agent's lineage, for History. The registry's cache never takes an older read (B9).
  func history(pane: UUID) async -> LineageLoad {
    guard let agent = hub.agent(ofPane: pane), let registry = hub.registry else {
      return .unusable(.other(hub.offReason ?? "This pane runs no agent."))
    }
    return await registry.lineage(of: agent.agentID, expectingHistory: true)
  }

  // MARK: Launch recovery's saved entries (I8)

  /// After the registry's recovery of each saved agent, an entry behind a won cutover is rebuilt onto
  /// the successor, so Relaunch resumes the session that took over (A23). Each journal is read first
  /// without a lock or a folder made; only one with recovery's work opens as the writer (review-f3 B7).
  func rebuildSavedSessions() {
    guard let launcher = hub.launcher, let registry = hub.registry, let layout = hub.layout else { return }
    Task {
      let saved = await OwnThread.run { (try? launcher.previousDescriptors()) ?? [] }
      var seen: Set<AgentID> = []
      for entry in saved where seen.insert(entry.agentID).inserted {
        let expectsHistory = AgentRelaunchPlan.expectsHistory(entry)
        let peek = await SavedSessionRebuild.peek(entry.agentID, layout: layout, expectingHistory: expectsHistory)
        guard SavedSessionRebuild.needsWriter(entry, peek: peek) else { continue }
        let load = await registry.lineage(of: entry.agentID, expectingHistory: expectsHistory)
        guard let lineage = load.lineage, let rebuilt = RecoveredDescriptor.rebuilt(entry, from: lineage) else { continue }
        do {
          try await OwnThread.run { try launcher.saveRecoveredEntry(rebuilt) }
        } catch {
          Self.log.error("recovery: couldn't save the rebuilt session entry: \(String(describing: error), privacy: .public)")
        }
      }
    }
  }
}
