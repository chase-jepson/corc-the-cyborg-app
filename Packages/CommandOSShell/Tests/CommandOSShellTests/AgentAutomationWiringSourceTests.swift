import Foundation
import XCTest

/// The App has no test target: pins of the agent automation's wiring (core-three I1a #5, #6). Comments
/// are removed before anything is matched, so a comment can neither trip a pin nor satisfy one.
final class AgentAutomationWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App")

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(
      try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// `AgentLauncher.swift` and the extension files it was split into (review-i1c), so a count over the
  /// launcher still counts every one; the successor launcher's own file is not one of them.
  private static var launcherFiles: String {
    get throws {
      try [
        "AgentLauncher.swift", "AgentLauncher+OwnCopyLock.swift", "AgentLauncher+CodexConversation.swift",
        "AgentLauncher+SavedSessions.swift",
      ].map { try code("Sources/Orchestration/" + $0) }.joined(separator: "\n")
    }
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> Substring {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.lowerBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return code[open.upperBound..<index] }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  private static func statements(_ body: Substring) -> [String] {
    body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  // MARK: #6 — the Debug-only data folder

  /// ⟲ Only a Debug build reads the override, through the Debug plan; a Release build stops at the flag
  /// (`releaseRefusal`), and so does a flag that can't be used — never a launch against the real folder. The
  /// order in `AppModel.init` is `DataFolderLaunchSourceTests`'.
  func testOnlyADebugBuildReadsTheOverride() throws {
    let launch = try Self.code("Sources/AppModel+DataFolder.swift")
    let body = String(try Self.body(after: "private static func dataFolderPlan(_ arguments: [String])", in: launch))
    let lines = Self.statements(Substring(body))
    let read = try XCTUnwrap(
      lines.firstIndex { $0.contains("override: launchFlag(CommandOSDataFolder.override(in: arguments)") }, "no read")
    let debug = try XCTUnwrap(lines.firstIndex(of: "#if DEBUG"))
    let otherwise = try XCTUnwrap(lines.firstIndex(of: "#else"))
    XCTAssertTrue(debug < read && read < otherwise, "the override is not read inside #if DEBUG")
    XCTAssertTrue(lines[otherwise + 1].hasPrefix("if let refusal = DataFolderLaunchPlan.releaseRefusal(in: arguments)"))
    let flag = String(try Self.body(after: "private static func launchFlag(", in: launch))
    XCTAssertTrue(flag.contains("case .failure(let problem): stopLaunch(problem.description(for: flag))"))
  }

  /// ⟲ (review-i1a NIT) Help ▸ Show Data Folder shows the folder this run uses — the Debug override
  /// when one is in effect — never a path of its own.
  func testShowDataFolderShowsTheFolderThisRunUses() throws {
    let help = try Self.code("Sources/Help/HelpCommands.swift")
    let reveal = String(try Self.body(after: "private static func revealDataFolder()", in: help))
    XCTAssertTrue(reveal.contains("let folder = CommandOSDataFolder.url"))
    XCTAssertFalse(help.contains("applicationSupportDirectory"), "a second copy of the path")
  }

  // MARK: #1 — the helper path

  /// ⟲ The helper path every launch names is where project.yml embeds it.
  func testTheHelperPathIsWhereTheBuildEmbedsIt() throws {
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    XCTAssertTrue(hub.contains(#"static let helperRelativePath = "Contents/Helpers/commandos-agent""#))
    let yaml = try String(contentsOf: Self.app.appendingPathComponent("project.yml"), encoding: .utf8)
    XCTAssertTrue(yaml.contains(#"helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers""#))
    XCTAssertTrue(yaml.contains(#""$helpers/commandos-agent""#))
  }

  // MARK: #5 — launch and quit call sites

  /// ⟲ Every agent launch asks the automation first — which makes `agents/<id>/` before the CLI can
  /// run a hook — and hands what it returns to the one resolver call.
  func testEveryLaunchAsksTheAutomationBeforeItResolves() throws {
    let launcher = try Self.launcherFiles
    XCTAssertEqual(launcher.components(separatedBy: "resolver.resolve(").count - 1, 1, "one resolver call")
    let prepare = try XCTUnwrap(launcher.range(of: "automation?.prepareLaunch("))
    let resolve = try XCTUnwrap(launcher.range(of: "resolver.resolve("))
    XCTAssertTrue(prepare.lowerBound < resolve.lowerBound)
    let call = launcher[resolve.lowerBound...].prefix(600)
    XCTAssertTrue(call.contains("automation: automationArguments, codexEffort: effort)"), "the resolver gets the automation arguments")
    XCTAssertTrue(launcher.contains("ProcessStartIdentity.read(pid: pane.session.childPID)"), "the process at spawn")
  }

  /// ⟲ (review-i1a LOW-1) A saved entry moves to its new generation only once that start is in the
  /// journal: the launch is saved first with the generation it resumed, the record follows, and only a
  /// start that landed moves the entry — in place, never adding back a replaced session.
  func testTheSavedGenerationFollowsTheLaunchRecord() throws {
    let launcher = try Self.code("Sources/Orchestration/AgentLauncher.swift")
    let start = Self.statements(try Self.body(after: "private func start(", in: launcher))
    XCTAssertTrue(start.contains { $0.contains("agent: decision.identity.agent, savedAgent: decision.savedAgent,") })
    let save = try XCTUnwrap(start.firstIndex { $0.hasPrefix("let warning = persistDescriptor(record.descriptor") })
    let record = try XCTUnwrap(start.firstIndex { $0.hasPrefix("recordGenerationStart(") })
    XCTAssertLessThan(save, record, "the entry is saved before its record can land")
    let task = String(try Self.body(after: "private func recordGenerationStart(", in: launcher))
    XCTAssertTrue(task.contains("guard AgentLaunchRecord.landed(start.generation, in: load) else { return }"))
    XCTAssertTrue(task.contains("self?.generationRecorded(record.id)"))
    let recorded = String(try Self.body(after: "private func generationRecorded(", in: launcher))
    XCTAssertTrue(recorded.contains("guard let recorded = tracker.launchRecorded(id) else { return }"))
    XCTAssertTrue(recorded.contains("AgentSessionPersistence.recordGeneration("))
    XCTAssertFalse(recorded.contains("upsert"), "never adds an entry back")
  }

  /// ⟲ CX2: Corc's file is settled only through OrchestrationCore's tested store, after the daemon route so the final
  /// parts decide, never on the main thread, and bounded. The store's `prepareLaunch` is the launch's one gate
  /// (`CodexProfileLaunchTests`). The trust check asks by the launch's own steps.
  func testThePlannerSettlesCorcsCodexFileThroughTheStore() throws {
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let prepare = String(try Self.body(after: "func prepareLaunch(", in: planner))
    let route = try XCTUnwrap(prepare.range(of: "CodexDaemonRoute.parts(parts, withoutDaemon: !runsThroughCodexDaemon)"))
    let settle = try XCTUnwrap(
      prepare.range(of: "if provider == .codex { parts = preparingCodexProfile(parts, subscription: subscription) }"))
    let note = try XCTUnwrap(prepare.range(of: "MessageToolsNote.forLaunch("))
    XCTAssertLessThan(route.lowerBound, settle.lowerBound, "after the route")
    XCTAssertLessThan(settle.lowerBound, note.lowerBound)
    let preparing = String(try Self.body(after: "private func preparingCodexProfile(", in: planner))
    XCTAssertTrue(preparing.contains("guard !Thread.isMainThread, let codexProfiles else { return parts }"), preparing)
    XCTAssertTrue(preparing.contains("BoundedWork.run(timeout: CodexMessageToolsProfileStore.launchTimeout)"), preparing)
    XCTAssertTrue(preparing.contains("codexProfiles.prepareLaunch(parts, codexHome: codexHome)"), preparing)
    // review-cx2 item 3: a launch that ran out of time is logged, and reaches the row.
    XCTAssertTrue(preparing.contains("Self.log.error("), preparing)
    XCTAssertTrue(preparing.contains("codexProfiles.noteLaunchTimeout(codexHome: codexHome)"), preparing)
    let loads = String(try Self.body(after: "func launchLoadsCodexProfile(subscription: Subscription", in: planner))
    XCTAssertTrue(loads.contains("launchesWithMessageTools("), "the launch's own steps")
    // review-cx2 item 9: a stale folder can't stall the trust check.
    XCTAssertTrue(loads.contains("let isOurs = BoundedWork.run(timeout: CodexMessageToolsProfileStore.launchTimeout) {"), loads)
    XCTAssertTrue(loads.contains("codexProfiles.state(codexHome: codexHome).isOurs"), loads)
    XCTAssertTrue(loads.contains("return isOurs ?? false"), loads)
    XCTAssertFalse(loads.contains("prepareLaunch"), "the question writes nothing")
    // review-cx2 item 4: Settings' words take B11's answer for the folder's own layers.
    let tools = String(try Self.body(after: "private func codexFileTools(settings: AutomationSettings", in: planner))
    XCTAssertTrue(tools.contains("CodexMCPServerCheck.accountCheck("), tools)
    XCTAssertTrue(tools.contains("writeGateAllows: settings.signalSupport.writeGate(provider: .codex, version: launchVersion(.codex)).isAllowed"), tools)
  }

  /// ⟲ (the reviewer's M17) The planner decides a launch's parts only through OrchestrationCore's tested
  /// `Parts.forLaunch`, handing it the CLI's real write gate (A17) and the agent's lineage (MED-6).
  func testThePlannerDecidesPartsThroughTheTestedRule() throws {
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let prepare = String(try Self.body(after: "func prepareLaunch(", in: planner))
    XCTAssertTrue(prepare.contains("AutomationLaunchArguments.Parts.forLaunch("), "the parts come from the tested rule")
    XCTAssertFalse(prepare.contains("Parts("), "no parts built by hand")
    // K1: ONE read of the CLI's version per launch — off the main thread as it is now — for its write gate and,
    // cl5a, review-cl5d LOW-4, its team hooks.
    XCTAssertTrue(prepare.contains("let version = launchVersion(provider)\n"), "the CLI's own version, read once")
    XCTAssertTrue(prepare.contains("let versionGate = writeGate(provider, version: version)\n"), "the CLI's own write gate")
    XCTAssertTrue(prepare.contains("writeGate: versionGate,"))
    XCTAssertTrue(prepare.contains("cliVersion: version,"), "the team hooks go by the version the gate read")
    XCTAssertFalse(prepare.contains("cachedVersion("), "a second read of the cache")
    XCTAssertTrue(prepare.contains("lineage: lineage, userMayDefineServer: mayDefineServer)"), "the agent's lineage")
    XCTAssertFalse(prepare.contains("consumers:"), "this build's consumers, never forced")
  }

  /// ⟲ (the reviewer's M23) A relaunch's identity comes from OrchestrationCore's tested
  /// `AgentRelaunchPlan`, fed the lineage read from the agent's journal and the agents live here (I1,
  /// MED-5); the launch then gets that decision's lineage use (MED-6).
  func testARelaunchDecidesItsIdentityFromTheJournalThroughTheTestedRule() throws {
    let launcher = try Self.launcherFiles
    let decision = String(try Self.body(after: "private func relaunchDecision(", in: launcher))
    XCTAssertTrue(
      decision.contains(
        "let lineage = await automation?.lineage(\n      of: saved.agentID, expectingHistory: AgentRelaunchPlan.expectsHistory(saved)) ?? .empty"),
      "the lineage is read from the agent's journal")
    XCTAssertTrue(decision.contains("saved: saved, lineage: lineage, liveAgents: liveAgentIDs.union(launching),"))
    XCTAssertTrue(launcher.contains("defer { launchingAgents.release(decision.identity.agent.agentID) }"))
    XCTAssertFalse(launcher.contains(".relaunchIdentity("), "no second identity rule")
    let start = String(try Self.body(after: "private func start(", in: launcher))
    XCTAssertTrue(start.contains("lineage: decision.lineage, runsThroughCodexDaemon:"), "the launch gets the decision's lineage use")
  }

  /// ⟲ CX7 (A13's "the planner not updated"): the toggle reaches the planner the moment it changes, every automation key does, and
  /// each write's every check reads the gate from there. `PaneInjector` builds its pane with a closure, not a value.
  func testTheToggleReachesThePlannerAndEveryWritesEveryCheck() throws {
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    XCTAssertTrue(hub.contains("settings.onChange(of: Set(SettingKey.automation)) { [weak self] _ in"))
    XCTAssertTrue(hub.contains("planner.update(settings: self.settings.automation)"))
    let injector = try Self.code("Sources/Orchestration/Signals/PaneInjector.swift")
    XCTAssertTrue(injector.contains("support: { [signals] in await signals.signalSupport },"))
    let signals = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertTrue(signals.contains("hub.planner.currentSettings.signalSupport"))
  }

  /// ⟲ (review-i1a MED-2) What a Relaunch would use reads the launch the pane had: the planner keeps each launch's gate,
  /// and the controller never asks the CLI installed now.
  func testTheLaunchsOwnGateIsKept() throws {
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let prepare = String(try Self.body(after: "func prepareLaunch(", in: planner))
    XCTAssertTrue(
      prepare.contains(
        "let facts = AgentLaunchFacts(\n      provider: provider, writeGate: versionGate, lineage: lineage, readsOnlyReason: readsOnlyReason,\n"
          + "      hasTeamHooks: parts.teamHooks, cliVersion: version)"),
      prepare)
    XCTAssertTrue(prepare.contains("lock.withLock { launches[agent] = facts }"))
    XCTAssertTrue(prepare.contains("messagesEnabled: settings.messagesEnabled, writeGate: versionGate,"), "one gate for both")
    let controller = try Self.code("Sources/Orchestration/Automation/AgentAutomationController.swift")
    XCTAssertFalse(controller.contains("writeGate("), "the controller never reads the installed version")
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    let relaunch = String(try Self.body(after: "func needsRelaunch(pane: UUID)", in: hub))
    XCTAssertTrue(relaunch.contains("return planner.needsRelaunch(of: agent, reported: reported)"))
    XCTAssertTrue(planner.contains("var currentSupport: SignalSupport { currentSettings.signalSupport }"))
    XCTAssertTrue(
      planner.contains(
        ".automation(codexWritesEnabled: self.codexWritesEnabled, codexLimitContinue: self.codexLimitContinue)"),
      "one place the settings become the gate")
    XCTAssertEqual(planner.components(separatedBy: "SignalSupport(").count - 1, 0, "no second construction")
  }

  /// ⟲ (review-i1a MED-6, review-anyver F1) The pane menu checks the agent before any action that writes: an agent
  /// with reads only — by its launch or by its pane's live gate, a changed contract — or none, is offered no rotation,
  /// delivery or handoff.
  func testWritingActionsCheckTheAgentsAutomationUse() throws {
    let controller = try Self.code("Sources/Orchestration/Automation/AgentAutomationController.swift")
    let availability = String(try Self.body(after: "func availability(_ action: AgentAutomationAction", in: controller))
    XCTAssertTrue(
      availability.contains(
        "if Self.writesToThePane.contains(action), let reason = hub.liveAutomationUse(of: agent).reason {"))
    XCTAssertTrue(
      controller.contains(
        "private static let writesToThePane: Set<AgentAutomationAction> = [.rotateNow, .rotateTo, .deliverNow, .handOffNow]"))
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let record = String(try Self.body(after: "func recordLaunch(", in: planner))
    XCTAssertTrue(record.contains("lock.withLock { launches[ref] = launches[ref]?.recordRefused(problem) }"), "a refused start")
  }

  /// ⟲ (review-i1a LOW-4) A Codex conversation is journaled after its generation's launch record: it
  /// waits in `PendingConversations`, every journal write of an agent runs after the one before, and a
  /// conversation that can't be written is logged, never dropped silently.
  func testAConversationIsJournaledAfterItsLaunchRecord() throws {
    let registry = try Self.code("Sources/Orchestration/Automation/AgentAutomationRegistry.swift")
    let conversation = String(try Self.body(after: "func recordConversation(", in: registry))
    XCTAssertTrue(conversation.contains("pendingConversations.add(conversation, of: agent)"))
    XCTAssertTrue(conversation.contains("let previous = lastWrites[agent.agentID]"))
    XCTAssertTrue(conversation.contains("await previous?.value"))
    let launch = String(try Self.body(after: "func recordLaunch(", in: registry))
    XCTAssertTrue(launch.contains("let previous = lastWrites[agent]"))
    XCTAssertTrue(launch.contains("await previous?.value"))
    let now = String(try Self.body(after: "private func recordLaunchNow(", in: registry))
    XCTAssertTrue(now.contains("await bindReadyConversations(of: agent)"), "waiting conversations follow the record")
    XCTAssertTrue(now.contains("pendingConversations.drop(agent)"), "a refused journal says which were dropped")
    let bind = String(try Self.body(after: "private func bindReadyConversations(", in: registry))
    XCTAssertTrue(bind.contains("pendingConversations.takeReady(for: agent, in: lineage)"))
    XCTAssertTrue(bind.contains("Self.log.error("), "a failed write is logged")
  }

  /// ⟲ (review-i1a MED-1, the reviewer's M24) The hub never reads the disk on the main actor: its init
  /// only starts the gate, and every data-folder check — the recent projects at launch, each project
  /// opened later — runs OrchestrationCore's tested `AutomationDataFolder.problem` on a thread of its own.
  func testTheHubChecksTheDataFolderOffTheMainThreadThroughTheTestedRule() throws {
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    for disk in ["checkOutside(", "isExecutableFile(", "previousDescriptors()\n", "try? launcher"] {
      XCTAssertFalse(hub.contains(disk), "the hub reads the disk itself: \(disk)")
    }
    let initBody = String(try Self.body(after: "  init(\n    settings: SettingsStore", in: hub))
    XCTAssertTrue(initBody.contains("launchCheck = layout == nil ? nil : planner.beginDataFolderCheck()"))
    let start = Self.statements(try Self.body(after: "func start()", in: hub))
    XCTAssertTrue(start.contains("if let launchCheck { checkDataFolder(launchCheck, projectRoots: projectRoots) }"))
    XCTAssertTrue(start.contains("readRotationOptOuts()"))
    let opened = String(try Self.body(after: "func projectOpened(", in: hub))
    XCTAssertTrue(opened.contains("checkDataFolder(planner.beginDataFolderCheck(), projectRoots: [folder])"))
    let check = String(try Self.body(after: "private func checkDataFolder(", in: hub))
    XCTAssertTrue(check.contains("await OwnThread.run {"))
    XCTAssertTrue(
      check.contains("AutomationDataFolder.problem(layout: layout, projectRoots: projectRoots, helperPath: helperPath)"))
    XCTAssertTrue(check.contains("planner.finishDataFolderCheck(check, problem: problem)"))
  }

  /// ⟲ (hyg9 note 2) A pane gone for good takes its turn record: the hub hears the board's departure
  /// from `start`, as the limit watch does, so the turn ledger keeps nothing for a gone pane. The hub owns
  /// the board, so the observer is never removed (`stop` stays the signals' stop alone).
  func testAPaneGoneForGoodLeavesNoTurnRecord() throws {
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    let start = Self.statements(try Self.body(after: "func start()", in: hub))
    XCTAssertTrue(
      start.contains("_ = board.addDepartureObserver { [weak self] pane in self?.turnOrigins.forget(pane: pane) }"))
  }

  /// ⟲ (review-i1a LOW-5) The opt-outs fail closed and follow the save: read off the main thread through
  /// `RotationOptOuts`; changed in memory only after the save worked; carried to the new agent a
  /// relaunch makes.
  func testRotationOptOutsFailClosedAndFollowTheSave() throws {
    let hub = try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift")
    let read = String(try Self.body(after: "private func readRotationOptOuts()", in: hub))
    XCTAssertTrue(read.contains("await OwnThread.run { RotationOptOuts.reading { try launcher.previousDescriptors() } }"))
    let set = Self.statements(try Self.body(after: "func setRotationOptOut(", in: hub))
    let save = try XCTUnwrap(set.firstIndex(of: "try launcher.setRotationOptOut(optOut, agent: agent)"))
    let keep = try XCTUnwrap(set.firstIndex(of: "planner.rotationOptOutSaved(optOut, agent: agent)"))
    XCTAssertEqual(keep, save + 1, "kept only after the save worked")
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    XCTAssertTrue(planner.contains("private var optOuts = RotationOptOuts.notReadYet"))
    let launcher = try Self.launcherFiles
    XCTAssertTrue(launcher.contains("automation?.relaunched(saved.agentID, asNewAgent: agent.agentID)"))
    XCTAssertFalse(launcher.contains("couldn't save Don't Rotate This Session"), "the launcher never swallows the failure")
  }

  /// ⟲ (review-i1a LOW-2, review-f2 B9) The user's status line is read on a thread of its own, through
  /// the launch-lookup cache — never on the caller's thread, and never waited for on the main thread;
  /// when it isn't read yet, the launch passes no status line of its own.
  func testTheUserStatusLineIsLookedUpBoundedAndNeverReplaced() throws {
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let look = String(try Self.body(after: "private func userStatusLine(", in: planner))
    XCTAssertTrue(
      look.contains(
        "return lookups.claudeStatusLine(account: account, launchDirectory: launchDirectory, waitingUpTo: wait)"))
    // The wait is the launch kind's (`LaunchLookupWait`), and never a wait on the main thread (review-kickoff LOW-3).
    let prepare = String(try Self.body(after: "func prepareLaunch(", in: planner))
    XCTAssertTrue(prepare.contains("let wait = Thread.isMainThread ? nil : lookupWait.seconds"))
    XCTAssertTrue(
      prepare.contains("parts.statusLine ? userStatusLine(subscription: subscription, launchDirectory: launchDirectory, waitingUpTo: wait) : .none"))
    // Every read goes through the cache (`AgentLaunchLookups`, tested in OrchestrationCore).
    XCTAssertFalse(planner.contains("ClaudeStatusLineResolver.resolve("), "a read outside the cache")
    XCTAssertTrue(
      planner.contains(
        "lookups = AgentLaunchLookups.reading(\n"
          + "      helperPath: helperPath, defaultClaudeAccount: toolchain.claudeDefaultConfigDir,\n"
          + "      codexLayerSkip: toolchain.codexLayerSkip)"))
    XCTAssertTrue(prepare.contains("if statusLine == .unknown { parts.statusLine = false }"))
  }

  /// ⟲ Quitting stops the automation (the bridge listener closes before its claim goes); launching
  /// starts it with the other background services.
  func testQuitStopsTheAutomationAndLaunchStartsIt() throws {
    let terminate = try Self.body(after: "func applicationWillTerminate(", in: Self.code("Sources/AppDelegate.swift"))
    XCTAssertTrue(Self.statements(terminate).contains("Self.appModel?.automation?.stop()"))
    let controller = try Self.code("Sources/Orchestration/Automation/AgentAutomationController.swift")
    XCTAssertEqual(Self.statements(try Self.body(after: "func stop()", in: controller)).last, "hub.stop()", "the hub stops last")
    let model = try Self.code("Sources/AppModel.swift")
    let background = try Self.body(after: "if startsBackgroundServices {", in: model)
    XCTAssertTrue(Self.statements(background).contains { $0.hasPrefix("automation?.start()") })
  }

  /// ⟲ AppModel builds the controller only; the services (F2–F5) get their fixed dependencies inside it,
  /// so an F-lane never edits AppModel (A18c).
  func testAppModelNamesNoAutomationService() throws {
    let model = try Self.code("Sources/AppModel.swift")
    for service in ["MessagingService", "RotationService", "LimitWatchService", "FailoverService"] {
      XCTAssertFalse(model.contains(service), "AppModel names \(service)")
    }
    XCTAssertTrue(model.contains("AgentAutomationController.init(hub:)"))
  }

  // MARK: PF11 and A18d

  /// ⟲ (review-i1a MED-7) Only a rotation turn's END is skipped: the monitor hands the policy the quiet
  /// turn ends — never counts those panes as seen — and forgets each origin once its end was skipped.
  func testTheWaitingAlertMonitorSkipsOnlyARotationTurnsEnd() throws {
    let monitor = try Self.code("Sources/Sessions/WaitingAlertMonitor.swift")
    let poll = String(try Self.body(after: "private func poll()", in: monitor))
    XCTAssertFalse(poll.contains(".union("), "an automation turn's pane is never counted as seen")
    XCTAssertTrue(poll.contains("quietTurnEnds: automationTurns?.quietTurnEnds ?? [], nowNanos: now)"))
    XCTAssertTrue(poll.contains("for id in update.quietedTurnEnds {\n      automationTurns?.turnEndQuieted(pane: id)"))
    let model = try Self.code("Sources/AppModel.swift")
    XCTAssertTrue(model.contains("automationTurns: automationHub?.turnOrigins)"))
  }

  /// ⟲ The offline status line is gone: the bridge names none of the engines' old configuration (A18d).
  func testTheBridgeNoLongerBuildsTheOfflineStatusLine() throws {
    let bridge = try Self.code("Sources/Orchestration/OrchestrationBridgeService.swift")
    for name in ["RotationTrigger", "SessionAddress", "AllocationPolicy", "offline"] {
      XCTAssertFalse(bridge.contains(name), "the bridge still names \(name)")
    }
  }
}
