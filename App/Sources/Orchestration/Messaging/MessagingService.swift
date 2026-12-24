import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import CorcAsksCore
import Foundation
import Observation
import OrchestrationCore
import OSLog
import SessionMessaging

/// F2 — messages between agents (core-three plan §3.9, §5). Glue only: the tools, the delivery loop, the
/// restart search and every rule are OrchestrationCore's and SessionMessaging's, tested there.
///
/// - At launch it claims the bridge (`BridgeServer.start` under `run/agent.lock`) with the peer check
///   over this process's panes (A12, A14). Another Corc serving → messages are read-only here
///   (`MessagingText.readOnly`): the list shows, nothing is typed or changed (Review Focus 5).
/// - One ledger per project (A25), opened when a project's agent first shows; launch recovery searches
///   the recipients' records before any delivery (F2 #5).
/// - Each second, every recipient with a waiting message gets one loop step through its arbiter and the
///   one injector; a turn end or a send nudges it sooner. Delivered only on the recipient's own record
///   (A11), fed from the signals observer.
/// - The `✉ N` badge says how many wait and why; the pane's `.messages` banner is the breaker's "Corc
///   couldn't confirm its last input" (I1b B11) or the loop guard's hold with Keep Delivering (A13).
/// - Failed and Expired messages post a notification (§5).
@MainActor
@Observable
final class MessagingService {
  static let log = Logger(subsystem: "dev.commandos.app", category: "automation")
  static let tickInterval: TimeInterval = 1
  /// Waiting messages expire on this many ticks.
  static let expiryTicks = 60
  /// A ledger only read while this process writes messages is asked for as a writer again this often.
  static let reopenTicks = 5
  /// A recipient this run saw that has had no pane this long is gone: its waiting messages fail.
  static let goneAfter: TimeInterval = 10

  enum Mode: Equatable {
    case notStarted
    /// Automation, or its data folder, is off.
    case off(String)
    case serving
    /// Another Corc serves the bridge: the messages show, nothing changes here.
    case readOnly
  }

  @ObservationIgnored let hub: AgentAutomationHub
  private(set) var mode = Mode.notStarted
  /// Each opened project's messages, for the Agents sheet.
  private(set) var ledgers: [ProjectKey: MessageLedgerState] = [:]
  /// Why each recipient's next message waits, as the last step found.
  private(set) var holds: [AgentID: DeliveryHold] = [:]
  /// The messages that went because Corc let go of its doubt about a Codex sub-agent (`MessageDeliveryLoop.wentOnAfterQuiet`), for their rows.
  private(set) var wentOnAfterQuiet: Set<UUID> = []
  /// An action of the Agents sheet that could not run, in plain words.
  var actionProblem: String?
  /// The waiting message `actionProblem` is about, when it is about one: the line ends with that message's wait.
  var actionProblemMessage: UUID?

  @ObservationIgnored private var server: BridgeServer?
  @ObservationIgnored private var shelf: MessageLedgerShelf?
  @ObservationIgnored private var panes: AppMessageDeliveryPanes?
  @ObservationIgnored private(set) var opened: [ProjectKey: MessageLedger] = [:]
  /// The projects whose ledger this process writes (holds `ledger.lock` for).
  @ObservationIgnored private(set) var writerProjects: Set<ProjectKey> = []
  @ObservationIgnored private var opening: Set<ProjectKey> = []
  @ObservationIgnored private var loops: [ProjectKey: MessageDeliveryLoop] = [:]
  /// Each live project root's ledger key, once made (the Messages tab waits for its project's).
  private(set) var projectKeys: [String: ProjectKey] = [:]
  @ObservationIgnored private var keying: Set<String> = []
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var ticks = 0
  @ObservationIgnored private var isRefreshing = false
  @ObservationIgnored private var observer: UUID?
  @ObservationIgnored private var seenAgents: Set<AgentID> = []
  @ObservationIgnored private var missingSince: [AgentID: Date] = [:]
  @ObservationIgnored private var notified: Set<UUID> = []
  /// The messages whose Failed or Expired notice this run posted (`notifyNewlyClosed`): Corc's failed-message asks
  /// cover this run only (A6b). `notified` is not enough: it also holds the ones that closed before the ledger opened.
  @ObservationIgnored private(set) var closedThisRun: Set<UUID> = []
  /// What each pane's badge and `.messages` banner show now, so the board changes only when they do.
  @ObservationIgnored private var badges: [UUID: PaneAutomationBadge] = [:]
  @ObservationIgnored private var banners: [UUID: PaneAutomationBanner] = [:]

  init(hub: AgentAutomationHub) {
    self.hub = hub
  }

  // MARK: Lifecycle

  /// At launch, after the hub starts.
  func start() {
    guard mode == .notStarted else { return }
    guard let layout = hub.layout, let registry = hub.registry, let launcher = hub.launcher else {
      mode = .off(hub.offReason ?? "Automation is off.")
      return
    }
    panes = AppMessageDeliveryPanes(hub: hub, registry: registry)
    let isServing = claimBridge(layout: layout, launcher: launcher)
    let search = promptSearch(layout)
    shelf = MessageLedgerShelf(layout: layout) { ledger in
      _ = try? await ledger.recoverAfterRestart(search: search, now: Date())
      _ = try? await ledger.expireDue(now: Date())
    }
    if isServing {
      observer = hub.signals.addObserver { [weak self] pane, agent, events in
        self?.signalsFound(pane: pane, agent: agent, events: events)
      }
    }
    timer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
  }

  /// At quit: close the bridge listener before its claim is released (AgentStateCore's rule), then let
  /// every ledger give its lock up. Bounded: nothing here waits on an agent.
  func stop() {
    timer?.invalidate()
    timer = nil
    if let observer { hub.signals.removeObserver(observer) }
    observer = nil
    server?.stop()
    server = nil
    if let shelf { Task { await shelf.closeAll() } }
  }

  /// Serves the bridge, or learns that another Corc does (A14). True when this process serves.
  private func claimBridge(layout: AgentDataLayout, launcher: AgentLauncher) -> Bool {
    let handler = MessagingBridgeHandler(directory: AppMessagingDirectory(service: self))
    do {
      let verifier = PeerVerifier(directory: launcher.processDirectory)
      switch try BridgeServer.start(layout: layout, verifier: verifier, handler: handler) {
      case .serving(let started):
        server = started
        mode = .serving
        return true
      case .anotherCommandOSServes:
        mode = .readOnly
        return false
      }
    } catch {
      Self.log.error("messages are off: \(String(describing: error), privacy: .public)")
      mode = .off("Corc couldn't start messages between agents (\(error)).")
      return false
    }
  }

  /// Whether this process delivers and changes messages: it serves the bridge, automation is on (its
  /// data-folder check passed) and Settings has Messages on.
  var isDelivering: Bool { mode == .serving && hub.offReason == nil && hub.planner.currentSettings.messagesEnabled }

  // MARK: Ledgers

  /// Whether this process may write messages now: it serves the bridge and automation is on. A second
  /// Corc, or one whose data-folder check hasn't passed, only reads (review-f2 MF1).
  var writesLedgers: Bool { mode == .serving && hub.offReason == nil }

  /// `project`'s one ledger: the writer (recovered the first time) while this process writes messages,
  /// else a reader that never takes `ledger.lock`. A read-only ledger found while writing (another
  /// process holds the lock) is shown but not used to write, and the writer is asked for again later.
  func ledger(for project: ProjectKey) async -> Result<MessageLedger, MessageLedgerShelf.OpenProblem> {
    let writing = writesLedgers
    if let ledger = opened[project], writerProjects.contains(project) || !writing { return .success(ledger) }
    guard let shelf else { return .failure(.init(description: offText)) }
    let result = await shelf.ledger(for: project, writing: writing)
    guard case .success(let ledger) = result, !writerProjects.contains(project) else { return result }
    let isWriter = await !ledger.isReadOnly
    opened[project] = ledger
    if isWriter {
      writerProjects.insert(project)
      if let panes { loops[project] = MessageDeliveryLoop(ledger: ledger, panes: panes) }
    }
    let state = await ledger.snapshot
    notified.formUnion(state.messages.filter { $0.state == .failed || $0.state == .expired }.map(\.id))
    ledgers[project] = state
    return result
  }

  /// `project`'s ledger when this process writes it; nil when it only reads it.
  func writingLedger(_ project: ProjectKey) -> MessageLedger? {
    writerProjects.contains(project) ? opened[project] : nil
  }

  var offText: String {
    switch mode {
    case .off(let reason): reason
    case .readOnly: MessagingText.readOnly
    case .notStarted, .serving: "Messages aren't ready yet."
    }
  }

  /// The key of a live agent's project root. A key reads the disk (`realpath`), so it is made off the
  /// main actor, once per root; nil until it is.
  func projectKey(for root: URL) -> ProjectKey? {
    if let key = projectKeys[root.path] { return key }
    guard keying.insert(root.path).inserted else { return nil }
    Task {
      let key = await OwnThread.run { ProjectKey(projectRoot: root) }
      projectKeys[root.path] = key
      keying.remove(root.path)
      open(key)
    }
    return nil
  }

  /// Opens `project`'s ledger once at a time; again later while it is only read but this process now
  /// writes messages (the other Corc quit, or the data-folder check passed).
  private func open(_ project: ProjectKey) {
    guard opened[project] == nil || (writesLedgers && !writerProjects.contains(project)),
      opening.insert(project).inserted
    else { return }
    Task {
      _ = await ledger(for: project)
      opening.remove(project)
    }
  }

  // MARK: The tick

  private func tick() {
    ticks += 1
    let records = hub.launcher?.sessions().map(\.record) ?? []
    for record in records {
      guard let key = projectKey(for: record.project.url) else { continue }
      if opened[key] == nil || ticks % Self.reopenTicks == 0 { open(key) }
    }
    if !isRefreshing {
      isRefreshing = true
      Task {
        await refreshLedgers()
        isRefreshing = false
      }
    }
    guard isDelivering else { return }
    seenAgents.formUnion(records.map(\.agent.agentID))
    for (project, state) in ledgers {
      for recipient in Set(state.messages.filter(\.state.isWaiting).map(\.recipient)) {
        noteGone(recipient, project: project, isLive: records.contains { $0.agent.agentID == recipient })
        kick(recipient, in: project)
      }
    }
    if ticks % Self.expiryTicks == 0 {
      for project in writerProjects {
        guard let ledger = opened[project] else { continue }
        Task { _ = try? await ledger.expireDue(now: Date()) }
      }
    }
  }

  /// Reads every opened ledger's state for the sheet and the badges; a read-only one re-reads the file
  /// the other Corc writes.
  private func refreshLedgers() async {
    for (project, ledger) in opened {
      if !writerProjects.contains(project) { try? await ledger.refresh() }
      let state = await ledger.snapshot
      if ledgers[project] != state { ledgers[project] = state }
      // Only the process that writes the ledger notifies: a second Corc shows, never tells (B6).
      if writerProjects.contains(project) { notifyNewlyClosed(in: state) }
    }
    publishMarks()
  }

  /// One loop step for `recipient` soon (a send, a turn end), if its project's ledger is open.
  func kick(_ recipient: AgentID) {
    guard isDelivering,
      let project = ledgers.first(where: { $0.value.messages.contains { $0.recipient == recipient } })?.key
    else { return }
    kick(recipient, in: project)
  }

  /// Deliver Now waits this long, at most, for a step already running for its recipient.
  static let deliverNowWaits = 20

  /// `confirmed`: Deliver Now's confirm lines Chase accepted at the click (B13).
  /// Nothing while this process does not deliver (`isDelivering`): a Retry or a Send Again that stored its message
  /// while delivery turned off leaves it waiting for the tick (step 6 U2).
  func kick(_ recipient: AgentID, in project: ProjectKey, deliverNow: UUID? = nil, confirmed: [String] = []) {
    guard isDelivering, let loop = loops[project] else { return }
    Task {
      var result = await loop.step(recipient, deliverNow: deliverNow, confirmed: confirmed)
      // A tick's step may hold the recipient for a moment: Chase's click is not dropped for it.
      for _ in 0..<Self.deliverNowWaits where deliverNow != nil && result == .alreadyRunning {
        try? await Task.sleep(for: .milliseconds(100))
        result = await loop.step(recipient, deliverNow: deliverNow, confirmed: confirmed)
      }
      if case .step(.typed) = result { wentOnAfterQuiet.formUnion(await loop.wentOnAfterQuiet) }
      stepped(recipient, result: result, deliverNow: deliverNow)
    }
  }

  private func stepped(_ recipient: AgentID, result: MessageStepResult, deliverNow: UUID?) {
    switch result {
    case .step(.waiting(_, let hold)):
      holds[recipient] = hold
    case .step(.idle), .step(.typed), .step(.inFlight):
      holds[recipient] = nil
    case .problem(let problem):
      Self.log.error("message delivery: \(problem, privacy: .public)")
    case .step(.notWritten), .step(.enterWithheld), .step(.interrupted), .step(.restamp), .alreadyRunning:
      break
    }
    if deliverNow != nil {
      actionProblem = MessagingText.deliverNowProblem(result)
      actionProblemMessage = deliverNow
    }
    publishMarks()
  }

  /// A recipient this run saw, with no pane at all for `goneAfter`: its waiting messages fail (§5). One
  /// not seen since launch (not relaunched yet) keeps them for its next live generation.
  private func noteGone(_ recipient: AgentID, project: ProjectKey, isLive: Bool) {
    guard !isLive, seenAgents.contains(recipient) else {
      missingSince[recipient] = nil
      return
    }
    let since = missingSince[recipient] ?? Date()
    missingSince[recipient] = since
    guard Date().timeIntervalSince(since) >= Self.goneAfter, let ledger = writingLedger(project) else { return }
    missingSince[recipient] = nil
    seenAgents.remove(recipient)
    Task { _ = try? await ledger.recipientGone(recipient, reason: .recipientGone, now: Date()) }
  }

  // MARK: Signals

  /// A drain's findings: each prompt the agent recorded goes to its project's ledger (A11, A13), and a
  /// turn end nudges its loop. A staged successor shares its predecessor's agent and project.
  private func signalsFound(pane: UUID, agent: AgentRef, events: [PaneSignalEvent]) {
    let prompts = MessagingEvidence.recordedPrompts(in: events, of: agent)
    guard !prompts.isEmpty || MessagingEvidence.endsATurn(events),
      let root = hub.launcher?.sessions().map(\.record).first(where: { $0.agent.agentID == agent.agentID })?.project.url,
      let project = projectKeys[root.path], let ledger = writingLedger(project)
    else { return }
    Task {
      for prompt in prompts {
        do {
          _ = try await ledger.record(prompt)
        } catch {
          Self.log.error("a recorded prompt didn't reach the messages: \(MessageDeliveryLoop.describe(error), privacy: .public)")
        }
      }
      if isDelivering { kick(agent.agentID, in: project) }
    }
  }

  // MARK: Marks on the board

  /// Every shown agent pane's `✉ N` badge and its `.messages` banner; the board changes only when one
  /// does.
  private func publishMarks() {
    guard let launcher = hub.launcher else { return }
    var nowBadges: [UUID: PaneAutomationBadge] = [:]
    var nowBanners: [UUID: PaneAutomationBanner] = [:]
    for record in launcher.sessions().map(\.record) {
      let (pane, agent) = (record.id, record.agent.agentID)
      let waiting = ledgers.values.flatMap { $0.messages(to: agent) }.filter(\.state.isWaiting).count
      if waiting > 0, mode == .serving {
        let help = MessagingText.badgeHelp(waiting: waiting, hold: holds[agent])
        nowBadges[pane] = PaneAutomationBadge(source: .messages, text: "✉ \(waiting)", help: help)
      }
      nowBanners[pane] = banner(pane: pane, agent: agent)
    }
    for (pane, badge) in nowBadges where badges[pane] != badge {
      hub.board.publishBadge(badge, pane: pane)
    }
    for pane in Set(badges.keys).subtracting(nowBadges.keys) { hub.board.clearBadge(.messages, pane: pane) }
    for (pane, banner) in nowBanners where banners[pane] != banner {
      hub.board.publish(banner, pane: pane)
    }
    for pane in Set(banners.keys).subtracting(nowBanners.keys) { hub.board.clear(.messages, pane: pane) }
    (badges, banners) = (nowBadges, nowBanners)
  }

  /// The pane's `.messages` banner: the breaker's "couldn't confirm" (I1b B11) first, then the loop
  /// guard's hold with Keep Delivering (A13).
  private func banner(pane: UUID, agent: AgentID) -> PaneAutomationBanner? {
    if hub.signals.snapshots[pane]?.isBreakerOpen == true {
      return PaneAutomationBanner(
        source: .messages, text: MessagingText.inputUnconfirmed, detail: PaneAutomationBannerDetail(.breaker), tone: .warning)
    }
    guard mode == .serving, case .messageTurnsInARow(let count) = holds[agent] else { return nil }
    let keep = AutomationBannerButton(MessagingText.keepDelivering, action: .keepDelivering)
    let loop = PaneAutomationBannerDetail(.messageLoop, numbers: PaneAutomationBannerNumbers(count: count))
    return PaneAutomationBanner(
      source: .messages, text: MessagingText.messageTurnsInARow(count), detail: loop, tone: .warning, buttons: [keep])
  }

  /// Failed and Expired are the only notices (§5): once each, for messages that closed this run.
  private func notifyNewlyClosed(in state: MessageLedgerState) {
    let closed = state.messages.filter { ($0.state == .failed || $0.state == .expired) && !notified.contains($0.id) }
    for message in closed {
      notified.insert(message.id)
      closedThisRun.insert(message.id)
      let to = message.message.recipientName
      let title = message.state == .failed ? MessagingText.failedTitle(to: to) : MessagingText.expiredTitle(to: to)
      let reason = message.reason.map { " — \($0)" } ?? ""
      AgentNotice.post(
        id: "message-\(message.id.uuidString)", title: title, body: message.body.firstLine + reason,
        about: .message(message.id))
    }
  }
}
