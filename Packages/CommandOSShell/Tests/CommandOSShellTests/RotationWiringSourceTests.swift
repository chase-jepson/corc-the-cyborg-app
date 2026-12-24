import Foundation
import XCTest

/// The App has no test target: pins of the rotation wiring (core-three F3). The logic is tested in its
/// packages (OrchestrationCore `PaneRotationControl`, `RotationTurnWatch`, `RotationObservationMaker`,
/// `RotationBanners`, `RotationAvailability`, `ProtectedOperationScan`, `LineageCache`,
/// `ConversationBinder`, `RecoveredDescriptor`, `PaneSheetFollow`; SessionRotation's coordinator and
/// recovery); these pin that the App uses it. Comments are removed first.
final class RotationWiringSourceTests: XCTestCase {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private static func code(_ file: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8))
  }

  private static var service: String { get throws { try code("Orchestration/Rotation/RotationService.swift") } }
  private static var agents: String { get throws { try code("Orchestration/Rotation/RotationService+Agents.swift") } }
  private static var registry: String { get throws { try code("Orchestration/Automation/AgentAutomationRegistry.swift") } }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  /// `code` with every run of white space as one space, trimmed.
  private static func oneLine(_ code: String) -> String {
    code.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private static func assertOrder(
    _ first: String, _ second: String, in body: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let a = try XCTUnwrap(body.range(of: first), "no \(first)", file: file, line: line)
    let b = try XCTUnwrap(body.range(of: second), "no \(second)", file: file, line: line)
    XCTAssertTrue(a.lowerBound < b.lowerBound, "\(first) must come before \(second)", file: file, line: line)
  }

  // MARK: A Done that keeps a note (Chase, 2026-11-05)

  /// ⟲ Dismiss on the rotation's banner goes to the agent's coordinator, through its one pipeline, and the banner goes with the status that follows. Cleared on the board alone, the next tick would
  /// publish it again. Another source's Dismiss, and one with no coordinator to tell, still clear the board.
  func testDismissOnARotationBannerReachesTheCoordinator() throws {
    let presenter = try Self.code("Orchestration/Context/PaneAutomationPresenter.swift")
    let dismiss = Self.oneLine(try Self.body(after: "func dismiss(_ source: PaneAutomationSource, pane: UUID)", in: presenter))
    XCTAssertEqual(dismiss, "automation?.dismissBanner(source, pane: pane)")
    let controller = try Self.code("Orchestration/Automation/AgentAutomationController.swift")
    let seam = Self.oneLine(try Self.body(after: "func dismissBanner(_ source: PaneAutomationSource, pane: UUID)", in: controller))
    XCTAssertEqual(seam, "if source == .rotation, rotation.dismissDone(pane: pane) { return } hub.board.clear(source, pane: pane)")
    let sent = Self.oneLine(try Self.body(after: "func dismissDone(pane: UUID) -> Bool", in: try Self.service))
    XCTAssertTrue(sent.contains("let rotation = agents[agent.agentID] else { return false } rotation.send(.dismissDone) return true"), sent)
    let agent = Self.oneLine(try Self.code("Orchestration/Rotation/RotationAgent.swift"))
    XCTAssertTrue(agent.contains("case .dismissDone: await coordinator.dismissDone()"))
  }

  // MARK: Notices off screen (Q118)

  /// ⟲ Chase's Q118 (2026-10-12): pending and Done notify only about a pane off screen, by the waiting alerts' own
  /// answer (`PanesOnScreen`) — never by "CommandOS is in front" alone. The App wires the monitor's answer into the
  /// rotation service; the monitor's own alerts use the same one; Done and the pending notice ask it for every pane
  /// of the agent.
  func testRotationNoticesGoByTheWaitingAlertsOnScreenAnswer() throws {
    let model = try Self.code("AppModel.swift")
    XCTAssertTrue(model.contains("automation?.rotation.panesOnScreen = { [weak waitingAlerts] in waitingAlerts?.panesOnScreen() }"))
    let monitor = try Self.code("Sessions/WaitingAlertMonitor.swift")
    XCTAssertTrue(try Self.body(after: "private func poll()", in: monitor).contains("let visible = panesOnScreen(panes: panes, nowNanos: now).visible"))
    XCTAssertTrue(
      try Self.body(after: "private func panesOnScreen(panes: [SessionPane], nowNanos: UInt64) -> PanesOnScreen", in: monitor)
        .contains("isWindowOnScreen: grid?.window.map(Self.isOnScreen) ?? false, appIsFrontmost: NSApp.isActive, nowNanos: nowNanos)"))
    let agents = try Self.agents
    XCTAssertFalse(agents.contains("isFrontmost"), "Done goes by the pane, not by the front app")
    let statusChanged = try Self.body(after: "private func statusChanged(", in: agents)
    XCTAssertTrue(statusChanged.contains("RotationNotices.done(agentName: name, isOnScreen: isOnScreen(agent), note: status.doneNote)"))
    // review-rq L5: one id per agent, so "Rotated" or a failure replaces that agent's "Rotation pending".
    XCTAssertEqual(statusChanged.components(separatedBy: "AgentNotice.post(").count - 1, 3)
    XCTAssertEqual(statusChanged.components(separatedBy: #"id: RotationNotices.identifier(agent: "\(agent)"),"#).count - 1, 3)
    // step 6 U2: each records what it is about, for Corc's sweep: Rotated about nothing, the others the rotation slot.
    for owner in [
      "about: .rotated)", "about: .rotationFailed(pane: pane, banner: banner))",
      "about: .rotationPending(pane: pane, banner: banner))",
    ] {
      XCTAssertEqual(statusChanged.components(separatedBy: owner).count - 1, 1, owner)
    }
    let pending = try Self.body(after: "private func pendingNotice(", in: agents)
    XCTAssertTrue(pending.contains("isOnScreen: isOnScreen(agent), isFailovers: isFailovers, now: Date())"))
    XCTAssertTrue(pending.contains("pendingNotices[agent] = notices"))
    let onScreen = try Self.body(after: "private func isOnScreen(_ agent: AgentID) -> Bool", in: agents)
    XCTAssertTrue(onScreen.contains("(panesOnScreen?() ?? PanesOnScreen.nothingVisible).showsAny(of: panes)"))
  }

  // MARK: What a fresh session keeps (Q119)

  /// ⟲ Chase's Q119 (2026-10-12): each observation carries what the Claude session runs with now (its signals'
  /// `session`), and the successor's launch passes the run's permission mode to the resolver, which checks it.
  func testTheFreshSessionGetsTheModelAndModeNow() throws {
    let observe = try Self.body(after: "private func observe(_ pane: AutomationPane", in: try Self.service)
    // lane-mark6 item 1: the pane's signals as the scan's look read them.
    XCTAssertTrue(observe.contains("dependents: signals.machine.dependents, session: signals.session,"))
    for part in [
      "codexSession: signals.codexSession", "isSubAgentDoubtDue: monitor.isCodexSubAgentAskDue",
      "isGoalDriven: signals.isCodexGoalDriven(now: Date())",
      "isEnterAwaitingCount: signals.isCodexEnterAwaitingCount",
      "isPlanModeShown: hub.signals.isCodexPlanModeShown(pane: pane.paneID)", "isSubAgentDoubtLetGo: monitor.isCodexSubAgentDoubtLetGo",
    ] {
      XCTAssertTrue(observe.contains(part), part)
    }
    let successor = try Self.code("Orchestration/AgentLauncher+Successor.swift")
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle", in: successor)
    XCTAssertTrue(launch.contains("permissionMode: request.permissionMode,"))
    XCTAssertTrue(launch.contains("effort: request.effort, codexPermissions: request.codexPermissions)"))
    let staged = try Self.body(after: "private func startStaged(", in: successor)
    XCTAssertTrue(staged.contains("automation: arguments, permissionMode: permissionMode, codexEffort: effort, codexPermissions: codexPermissions)"))
  }

  // MARK: The saved handoff's folder (review-f3 M6)

  /// ⟲ Every launch the planner prepares passes the agent's handoffs folder: a kickoff that names a
  /// saved handoff gets `--add-dir` for it (AutomationLaunchArguments decides when).
  func testThePlannerPassesTheHandoffsFolder() throws {
    let planner = try Self.code("Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    XCTAssertTrue(planner.contains("handoffsFolder: layout.handoffsFolder(agent.agentID).path"))
  }

  // MARK: Launch recovery (F3 #6, I8)

  /// ⟲ The control is installed when the service is built — before any launch — and the registry runs
  /// recovery before every lineage read and launch record, so no pane of an agent starts first.
  func testRecoveryRunsBeforeTheAgentsFirstReadOrLaunch() throws {
    let initBody = try Self.body(after: "init(hub: AgentAutomationHub, messaging: MessagingService)", in: try Self.service)
    XCTAssertTrue(initBody.contains("hub.registry?.installRecovery(PaneRotationControl("))
    let registry = try Self.registry
    try Self.assertOrder(
      "await recover(agent, expectingHistory: expectingHistory)", ".load(expectingHistory: expectingHistory)",
      in: try Self.body(after: "func lineage(of agent: AgentID, expectingHistory: Bool) async -> LineageLoad", in: registry))
    try Self.assertOrder(
      "await self.recover(agent, expectingHistory: expectingHistory)", "self.recordLaunchNow(",
      in: try Self.body(after: "func recordLaunch(", in: registry))
    XCTAssertTrue(
      try Self.body(after: "private func recover(_ agent: AgentID, expectingHistory: Bool) async", in: registry)
        .contains("RotationRecovery(store: store, control: control).recover("))
  }

  /// ⟲ review-f3 M7a: recovery runs ONCE per agent per process — a second read waits for the first
  /// recovery and never runs another (which would roll back the open rotation of a running agent).
  func testRecoveryRunsOncePerAgent() throws {
    let recover = try Self.body(
      after: "private func recover(_ agent: AgentID, expectingHistory: Bool) async", in: try Self.registry)
    try Self.assertOrder("if let running = recoveries[agent] { return await running.value }", "RotationRecovery(", in: recover)
    try Self.assertOrder("recoveries[agent] = recovery", "await recovery.value", in: recover)
  }

  /// I8: an entry behind a won cutover is rebuilt from the journal after recovery.
  func testSavedEntriesAreRebuiltAfterRecovery() throws {
    let rebuild = try Self.body(after: "func rebuildSavedSessions()", in: try Self.agents)
    try Self.assertOrder("registry.lineage(of: entry.agentID", "RecoveredDescriptor.rebuilt(entry, from: lineage)", in: rebuild)
    XCTAssertTrue(rebuild.contains("launcher.saveRecoveredEntry(rebuilt)"))
  }

  /// ⟲ review-f3 B7: at start each saved journal is read first without a lock or a folder made
  /// (`SavedSessionRebuild.peek`), and only one with recovery's work goes on to the registry, which opens
  /// it as the writer.
  func testSavedJournalsOpenAsTheWriterOnlyWithWork() throws {
    let rebuild = try Self.body(after: "func rebuildSavedSessions()", in: try Self.agents)
    try Self.assertOrder("SavedSessionRebuild.peek(entry.agentID, layout: layout", "SavedSessionRebuild.needsWriter(entry, peek: peek)", in: rebuild)
    try Self.assertOrder("guard SavedSessionRebuild.needsWriter(entry, peek: peek) else { continue }", "registry.lineage(of: entry.agentID", in: rebuild)
    XCTAssertEqual(rebuild.components(separatedBy: "registry.").count - 1, 1, "one registry call, after the look")
  }

  /// ⟲ review-f3 B1: Relaunch reads the lineage, then rebuilds the entry, BEFORE it resumes anything —
  /// and a rebuilt entry's conversation wins over an in-run record's.
  func testARelaunchRebuildsTheEntryBeforeItResumes() throws {
    let launcher = try Self.code("Orchestration/AgentLauncher.swift")
    let relaunch = try Self.body(
      after: "public func relaunch(descriptor saved: AgentSessionDescriptor) async throws -> AgentLaunchOutcome", in: launcher)
    try Self.assertOrder("automation?.lineage(", "RecoveredDescriptor.forRelaunch(saved, lineage: lineage)", in: relaunch)
    try Self.assertOrder("RecoveredDescriptor.forRelaunch(saved, lineage: lineage)", "try await resume(", in: relaunch)
    XCTAssertTrue(relaunch.contains("let latest = isRebuilt ? nil : tracker.record(for: descriptor.id)?.conversation"))
  }

  // MARK: B9

  /// ⟲ review-f3 B5: the rotation service's copy of each lineage keeps the registry's cache rule — the
  /// compiler lets only RotationService.swift write it, and there only `keepLineage` does.
  func testTheServicesLineagesKeepTheCacheRule() throws {
    let service = try Self.service
    XCTAssertTrue(service.contains("private(set) var lineages: [AgentID: LineageLoad]"))
    let writes = try NSRegularExpression(pattern: #"lineages\[[^\]]*\]\s*=[^=]"#)
    XCTAssertEqual(writes.numberOfMatches(in: service, range: NSRange(service.startIndex..., in: service)), 1, "one writer")
    let keep = try Self.body(after: "func keepLineage(_ load: LineageLoad, of agent: AgentID)", in: service)
    XCTAssertTrue(keep.contains("if LineageCache.keeps(load, over: lineages[agent]) { lineages[agent] = load }"))
    let agents = try Self.agents
    XCTAssertEqual(agents.components(separatedBy: "keepLineage(").count - 1, 2, "both reads keep the rule")
  }

  /// ⟲ B9: the registry's cache goes through `LineageCache` everywhere, and a binding uses the binder
  /// that retries a revision conflict.
  func testTheRegistryCacheNeverTakesAnOlderLoad() throws {
    let registry = try Self.registry
    let assignments = registry.components(separatedBy: "lineages[agent] =").count - 1
    XCTAssertEqual(assignments, 1, "the cache is written in one place")
    XCTAssertTrue(
      try Self.body(after: "private func cache(_ load: LineageLoad, of agent: AgentID)", in: registry)
        .contains("LineageCache.keeps(load, over: lineages[agent])"))
    XCTAssertTrue(
      try Self.body(after: "private func bindReadyConversations(of agent: AgentID) async", in: registry)
        .contains("ConversationBinder.bind("))
  }

  // MARK: Coordinators (N-C)

  /// ⟲ review-i1c N-C: no App code reloads a coordinator (its `load()` resets a refused adopt's
  /// automation off); a replaced one must be idle and not off for a restart-only reason.
  func testNoCoordinatorIsEverReloaded() throws {
    let rotation = Self.sources.appendingPathComponent("Orchestration/Rotation")
    let files = try FileManager.default.contentsOfDirectory(at: rotation, includingPropertiesForKeys: nil)
    XCTAssertGreaterThan(files.count, 5)
    for file in files where file.pathExtension == "swift" {
      let code = ToolbarSourcePin.withoutComments(try String(contentsOf: file, encoding: .utf8))
      XCTAssertFalse(code.contains("coordinator.load("), "\(file.lastPathComponent) reloads a coordinator")
    }
    let replace = try Self.body(after: "static func canReplace(_ status: RotationStatus) -> Bool", in: try Self.agents)
    XCTAssertTrue(replace.contains("!status.phase.isRunning"))
    XCTAssertTrue(replace.contains("status.automationOff == nil || status.automationOff == RotationBanners.noHistoryYet"))
  }

  /// ⟲ review-f3 M1: a pane kept locked after a refused adopt shows the restart lock banner.
  func testALockKeptAfterARefusedAdoptSaysToRestart() throws {
    let display = try Self.body(after: "func refreshDisplay(_ agent: AgentID)", in: try Self.agents)
    XCTAssertTrue(display.contains("RotationBanners.lockBanner(rotation.status, isInputLocked: isLocked)"))
    XCTAssertTrue(display.contains("hub.board.publish(lock, pane: pane)"))
    XCTAssertTrue(display.contains("hub.signals.monitor(of: pane)?.current.isInputLocked"))
  }

  /// ⟲ review-f3 M7b: the rotation's own successor keeps its coordinator (and the held Continue); only
  /// a launch or relaunch generation gets a new one.
  func testTheRotationsSuccessorKeepsItsCoordinator() throws {
    let agents = try Self.agents
    let adopt = try Self.body(after: "private func adopt(_ agent: AgentRef, lineage: AgentLineage", in: agents)
    XCTAssertTrue(adopt.contains("if reason == .rotation || reason == .failover {"))
    try Self.assertOrder("rotation.activeGeneration = agent.generation", "guard Self.canReplace(rotation.status)", in: adopt)
    let refresh = try Self.body(after: "private func refreshLineage(_ agent: AgentID)", in: agents)
    XCTAssertTrue(refresh.contains("start.reason == .rotation || load.lineage?.record(of: active)?.start.reason == .failover"))
  }

  // MARK: Relaunch of an exited predecessor (review-i1c N-E)

  /// ⟲ A relaunch — a cell's, or one from Previous sessions — rolls back a rotation of that session
  /// first, once its conversation is claimed and before it decides who it is: a staged successor would
  /// keep the agent counted live (a new agent) and its name number (another number).
  func testARelaunchRollsTheExitedPredecessorsRotationBackFirst() throws {
    let launcher = try Self.code("Orchestration/AgentLauncher.swift")
    let resume = try Self.body(after: "private func resume(", in: launcher)
    try Self.assertOrder("try await onLookupQueue", "await automation?.relaunching(saved.agent)", in: resume)
    try Self.assertOrder("await automation?.relaunching(saved.agent)", "await relaunchDecision(of: saved", in: resume)
    let planner = try Self.code("Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let relaunching = try Self.body(after: "func relaunching(_ agent: AgentRef) async", in: planner)
    XCTAssertEqual(
      Self.oneLine(relaunching), "let rollback = lock.withLock { relaunchRollback } await rollback?(agent)")
    let service = try Self.service
    let initializer = try Self.body(after: "init(hub: AgentAutomationHub, messaging: MessagingService)", in: service)
    XCTAssertTrue(
      initializer.contains(
        "hub.planner.installRelaunchRollback { [weak self] agent in await self?.rollBackForRelaunch(of: agent) }"))
    let rollBack = try Self.body(after: "func rollBackForRelaunch(of agent: AgentRef) async", in: service)
    XCTAssertEqual(
      Self.oneLine(rollBack), "await agents[agent.agentID]?.coordinator.rollBackForRelaunch(of: agent)")
  }

  // MARK: Availability (N-D, review-f1)

  /// ⟲ review-i1c N-D and review-f1: availability takes the launcher's `canLaunchSuccessor` and whether
  /// the pane's generation is the active one.
  func testAvailabilityAsksTheLauncherAndTheLineage() throws {
    let availability = try Self.body(
      after: "func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability", in: try Self.service)
    XCTAssertTrue(availability.contains("canLaunchSuccessor: launcher.canLaunchSuccessor"))
    XCTAssertTrue(availability.contains("$0.activeGeneration == agent.generation"))
    XCTAssertTrue(availability.contains("RotationAvailability.refusal("))
    for action in ["func rotateNow(pane: UUID)", "func rotate(pane: UUID, to target: RotationTarget, reason: RotationReason"] {
      XCTAssertTrue(try Self.body(after: action, in: try Self.service).contains("availability("), action)
    }
  }

  // MARK: Observations (I4, A9)

  /// ⟲ I4: every observation carries a scan made after the tick began; none is made elsewhere. Its
  /// processes go through the pane's sightings first: one holds after two scans 2 s apart (review-f3
  /// round 3 N3). lane-mark6 item 1: one read of the pane's signals tells the tree by its turns and makes
  /// the observation, so a turn end the observation knows, the tree's look knows too.
  func testObservationsCarryAFreshScan() throws {
    let service = try Self.service
    XCTAssertEqual(service.components(separatedBy: "self.observe(").count - 1, 1, "one caller")
    let tick = try Self.body(after: "private func tick()", in: service)
    let read = "guard let signals = self.hub.signals.monitor(of: pane)?.current.signals else { return }"
    let noting = "noting(scan.operations(turns: turns, verdicts: verdicts), atUptime: scan.uptime)"
    let observe =
      "self.observe(scan.target.pane, signals: signals, protectedOperations: seen.holding, cliHelpers: scan.helpers(turns: turns, verdicts: verdicts),"
    // lane-mark8 item 3: the tree's children are placed once their records are in, with the turns this observation reads, and the hub's one store keeps them for the run's looks.
    let verdicts = "let verdicts = self.hub.childVerdicts.note(scan.tree, root: scan.target.root, turns: turns, at: Date(), pane: pane, orphanOrigins: scan.orphans.compactMap(\\.origin))"
    try Self.assertOrder("Self.scan(target, known: known)", read, in: tick)
    try Self.assertOrder(read, "let turns = signals.machine.turnWindows", in: tick)
    try Self.assertOrder("let turns = signals.machine.turnWindows", verdicts, in: tick)
    try Self.assertOrder(verdicts, noting, in: tick)
    try Self.assertOrder(noting, observe, in: tick)
    XCTAssertTrue(tick.contains("hub.childVerdicts.keep(only: live)"), "a gone pane's verdicts stay")
    XCTAssertTrue(tick.contains("sightings = sightings.filter { live.contains($0.key) }"), "a gone pane's sightings stay")
    // lane-mark4 item 1: the same tree's own helpers go with it, for the hold after a run went back for one.
    XCTAssertTrue(
      service.contains("ProtectedOperationScan.helpersInFlight(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)"),
      "the scan carries no helpers")
    // lane-mark10 item 8: and its Stop phase, for the words of a wait while the pane is busy.
    try Self.assertOrder(observe, "stopPhase: scan.stopPhase(turns: turns, verdicts: verdicts))", in: tick)
    XCTAssertTrue(
      service.contains("ProtectedOperationScan.stopPhase(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)"),
      "the scan carries no Stop phase")
    XCTAssertTrue(try Self.body(after: "private func observe(", in: service).contains("cliHelpers: cliHelpers, stopPhase: stopPhase)"), "the observation drops it")
    // The observation reads the same signals: no second read of the monitor's machine.
    let made = try Self.body(after: "private func observe(", in: service)
    XCTAssertFalse(made.contains("monitor.current.signals"), "the observation reads the pane's signals again")
  }

  /// ⟲ lane-proc R2b: the helpers a pane's CLI started at launch live as long as it does, so the cutover's wait
  /// for the CLI's own helpers leaves out the pane's own set (`LaunchTimeProcesses`), from the hub's one store
  /// and so does the tick's scan (lane-mark4 item 3: a server from launch is one process, and what it starts holds). A tree is noted only
  /// with a drain of the pane's signals made AFTER that tree was read, and never off an undrained spool: a read
  /// of the timer's last state could take a hook the session's turn started a moment ago.
  func testLaunchTimeHelpersAreNotedWithADrainMadeAfterTheTreeWasRead() throws {
    let service = try Self.service
    let tick = try Self.body(after: "private func tick()", in: service)
    try Self.assertOrder(
      "self.noteLaunchTime(scan)",
      "self.observe(scan.target.pane, signals: signals, protectedOperations: seen.holding, cliHelpers: scan.helpers(turns: turns, verdicts: verdicts),", in: tick)
    XCTAssertTrue(tick.contains("hub.launchProcesses.keep(only: live)"), "a gone pane's set stays")
    let scan = try Self.body(after: "nonisolated private static func scan(", in: service)
    XCTAssertTrue(scan.contains("let tree = ProtectedOperationScan.snapshot(root: target.root)"), "the tick reads no tree")
    // lane-mark3 item 8: a `git` in the CLI's own trees holds the safe point and is named, as git always was: Corc never stops git.
    // lane-mark4 item 3: with the pane's set, so what a server from launch starts holds, git too, listed once.
    let operations = try Self.body(after: "func operations(turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation]", in: service)
    XCTAssertTrue(
      Self.oneLine(operations).contains(
        "let processes = ProtectedOperationScan.backgroundProcesses(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts) "
          + "+ ProtectedOperationScan.ownGit(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)"),
      "the tick's scan leaves out the CLI's own git, the set or the turns")
    XCTAssertTrue(tick.contains("launchTime: hub.launchProcesses.value(of: pane.paneID), launcher: launcher)"), "the tick's scan has no set")
    XCTAssertTrue(Self.oneLine(scan).contains("return Scan(target: target, tree: tree,"), "the noted tree is the scanned one")
    let note = try Self.body(after: "private func noteLaunchTime(_ scan: Scan)", in: service)
    XCTAssertEqual(
      Self.oneLine(note),
      "let pane = scan.target.pane.paneID let store = hub.launchProcesses "
        + "guard store.value(of: pane).wantsNote(of: scan.tree, root: scan.target.root), "
        + "let monitor = hub.signals.monitor(of: pane) else { return } "
        + "Task { let drained = await monitor.drainForWrite() "
        + "let hasTurnActivity = drained.undrained == nil ? drained.signals.machine.turnActivitySinceStart : nil "
        + "store.note(scan.tree, root: scan.target.root, hasTurnActivity: hasTurnActivity, pane: pane) }")
    XCTAssertEqual(service.components(separatedBy: "launchProcesses.note(").count + service.components(separatedBy: "store.note(").count - 2, 1, "one writer")
    let hub = try Self.code("Orchestration/Automation/AgentAutomationHub.swift")
    XCTAssertTrue(hub.contains("let launchProcesses = PaneLaunchProcesses()"))
  }

  /// ⟲ review-f3 B4: each pane scans on its own thread through the scheduler (no batch, no tick-wide
  /// flag), only a pane rotation observes is scanned, and a git look is kept only when the scan made one.
  func testEachPaneScansOnItsOwnAndOnlyWhenObserved() throws {
    let service = try Self.service
    let tick = try Self.body(after: "private func tick()", in: service)
    XCTAssertTrue(tick.contains("scanner.start(target.pane.paneID, scan: { Self.scan(target, known: known) })"))
    XCTAssertTrue(tick.contains("canFollowThrough(pane)"), "a pane rotation never observes is scanned")
    XCTAssertTrue(tick.contains("if let folder = scan.target.folder, let looked = scan.looked {"))
    for gone in ["isTicking", "isTickDue", "targets.map {"] {
      XCTAssertFalse(service.contains(gone), gone)
    }
    let scan = try Self.body(after: "nonisolated private static func scan(", in: service)
    XCTAssertTrue(scan.contains("let looked = known == nil ? target.folder.map { GitDirectoryCache.look($0) } : nil"))
  }

  /// ⟲ review-f3 B4: an owner command goes to the agent's pipeline when it is sent — never with an
  /// observation — and one sent before the coordinator was made follows it there.
  func testOwnerCommandsNeverWaitForAnObservation() throws {
    let service = try Self.service
    let command = try Self.body(after: "private func command(_ command: OwnerCommand, agent: AgentID)", in: service)
    try Self.assertOrder("rotation.send(.command(command))", "tickSoon()", in: command)
    XCTAssertTrue(command.contains("waitingCommands[agent, default: []].append(command)"))
    XCTAssertTrue(try Self.body(after: "private func observe(_ pane: AutomationPane", in: service).contains("owner: nil,"))
    let adopt = try Self.body(after: "private func adopt(_ agent: AgentRef, lineage: AgentLineage", in: try Self.agents)
    try Self.assertOrder("agents[agent.agentID] = rotation", "sendWaitingCommands(agent.agentID)", in: adopt)
    let agent = try Self.code("Orchestration/Rotation/RotationAgent.swift")
    XCTAssertTrue(agent.contains("case .command(let command): await coordinator.command(command)"))
  }

  /// ⟲ review-i1c N-D, review-anyver F1: a pane whose rotation could never follow through is never observed, so no
  /// automatic rotation types a handoff request there either — nor builds one for it: a pane whose live gate is paused
  /// (a change its self-check found) can't follow through. Rotate Now, Start Fresh Session and Rotate To refuse it too,
  /// in the pause's words.
  func testAPaneThatCantFollowThroughIsNeverObserved() throws {
    let service = try Self.service
    let observe = try Self.body(after: "private func observe(_ pane: AutomationPane", in: service)
    XCTAssertTrue(observe.contains("canFollowThrough(pane)"))
    let follow = try Self.body(after: "func canFollowThrough(_ pane: AutomationPane) -> Bool", in: service)
    for part in [
      "RotationAvailability.canFollowThrough(", "canLaunchSuccessor: launcher.canLaunchSuccessor",
      "use: hub.liveAutomationUse(of: pane.agent))",
    ] {
      XCTAssertTrue(follow.contains(part), part)
    }
    XCTAssertFalse(follow.contains(".claude"), "either provider follows through, behind its writes (A1, CX8)")
    let availability = try Self.body(after: "func availability(_ action: AgentAutomationAction, pane: UUID)", in: service)
    XCTAssertTrue(
      availability.contains("RotationAvailability.refusal(rotationAction, use: hub.liveAutomationUse(of: agent), facts: facts)"))
    let perform = try Self.body(after: "func perform(_ action: AutomationBannerAction, pane: UUID)", in: service)
    XCTAssertTrue(perform.contains("case .rotateNow, .startFreshSession:\n      guard availability(.rotateNow, pane: pane).isAvailable"))
    let hub = try Self.body(
      after: "func liveAutomationUse(of agent: AgentRef) -> AgentAutomationUse",
      in: try Self.code("Orchestration/Automation/AgentAutomationHub.swift"))
    XCTAssertTrue(hub.contains("planner.automationUse(of: agent, livePause: signals.livePause(of: agent), hasConversation: signals.hasConversation(of: agent))"))
    XCTAssertTrue(
      try Self.body(after: "func automationUse(of agent: AgentRef) -> AgentAutomationUse", in: try Self.code("Orchestration/Automation/AgentAutomationHub.swift"))
        .contains("planner.automationUse(of: agent, hasConversation: signals.hasConversation(of: agent))"),
      "#87: a held message's note says what a Relaunch can do for this pane")
    let live = try Self.body(
      after: "func livePause(of agent: AgentRef) -> WritePause?", in: try Self.code("Orchestration/Signals/AgentSignalsService.swift"))
    XCTAssertTrue(live.contains("case .paused(let pause) = monitors.monitor(of: pane)?.current.signals.writeGate(signalSupport)"))
  }

  /// ⟲ A9: pane activity goes through the agent's one ordered pipeline, and the turn watch is fed
  /// first, in the drain's order.
  func testActivityGoesThroughTheAgentsPipeline() throws {
    let found = try Self.body(after: "private func signalsFound(", in: try Self.service)
    try Self.assertOrder("turnWatch.feed(events, of: agent)", "rotation.send(.activity(", in: found)
  }

  /// ⟲ A CLI that exited (a successor killed during `awaitingReady`) fails its turn waits at once, not at
  /// the coordinator's deadline.
  func testAnExitedPaneEndsItsTurnWaits() throws {
    let tick = try Self.body(after: "private func tick()", in: try Self.service)
    XCTAssertTrue(tick.contains("hub.signals.snapshots[pane.paneID]?.state == .exited"))
    XCTAssertTrue(tick.contains("for agent in changes.exited { turnWatch.ended(agent) }"))
    XCTAssertTrue(tick.contains("for agent in changes.gone { turnWatch.forget(agent) }"))
  }

  /// ⟲ review-rot4 S3: kept replies no reader came for are looked for — and removed — only while the data folder
  /// may be used (the hub's check has passed), and every sweep asks again: the tick makes the one call, behind
  /// that gate. The service sweeps nowhere else.
  func testLeftoverRepliesAreSweptOnlyWhileTheDataFolderMayBeUsed() throws {
    let service = try Self.service
    let tick = try Self.body(after: "private func tick()", in: service)
    XCTAssertTrue(tick.contains("if hub.offReason == nil { turnWatch.sweepLeftoversIfDue() }"))
    XCTAssertEqual(service.components(separatedBy: "sweepLeftoversIfDue").count, 2, "one call in the service")
    XCTAssertFalse(service.contains("removeLeftovers"), "the service removes nothing itself")
  }

  /// The rotation's nonces are the lowercase markers the turn watch and A9 match on.
  func testTheEnvironmentUsesTheLiveConformers() throws {
    let environment = try Self.body(after: "private func environment(", in: try Self.agents)
    for part in [
      "makeNonce: RotationNonce.make", "PaneRotationControl(seams: RotationPaneSeamsAdapter(hub: hub))",
      "LayoutHandoffArchive(layout: layout)", "AgentHandoffInputs(", "turnEnds: turnEnds", "launcher: PlainSuccessorLauncher(launcher: launcher)",
    ] {
      XCTAssertTrue(environment.contains(part), part)
    }
  }

  /// ⟲ review-f3a MF2: the live seams the cutover asks before it retires a pane — the unsent draft (CT-76)
  /// from the pane's own input machine, as of now (an unseen Enter's window ends by the clock, lane-cx3
  /// S3), and the rescan of the pane's own CLI tree, off the main thread (review-f3 B3). A stub answering
  /// "no draft" or "no process" would pass every package suite.
  func testTheCutoverAsksTheLivePane() throws {
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    let draft = try Self.body(after: "func unsentInput(pane: UUID) async -> UnsentInput?", in: adapter)
    XCTAssertEqual(draft.trimmingCharacters(in: .whitespacesAndNewlines), "await hub.signals.unsentInput(pane: pane)")
    // The whole body, as the draft pins: a `return []` above it would pass a `contains` (review-f3a delta S4).
    let rescan = try Self.body(after: "func backgroundProcesses(pane: UUID) async -> [ProtectedOperation]", in: adapter)
    XCTAssertEqual(
      Self.oneLine(rescan),
      "guard let look = await look(pane: pane) else { return [] } "
        + "return ProtectedOperationScan.backgroundProcesses(in: look.tree, root: look.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts) "
        + "+ (await workOrphans(pane: pane, look: look))")
    // headed-89 U6: the wait for what the CLI started for itself reads the same live tree, without the pane's launch-time set. One that answered "none" would let retire end a hook
    // that runs. lane-mark6 item 1: whenever it was born.
    let helpers = try Self.body(after: "func helpersInFlight(pane: UUID) async -> [ProtectedOperation]", in: adapter)
    XCTAssertEqual(
      Self.oneLine(helpers),
      "guard let look = await look(pane: pane) else { return [] } "
        + "return ProtectedOperationScan.helpersInFlight(in: look.tree, root: look.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)")
    // lane-mark6 item 7: the look before Corc types reads the same live tree. One that answered "none" would type into the Stop phase.
    let stopPhase = try Self.body(after: "func stopPhaseProcesses(pane: UUID) async -> [ProtectedOperation]", in: adapter)
    XCTAssertEqual(
      Self.oneLine(stopPhase),
      "guard let look = await look(pane: pane) else { return [] } "
        + "return ProtectedOperationScan.stopPhase(in: look.tree, root: look.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)")
    // lane-mark6 item 1: the tree first, off the main thread, then the pane's turns on a drain made after it.
    let look = try Self.body(after: "private func look(pane: UUID) async", in: adapter)
    XCTAssertEqual(
      Self.oneLine(look),
      "guard let root = await hub.signals.session(of: pane)?.session.childPID, root > 0 else { return nil } "
        + "let launchTime = hub.launchProcesses.value(of: pane) "
        + "let tree = await OwnThread.run { ProtectedOperationScan.snapshot(root: root) } "
        + "let turns = await hub.signals.monitor(of: pane)?.drainForWrite().signals.machine.turnWindows ?? .none "
        + "let origins = (await hub.launcher)?.orphans(ofPane: pane).compactMap(\\.origin) ?? [] "
        + "let verdicts = hub.childVerdicts.note(tree, root: root, turns: turns, at: Date(), pane: pane, orphanOrigins: origins) "
        + "return (tree, root, turns, launchTime, verdicts)")
    let signals = try Self.code("Orchestration/Signals/AgentSignalsService.swift")
    let machine = try Self.body(after: "func unsentInput(pane: UUID) -> UnsentInput?", in: signals)
    // lane-rsafe: with a look at the pane's input box, taken before the machine is read (`ClaudeBoxWiringSourceTests`).
    // CX8's review, F1: a Codex pane's too, and what says its box stood quiet: the same rule as the verdict.
    XCTAssertEqual(
      Self.oneLine(machine),
      "guard let monitor = monitors.monitor(of: pane) else { return nil } "
        + "let provider = monitor.configuration.subscription.provider "
        + "let look = provider == .codex ? codexBox(pane: pane, monitor: monitor) : claudeBox(pane: pane, provider: provider, monitor: monitor) "
        + "if provider == .codex, let look { monitor.noteBoxLook(look) } "
        + "let signals = monitor.current.signals "
        + "return signals.machine.unsentInput(now: Date(), seen: look, terminal: signals.terminal)")
    let box = try Self.body(after: "private func codexBox(pane: UUID, monitor: AgentPaneMonitor) -> ClaudeBoxLook", in: signals)
    XCTAssertTrue(box.contains("codexOn: screen(of: pane)"), "a Codex look reads its idle main box")
  }

  /// ⟲ The review's M1 and M2, the App's two links: the one click on "Corc can't tell" gets from the control's seam to the holds every write reads. Both protocols' defaults pass nothing,
  /// so a dropped link would hold in silence. The rest of the chain is `CodexDoubtPassChainTests`.
  func testTheOneClickReachesTheHolds() throws {
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    let seam = try Self.body(after: "func passSubAgentDoubt(pane: UUID) async", in: adapter)
    XCTAssertTrue(seam.contains("await hub.signals.passSubAgentDoubt(pane: pane)"), seam)
    let signals = try Self.code("Orchestration/Signals/AgentSignalsService.swift")
    let service = try Self.body(after: "func passSubAgentDoubt(pane: UUID)", in: signals)
    XCTAssertTrue(service.contains("monitors.holds.passSubAgentDoubt(pane: pane)"), service)
  }

  /// ⟲ Relaunch, the App's part: a relaunch generation moves the wait first, by pane id so it stands before signals watch the pane, and whatever comes of the rest. The coordinator stops only once a new
  /// one can be made, and that one takes the wait. The rest is `testAPlanWaitFollowsARelaunch`.
  func testARelaunchTakesTheWaitToItsPane() throws {
    let adopt = try Self.body(after: "private func adopt(_ agent: AgentRef, lineage: AgentLineage", in: try Self.agents)
    try Self.assertOrder("planWaitNote = await rotation.coordinator.planWaitNote", "hub.signals.setPlanModeWait(true, pane: pane)", in: adopt)
    try Self.assertOrder("hub.signals.setPlanModeWait(true, pane: pane)", "await rotation.coordinator.waitAfterPlanMode(in: agent)", in: adopt)
    try Self.assertOrder("await rotation.coordinator.waitAfterPlanMode(in: agent)", "guard Self.canReplace(rotation.status)", in: adopt)
    try Self.assertOrder("guard let environment = await environment(for: agent.agentID, registry: registry)", "agents[agent.agentID]?.stop()", in: adopt)
    try Self.assertOrder("agents[agent.agentID] = rotation", "if let planWaitNote { await rotation.coordinator.waitAfterPlanMode(in: agent, note: planWaitNote) }", in: adopt)
  }

  /// ⟲ CX8, the App's links: the wait after Plan mode gets from the control's seam to the holds every write reads, the badge's verdict reads it, and a pane gone for good takes it back. The
  /// rest of the chain is `CodexDoubtPassChainTests.testThePlanWaitReachesTheVerdictAtTheWrite`.
  func testThePlanWaitReachesTheHolds() throws {
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    let seam = try Self.body(after: "func setPlanModeWait(_ isWaiting: Bool, pane: UUID) async", in: adapter)
    XCTAssertTrue(seam.contains("await hub.signals.setPlanModeWait(isWaiting, pane: pane)"), seam)
    let signals = try Self.code("Orchestration/Signals/AgentSignalsService.swift")
    let service = try Self.body(after: "func setPlanModeWait(_ isWaiting: Bool, pane: UUID)", in: signals)
    XCTAssertTrue(service.contains("monitors.holds.setPlanModeWait(isWaiting, pane: pane)"), service)
    XCTAssertTrue(signals.contains("isPlanModeWait: current.isPlanModeWait)"), "the badge's verdict reads the wait")
    let leaving = try Self.body(after: "private func leave(_ id: UUID)", in: signals)
    XCTAssertTrue(leaving.contains("setPlanModeWait(false, pane: id)"), leaving)
  }

  /// PF11: a rotation turn is recorded before its first byte and cleared when it never started.
  func testRotationTurnsAreRecordedAndCleared() throws {
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    XCTAssertTrue(adapter.contains("hub.turnOrigins.record(isStarting ? .rotation : .owner, pane: pane)"))
    XCTAssertTrue(adapter.contains("hub.injector.inject(write, into: pane, lease: lease, writeAhead: writeAhead)"))
  }

  // MARK: B13

  /// ⟲ B13: the grid moves an open sheet to the successor's pane before it closes a sheet whose pane
  /// went.
  func testTheGridMovesASheetToTheSuccessor() throws {
    let refresh = try Self.body(after: "func refresh()", in: try Self.code("Sessions/SessionGridModel.swift"))
    try Self.assertOrder("automationSheet?.following(replacements)", "panes[sheet.pane] == nil", in: refresh)
    // Following a cutover retains the existing presentation; the History child reloads for the new pane.
    let follow = try Self.code("Orchestration/Rotation/PaneAutomationSheet+Follow.swift")
    XCTAssertTrue(follow.contains("presentation: presentation"))
  }

  // MARK: The messages seam (I2)

  /// ⟲ F2's ledger reaches the rotation: MessagingService conforms to RotationMessagesProviding, every
  /// coordinator's environment takes the ledger-backed `rotationMessages` (a static cast the compiler
  /// checks), and no stand-in is left in the App.
  func testRotationsUseTheLedgerBackedMessages() throws {
    let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
    let code = try enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
      .map { ToolbarSourcePin.withoutComments(try String(contentsOf: $0, encoding: .utf8)) }.joined(separator: "\n")
    XCTAssertNotNil(code.range(of: #"extension MessagingService\s*:\s*RotationMessagesProviding"#, options: .regularExpression))
    XCTAssertTrue(code.contains("var rotationMessages: any RotationMessages"))
    XCTAssertTrue(code.contains("LedgerRotationMessages("), "the provider is F2's ledger adapter")
    XCTAssertFalse(code.contains("NoRotationMessages"), "a stand-in is left")
    let environment = try Self.body(after: "private func environment(", in: try Self.agents)
    XCTAssertTrue(environment.contains("let messages = (messaging as RotationMessagesProviding).rotationMessages"))
    XCTAssertTrue(environment.contains("messages: messages"))
  }

  /// ⟲ lane-mark12 item 2 (replaces lane-mark10 item 6's hold): what left the CLI's tree from one of its own trees is spared at retire, and no look lists it: not the run's
  /// waits, not the tick's helpers, not the Stop phase. Held, it only stalled (a 5-minute wait, a rollback, a hold until Rotate Anyway); dropped from the spared list, retire
  /// would end the owner's orphaned hook unasked, as headed-mark2 saw.
  func testTheCLIsOwnOrphansAreSparedAndNeverListed() throws {
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    for seam in ["func helpersInFlight(pane: UUID) async -> [ProtectedOperation]", "func stopPhaseProcesses(pane: UUID) async -> [ProtectedOperation]"] {
      let body = try Self.body(after: seam, in: adapter)
      XCTAssertFalse(body.contains("rphans"), "\(seam) lists an orphan: \(body)")
    }
    // lane-mark12 item 1: the look is bounded and a failed one spares every orphan (`RetireSparing`, tested in OrchestrationCore); with no orphan there is no look.
    // lane-mark13 item 7: the orphans are read through a closure, again after the look, so one made during it is classed (or spared, with a failed look).
    // lane-mark14 item 5: `retire` is the outcome's, which says what the end left running for a `git`.
    XCTAssertEqual(Self.oneLine(try Self.body(after: "func retire(_ agent: AgentRef) async -> Bool", in: adapter)), "await retireOutcome(agent).isEnded")
    let retire = try Self.body(after: "func retireOutcome(_ agent: AgentRef) async -> RetireOutcome", in: adapter)
    XCTAssertEqual(
      Self.oneLine(retire),
      "guard let launcher = await hub.launcher else { return RetireOutcome(isEnded: true) } "
        + "let pane = launcher.trackedPane(of: agent) "
        + "let spared = await RetireSparing.spared({ pane.map { launcher.orphans(ofPane: $0) } ?? [] }) { await self.retireLook(of: agent) } "
        + "let report = await launcher.retire(agent, sparing: spared) "
        // lane-mark15 items 1 and 3: what retire signalled while it ran, and whether the old CLI is held for a `git`.
        + "return RetireOutcome( isEnded: report.isEnded, leftForGit: report.leftForGit, isEndedButForGit: report.isEndedButForGit, signalled: report.signalled, "
        + "isOldSessionHeld: report.isRootLeft)")
    let look = try Self.body(after: "private func retireLook(of agent: AgentRef) async -> RetireSparing.Look?", in: adapter)
    XCTAssertTrue(look.contains("let look = await look(pane: pane)"), look)
    for list in ["func helpers(turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation]", "func stopPhase(turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation]"] {
      let body = try Self.body(after: list, in: try Self.service)
      XCTAssertFalse(body.contains("rphans"), "the tick's \(list) lists an orphan: \(body)")
    }
    XCTAssertTrue(try Self.service.contains("let orphans = target.launcher.orphans(ofPane: target.pane.paneID)"), "the scan reads no orphan")
  }

  /// ⟲ lane-mark13 item 1 (review-mark4 F1: a `git` under the owner's hook died 0.145 s into Rotate Anyway's end): the click's end of a Stop-phase hook goes through the
  /// launcher's `endHook`, which never signals a tree with a `git` in it (tested live in OrchestrationCore). Through `end(process:)`, a seam that forgot, it would.
  func testRotateAnywaysEndOfAHookNeverStopsGit() throws {
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    let endHook = try Self.body(after: "func endHook(process: AgentProcessIdentity) async -> Bool", in: adapter)
    XCTAssertEqual(Self.oneLine(endHook), "guard let launcher = await hub.launcher else { return false } return await launcher.endHook(process: process)")
  }

  /// ⟲ lane-mark13 item 4 (review-mark4 F4): the pane banner's Rotate Anyway carries what that banner named, read off the board's rotation banner the click answered, and the
  /// coordinator passes or ends only those (`rotateAnyway(_:)`, tested in SessionRotation). Sent as the bare `.rotateAnyway` command, it acted on whatever waited when it landed:
  /// a click aimed at the process banner SIGTERMed the owner's hook.
  func testRotateAnywaySendsWhatItsBannerNamed() throws {
    let perform = try Self.body(after: "func perform(_ action: AutomationBannerAction, pane: UUID)", in: try Self.service)
    XCTAssertTrue(
      perform.contains("case .rotateAnyway: rotateAnyway(hub.board.banners(for: pane).first { $0.source == .rotation }?.rotateAnywayClick, agent: agent.agentID)"),
      perform)
    XCTAssertFalse(try Self.service.contains("command(.rotateAnyway"), "the bare command acts on whatever waits when it lands")
    let agent = try Self.code("Orchestration/Rotation/RotationAgent.swift")
    XCTAssertTrue(agent.contains("case .rotateAnyway(let clicked): await coordinator.rotateAnyway(clicked)"))
  }

  /// ⟲ lane-mark11 item 2: what left the CLI's tree from the agent's work keeps the work rules, in the tick's operations (held below the mark, named, in a mark run's begin list) and
  /// in the cutover's rescan. Dropped from either, an orphaned dev server dies at retire unnamed.
  func testTheAgentsOrphansKeepTheWorkRules() throws {
    let operations = try Self.body(after: "func operations(turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation]", in: try Self.service)
    XCTAssertTrue(
      Self.oneLine(operations).contains(
        "+ (rootEntry.map { ProtectedOperationScan.workOrphans(orphans, root: $0, turns: turns, launchTime: target.launchTime, verdicts: verdicts) } ?? [])"),
      operations)
    let adapter = try Self.code("Orchestration/Rotation/RotationPaneSeamsAdapter.swift")
    let work = try Self.body(after: "private func workOrphans(pane: UUID, look: Look) async -> [ProtectedOperation]", in: adapter)
    XCTAssertTrue(
      Self.oneLine(work).contains(
        "return ProtectedOperationScan.workOrphans(found.orphans, root: found.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)"),
      work)
  }

  /// ⟲ lane-mark12 item 10: the built handoff's own status takes no index lock, as the panel's refresh does (GitPanelCore's `GitCommand.noOptionalLocks`): a rotation's tick would read
  /// it as the folder's git ("Git is busy in this folder.").
  func testTheHandoffsOwnGitTakesNoIndexLock() throws {
    let inputs = try Self.code("Orchestration/Rotation/AgentHandoffInputs.swift")
    XCTAssertTrue(inputs.contains("git([GitCommand.noOptionalLocks, \"status\", \"--short\"], in: folder)"), inputs)
  }
}
