import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import OSLog
import SessionAllocation
import SettingsCore

/// `AgentAutomationLaunching` for the real app: gathers the facts of one launch — the data folder, the
/// helper inside the app, Settings ▸ Automation, the CLI's write gate (A17), the user's own status line —
/// into `AutomationLaunchArguments` (core-three §3.6). Thread-safe: a relaunch starts off the main
/// thread, so the settings come from a snapshot the hub keeps current, and the CLI facts from
/// `AgentCLIChecks`: the version off the main thread as it is now (`launchVersion`, K1), else from the
/// cache (a miss is "no": writes off, no Codex notice keys — never a wait on the main thread).
final class AgentAutomationLaunchPlanner: AgentAutomationLaunching, @unchecked Sendable {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")

  /// The data folder's layout; nil when its path can't be used. Automation uses it only while
  /// `currentOffReason` is nil: its checks run after launch (`AutomationStartGate`).
  let layout: AgentDataLayout?
  let registry: AgentAutomationRegistry?
  let helperPath: String
  let cliChecks: AgentCLIChecks
  /// Corc's one file in each Codex folder, and Settings' way to it (CX2); nil with no usable data folder.
  let codexProfiles: CodexMessageToolsProfileStore?
  private let toolchain: AgentToolchain
  private let launchEnvironment: ProcessLaunchEnvironment
  private let lock = NSLock()
  private var settings: AutomationSettings
  /// Why new launches get no automation right now: a data-folder check still running or failed (MED-1).
  private var startGate: AutomationStartGate
  /// "Don't Rotate This Session", read from the saved sessions after launch (LOW-5).
  private var optOuts = RotationOptOuts.notReadYet
  /// Each automation launch's facts, by the agent and generation its pane runs (MED-2, MED-6).
  private var launches: [AgentRef: AgentLaunchFacts] = [:]
  /// Launches whose message tools fall short, and why: a Claude launch's are not pre-approved (MED-4), a
  /// Codex launch got none (B11) — the user's setup already has an MCP server named `commandos`, or
  /// Corc couldn't check. The Agents sheet says which (review-f6 B5).
  private var toolNotes: [AgentRef: MessageToolsNote] = [:]
  /// Claude launches whose user settings turn hooks off, with the pane's words (V1h delta 4).
  private var hooksNotes: [AgentRef: String] = [:]
  /// The rotation's relaunch rollback (`RotationService`, review-i1c N-E); nil until it is installed.
  private var relaunchRollback: (@Sendable (AgentRef) async -> Void)?
  /// The limit watch's look at a resumed pane (`LimitWatchService`, #86 I8); nil until it is installed.
  private var resumeWatch: (@Sendable (UUID) -> Void)?
  /// The MED-4 checks (Claude's, and Codex's B11) and the user's status line, per account and launch
  /// folder, read off the main thread (review-f2 B9); an answer older than 30 s is unknown (N1).
  private let lookups: AgentLaunchLookups

  init(
    layout: AgentDataLayout?, helperPath: String, toolchain: AgentToolchain, launchEnvironment: ProcessLaunchEnvironment,
    settings: AutomationSettings, cliChecks: AgentCLIChecks = AgentCLIChecks(), startProblem: String?
  ) {
    self.layout = layout
    self.registry = layout.map(AgentAutomationRegistry.init(layout:))
    self.codexProfiles = layout.map { CodexMessageToolsProfileStore(recordFile: $0.codexProfileRecordFile) }
    self.helperPath = helperPath
    self.toolchain = toolchain
    self.launchEnvironment = launchEnvironment
    self.settings = settings
    self.cliChecks = cliChecks
    self.startGate = AutomationStartGate(problem: startProblem)
    lookups = AgentLaunchLookups.reading(
      helperPath: helperPath, defaultClaudeAccount: toolchain.claudeDefaultConfigDir,
      codexLayerSkip: toolchain.codexLayerSkip)
  }

  // MARK: State the hub keeps current

  func update(settings: AutomationSettings) {
    lock.withLock { self.settings = settings }
  }

  /// A data-folder check starts: new launches get no automation until every one has passed (MED-1).
  func beginDataFolderCheck() -> AutomationStartGate.Check {
    lock.withLock { startGate.beginCheck() }
  }

  func finishDataFolderCheck(_ check: AutomationStartGate.Check, problem: String?) {
    lock.withLock { startGate.finish(check, problem: problem) }
  }

  func load(_ optOuts: RotationOptOuts) {
    lock.withLock { self.optOuts = optOuts }
  }

  /// After a save of "Don't Rotate This Session" worked — never before (LOW-5).
  func rotationOptOutSaved(_ optOut: Bool, agent: AgentID) {
    lock.withLock { optOuts = optOuts.setting(optOut, agent: agent) }
  }

  /// History's resumed agent, for this run whether or not its save works (review-hres L13).
  func holdRotationOptOut(agent: AgentID) {
    lock.withLock { optOuts = optOuts.setting(true, agent: agent) }
  }

  func isRotationOptedOut(_ agent: AgentID) -> Bool {
    lock.withLock { optOuts.contains(agent) }
  }

  var currentOffReason: String? { lock.withLock { startGate.offReason } }
  var currentSettings: AutomationSettings { lock.withLock { settings } }

  /// Starts the CLI checks in the background, so a launch soon after finds them ready.
  func warmChecks() {
    _ = cachedVersion(.claude)
    _ = cachedVersion(.codex)
    for (_, codexHome) in toolchain.codexHomeByWorkspace {
      _ = codexNoticesParse(codexHome: codexHome)
    }
  }

  // MARK: AgentAutomationLaunching

  func prepareLaunch(
    agent: AgentRef, subscription: Subscription, launchDirectory: String, kickoff: String?, lineage: AgentLineageUse,
    runsThroughCodexDaemon: Bool, lookupWait: LaunchLookupWait
  ) -> AutomationLaunchArguments? {
    let (settings, offReason) = lock.withLock { (self.settings, startGate.offReason) }
    // The launch's kind decides how long a lookup may take; the main thread never waits on a file (review-f2 B9).
    let wait = Thread.isMainThread ? nil : lookupWait.seconds
    guard offReason == nil, let layout else { return nil }
    do {
      try layout.makeAgentFolders(agent.agentID)
    } catch {
      Self.log.error("no automation for \(agent.description, privacy: .public): \(String(describing: error), privacy: .public)")
      return nil
    }
    let provider = subscription.provider
    // One read of the version for the whole launch: its write gate and its team hooks (K1).
    let version = launchVersion(provider)
    let versionGate = writeGate(provider, version: version)
    // Codex's config is read only when its server could run: Codex writes on (A20) for this version.
    let readsServerCheck = settings.messagesEnabled && (provider == .claude || versionGate.isAllowed)
    let serverCheck =
      readsServerCheck ? userServerCheck(subscription: subscription, launchDirectory: launchDirectory, waitingUpTo: wait) : .none
    let mayDefineServer = serverCheck.mayDefineServer
    if provider == .codex, mayDefineServer {
      let why = serverCheck == .defined ? "the user's Codex config has one" : "Corc couldn't check the user's Codex config"
      Self.log.notice("no commandos MCP server for \(agent.description, privacy: .public): \(why, privacy: .public) (B11)")
    }
    var parts = AutomationLaunchArguments.Parts.forLaunch(
      provider: provider, usesClaudeStatusLine: settings.usesClaudeStatusLine,
      messagesEnabled: settings.messagesEnabled, writeGate: versionGate, cliVersion: version,
      codexNoticesParse: provider == .codex
        && toolchain.codexHomeByWorkspace[subscription.workspace].map(codexNoticesParse(codexHome:)) == true,
      lineage: lineage, userMayDefineServer: mayDefineServer)
    // A Codex launch through Codex's background server is reads only (C0b delta 11, review-cxw S5).
    var readsOnlyReason: String?
    if provider == .codex {
      let routed = CodexDaemonRoute.parts(parts, withoutDaemon: !runsThroughCodexDaemon)
      parts = routed.parts
      readsOnlyReason = routed.readsOnlyReason
    }
    if let readsOnlyReason {
      Self.log.notice("reads only: \(agent.description, privacy: .public): \(readsOnlyReason, privacy: .public)")
    }
    // Corc's file, for a launch that got the tools: after the route, so the final parts decide (CX2).
    if provider == .codex { parts = preparingCodexProfile(parts, subscription: subscription) }
    // Every launch without our server, though it could be written to, holds its messages (review-cx D1).
    let note = MessageToolsNote.forLaunch(
      provider: provider, messagesEnabled: settings.messagesEnabled, serverCheck: serverCheck, parts: parts,
      throughCodexDaemon: readsOnlyReason != nil)
    lock.withLock { toolNotes[agent] = note }
    let facts = AgentLaunchFacts(
      provider: provider, writeGate: versionGate, lineage: lineage, readsOnlyReason: readsOnlyReason,
      hasTeamHooks: parts.teamHooks, cliVersion: version)
    lock.withLock { launches[agent] = facts }
    // His hooks setting is respected, never overridden (Q77): the pane says when it turns ours off.
    let hooksNote =
      parts.hooks ? claudeHooks(subscription: subscription, launchDirectory: launchDirectory, waitingUpTo: wait).note : nil
    lock.withLock { hooksNotes[agent] = hooksNote }
    // His status line is chained, never replaced: when his settings can't be read in time, none of ours.
    let statusLine =
      parts.statusLine ? userStatusLine(subscription: subscription, launchDirectory: launchDirectory, waitingUpTo: wait) : .none
    if statusLine == .unknown { parts.statusLine = false }
    return AutomationLaunchArguments(
      agent: agent, helperPath: helperPath, dataRoot: layout.dataFolder.path,
      socketPath: layout.bridgeSocketPath().path, parts: parts, userStatusLine: statusLine.statusLine, kickoff: kickoff,
      handoffsFolder: layout.handoffsFolder(agent.agentID).path)
  }

  /// Whether a launch would get Corc's message tools now, by `prepareLaunch`'s own steps — the
  /// server check, the parts, the Codex daemon route — with nothing made or kept (review-cx D2). A
  /// rotation asks it before its successor's kickoff names any message.
  func launchesWithMessageTools(subscription: Subscription, launchDirectory: String, runsThroughCodexDaemon: Bool) -> Bool {
    let (settings, offReason) = lock.withLock { (self.settings, startGate.offReason) }
    guard offReason == nil, layout != nil else { return false }
    let provider = subscription.provider
    // Read as the successor's launch reads it, off the main thread: a version, never a miss (K1).
    let version = launchVersion(provider)
    let versionGate = writeGate(provider, version: version)
    let readsServerCheck = settings.messagesEnabled && (provider == .claude || versionGate.isAllowed)
    // As long as the successor's own launch may wait (`startStaged`: `.briefly`), so both read one answer.
    let serverCheck = readsServerCheck
      ? userServerCheck(
        subscription: subscription, launchDirectory: launchDirectory,
        waitingUpTo: Thread.isMainThread ? nil : LaunchLookupWait.briefly.seconds)
      : .none
    // The notices and the status line don't change the tools; a successor's lineage is a loaded one.
    let parts = AutomationLaunchArguments.Parts.forLaunch(
      provider: provider, usesClaudeStatusLine: settings.usesClaudeStatusLine,
      messagesEnabled: settings.messagesEnabled, writeGate: versionGate, cliVersion: version,
      codexNoticesParse: false, lineage: .usable, userMayDefineServer: serverCheck.mayDefineServer)
    let routed = provider == .codex ? CodexDaemonRoute.parts(parts, withoutDaemon: !runsThroughCodexDaemon).parts : parts
    return routed.mcpServer
  }

  /// Whether a Codex launch would load Corc's file now, by `prepareLaunch`'s own steps, with nothing made: the trust
  /// check of a fresh session asks, because Codex saved a trust answer in that file (CX2, the lane's D3). A state other
  /// than `ours`, the main thread, no account, or a folder that doesn't answer in time: no. Off the main thread.
  func launchLoadsCodexProfile(subscription: Subscription, launchDirectory: String, runsThroughCodexDaemon: Bool) -> Bool {
    guard subscription.provider == .codex, !Thread.isMainThread, let codexProfiles,
      let codexHome = toolchain.codexHomeByWorkspace[subscription.workspace],
      launchesWithMessageTools(
        subscription: subscription, launchDirectory: launchDirectory, runsThroughCodexDaemon: runsThroughCodexDaemon)
    else { return false }
    let isOurs = BoundedWork.run(timeout: CodexMessageToolsProfileStore.launchTimeout) {
      codexProfiles.state(codexHome: codexHome).isOurs
    }
    if isOurs == nil { Self.log.notice("Corc's Codex file: no answer in time for the trust check") }
    return isOurs ?? false
  }

  /// Settings ▸ Automation's rows for Corc's file, one per Codex folder, each read within a bound. Off the main thread.
  func codexFileRows(settings: AutomationSettings) -> [CodexFileRow] {
    guard let codexProfiles else { return [] }
    let timeout = CodexMessageToolsProfileStore.launchTimeout
    return toolchain.codexHomeByWorkspace.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { workspace, codexHome in
      let state = BoundedWork.run(timeout: timeout) { codexProfiles.state(codexHome: codexHome) }
      let setAside = BoundedWork.run(timeout: timeout) { codexProfiles.setAsideFiles(codexHome: codexHome) }
      return CodexFileRow(
        state: state ?? .unwritable("Corc can't reach this folder right now."), codexHome: codexHome,
        accountName: workspace.displayName, codexWritesEnabled: settings.codexWritesEnabled,
        testHome: toolchain.codexTestHome, tools: codexFileTools(settings: settings, codexHome: codexHome),
        setAsideFiles: setAside ?? [])
    }
  }

  /// What a launch does with the tools now, as far as the folder's own layers can say: a project of the user's can still
  /// define a server of its own, and Agents ▸ Messages says so for that launch.
  private func codexFileTools(settings: AutomationSettings, codexHome: String) -> CodexFileTools {
    CodexFileTools.of(
      codexWritesEnabled: settings.codexWritesEnabled, messagesEnabled: settings.messagesEnabled,
      writeGateAllows: settings.signalSupport.writeGate(provider: .codex, version: launchVersion(.codex)).isAllowed
    ) {
      let finding = BoundedWork.run(timeout: CodexMessageToolsProfileStore.launchTimeout) {
        CodexMCPServerCheck.accountCheck(
          serverName: BridgeTool.serverName, codexHome: codexHome, read: CodexMCPServerCheck.readFile,
          hasManagedPreferences: CodexMCPServerCheck.hasManagedPreferences)
      }
      return finding.map(UserServerCheck.init) ?? .unchecked
    }
  }

  /// Nothing is read or made in a data folder automation may not use (one inside a project).
  func lineage(of agent: AgentID, expectingHistory: Bool) async -> LineageLoad {
    guard currentOffReason == nil, let registry else {
      return .unusable(.other(currentOffReason ?? "Automation is off."))
    }
    return await registry.lineage(of: agent, expectingHistory: expectingHistory)
  }

  func recordLaunch(
    _ start: GenerationStart, of agent: AgentID, process: AgentProcessIdentity?, expectingHistory: Bool
  ) async -> LineageLoad {
    guard let registry else { return .unusable(.other("Automation has no data folder.")) }
    let load = await registry.recordLaunch(start, of: agent, process: process, expectingHistory: expectingHistory)
    if case .unusable(let problem) = load {
      // The journal refused the start: this pane has reads only from now on (A23, MED-6).
      let ref = AgentRef(agentID: agent, generation: start.generation)
      lock.withLock { launches[ref] = launches[ref]?.recordRefused(problem) }
    }
    return load
  }

  /// What automation may do for the pane that runs `agent` (MED-6); `livePause`: its pane's live write pause, for the
  /// routes that end or move its session (`AgentAutomationHub.liveAutomationUse`).
  func automationUse(of agent: AgentRef, livePause: WritePause? = nil, hasConversation: Bool) -> AgentAutomationUse {
    let (facts, offReason) = lock.withLock { (launches[agent], startGate.offReason) }
    return AgentAutomationUse.of(launch: facts, offReason: offReason, livePause: livePause, hasConversation: hasConversation)
  }

  /// Whether `agent`'s launch registered the team's hooks: the pane's signals take it as a fact (review-anyver LOW-2).
  func launchHasTeamHooks(_ agent: AgentRef) -> Bool {
    lock.withLock { launches[agent]?.hasTeamHooks ?? false }
  }

  /// The CLI version `agent`'s pane starts its signals from (review-kickoff MUST-1): the one its launch's gate read —
  /// nil when it read none, fail closed — never the cache read again at watch time, which a Claude that rewrote itself
  /// since would answer "unknown" for the pane's life. A pane launched without automation facts: the cache.
  func launchedVersion(of agent: AgentRef, provider: Provider) -> String? {
    if let facts = lock.withLock({ launches[agent] }) { return facts.cliVersion }
    return cachedVersion(provider)
  }

  /// The launch of the pane that runs `agent` left its writes out, and the version its own generation reports
  /// (`reported`) takes them now (`VersionRelaunch`).
  func needsRelaunch(of agent: AgentRef, reported: ReportedCLIVersion?) -> Bool {
    VersionRelaunch.isNeeded(launch: lock.withLock { launches[agent] }, reported: reported, support: currentSupport)
  }

  func relaunched(_ old: AgentID, asNewAgent new: AgentID) {
    lock.withLock { optOuts = optOuts.carrying(from: old, to: new) }
  }

  /// Set once by `RotationService` at init, before any launch.
  func installRelaunchRollback(_ rollback: @escaping @Sendable (AgentRef) async -> Void) {
    lock.withLock { relaunchRollback = rollback }
  }

  func relaunching(_ agent: AgentRef) async {
    let rollback = lock.withLock { relaunchRollback }
    await rollback?(agent)
  }

  /// Set by `LimitWatchService` when it starts (#86 I8).
  func installResumeWatch(_ watch: @escaping @Sendable (UUID) -> Void) {
    lock.withLock { resumeWatch = watch }
  }

  func resumedPaneStarted(_ pane: UUID) {
    let watch = lock.withLock { resumeWatch }
    watch?(pane)
  }

  /// Only for a pane that launched with automation: its launch record comes (or came) first, and the
  /// registry binds the conversation after it (LOW-4). Any other is said, never dropped silently.
  func recordConversation(_ conversation: ConversationID, of agent: AgentRef) {
    let launched = lock.withLock { launches[agent] != nil }
    guard launched, let registry else {
      Self.log.info("conversation of \(agent.description, privacy: .public) not recorded: its pane has no automation")
      return
    }
    Task.detached(priority: .utility) { await registry.recordConversation(conversation, of: agent) }
  }

  // MARK: Facts

  /// Writes (typing, the kickoff, the MCP server) on every version Corc can read (A17, Chase's 2026-10-23 ruling, H1);
  /// for Codex only once Codex writes are on (A20).
  func writeGate(_ provider: Provider, version: String?) -> WriteGate {
    currentSupport.writeGate(provider: provider, version: version)
  }

  /// The write gate from Settings ▸ Automation now.
  var currentSupport: SignalSupport { currentSettings.signalSupport }

  /// The CLI's `--version` line one launch decision reads (K1): off the main thread as it is now — the cache while
  /// the binary is the one checked, else a check of milliseconds run here, bounded (`AgentCLIChecks.timeout`) — so a
  /// Claude that rewrote itself, at the same version too, never reads as "unknown": no pane launches without writes,
  /// message tools or team hooks for that, and a rotation's kickoff and its launch read the same version. On the
  /// main thread only the cache, as for the lookups. A check that fails or times out: nil. A Debug run's Codex test
  /// home reaches the check too (`versionCheckEnvironment`, CX0).
  func launchVersion(_ provider: Provider) -> String? {
    let path = provider == .claude ? toolchain.claudeExecutablePath : toolchain.codexExecutablePath
    guard !path.isEmpty else { return nil }
    return cliChecks.launchVersion(executablePath: path, mayWait: !Thread.isMainThread) { [launchEnvironment, toolchain] in
      toolchain.versionCheckEnvironment(provider, launchEnvironment.baseEnvironment)
    }
  }

  /// The CLI's `--version` line from the cache; nil starts a check in the background.
  func cachedVersion(_ provider: Provider) -> String? {
    let path = provider == .claude ? toolchain.claudeExecutablePath : toolchain.codexExecutablePath
    guard !path.isEmpty else { return nil }
    return cliChecks.cachedVersion(executablePath: path) { [launchEnvironment, toolchain] in
      toolchain.versionCheckEnvironment(provider, launchEnvironment.baseEnvironment)
    }
  }

  private func codexNoticesParse(codexHome: String) -> Bool {
    let path = toolchain.codexExecutablePath
    guard !path.isEmpty else { return false }
    let variable = toolchain.codexHomeEnvironmentVariable
    return cliChecks.cachedCodexNoticesParse(executablePath: path, codexHome: codexHome) { [launchEnvironment] in
      launchEnvironment.baseEnvironment.merging([variable: codexHome]) { _, home in home }
    }
  }

  /// This launch's parts with Corc's file settled (`CodexMessageToolsProfileStore.prepareLaunch`, its one gate). The disk
  /// work never runs on the main thread and is bounded on any other: a launch that can't wait uses today's `-c` form.
  private func preparingCodexProfile(
    _ parts: AutomationLaunchArguments.Parts, subscription: Subscription
  ) -> AutomationLaunchArguments.Parts {
    guard !Thread.isMainThread, let codexProfiles else { return parts }
    let codexHome = toolchain.codexHomeByWorkspace[subscription.workspace]
    let prepared = BoundedWork.run(timeout: CodexMessageToolsProfileStore.launchTimeout) {
      codexProfiles.prepareLaunch(parts, codexHome: codexHome)
    }
    if prepared == nil, parts.mcpServer, let codexHome {
      Self.log.error("Corc's Codex file: no answer in time, so this launch uses the -c form")
      codexProfiles.noteLaunchTimeout(codexHome: codexHome)
    }
    return prepared ?? parts
  }

  /// Why launch `agent`'s message tools fall short (MED-4, B11, B5); nil when they don't.
  func messageToolsNote(_ agent: AgentRef) -> MessageToolsNote? {
    lock.withLock { toolNotes[agent] }
  }

  /// The pane's words when the user's Claude settings turned launch `agent`'s hooks off (V1h delta 4).
  func hooksOffNote(_ agent: AgentRef) -> String? {
    lock.withLock { hooksNotes[agent] }
  }

  /// Reads both launch lookups ahead for `launchDirectories` on every Claude account (review-f2 B9): the
  /// app started, a project opened, a launch form shows (and every 10 s while it does), an Own copy was
  /// just made.
  func warmLaunchLookups(launchDirectories: [String]) {
    let accounts = Array(toolchain.claudeConfigDirByWorkspace.values) + (toolchain.claudeDefaultConfigDir.map { [$0] } ?? [])
    let settings = currentSettings
    let codexHomes = settings.messagesEnabled && settings.codexWritesEnabled ? Array(toolchain.codexHomeByWorkspace.values) : []
    lookups.warm(claudeAccounts: accounts, codexHomes: codexHomes, launchDirectories: launchDirectories)
  }

  /// The account's config folder for `subscription`'s Claude launches (`~/.claude` for the default one).
  private func claudeAccount(_ subscription: Subscription) -> String? {
    toolchain.claudeConfigDirByWorkspace[subscription.workspace] ?? toolchain.claudeDefaultConfigDir
  }

  /// Whether the user's own setup defines an MCP server named `commandos` for this launch: Claude's
  /// (MED-4) or Codex's config (review-f2 B11). An answer not read yet or older than 30 s is `unchecked`
  /// (N1), which fails closed like a found one.
  private func userServerCheck(
    subscription: Subscription, launchDirectory: String, waitingUpTo wait: TimeInterval?
  ) -> UserServerCheck {
    switch subscription.provider {
    case .claude:
      guard let account = claudeAccount(subscription) else { return .unchecked }
      return lookups.claudeServer(account: account, launchDirectory: launchDirectory, waitingUpTo: wait)
    case .codex:
      guard let codexHome = toolchain.codexHomeByWorkspace[subscription.workspace] else { return .unchecked }
      return lookups.codexServer(codexHome: codexHome, launchDirectory: launchDirectory, waitingUpTo: wait)
    }
  }

  /// Whether the user's Claude settings turn this launch's hooks off (V1h delta 4), from the launch
  /// lookups' cache as his status line is; not known in time is `unknown`: the pane then says nothing.
  private func claudeHooks(
    subscription: Subscription, launchDirectory: String, waitingUpTo wait: TimeInterval?
  ) -> ClaudeHooksCheck {
    guard subscription.provider == .claude, let account = claudeAccount(subscription) else { return .unknown }
    return lookups.claudeHooks(account: account, launchDirectory: launchDirectory, waitingUpTo: wait)
  }

  /// The user's effective status line for this launch, read-only (§3.3 #2), from the launch lookups'
  /// cache: the user's settings files may sit on a stale network mount (LOW-2, review-f2 B9). Not read
  /// yet (or read over 30 s ago, N1) with no wait (`wait` nil: a New Session's `LaunchLookupWait.never`, or the
  /// main thread) → Corc's status line with no chained command (the meter and rotation run on it); a
  /// bounded read that ran out of time → none of ours (`Lookup.withoutAnswer`).
  private func userStatusLine(
    subscription: Subscription, launchDirectory: String, waitingUpTo wait: TimeInterval?
  ) -> ClaudeStatusLineResolver.Lookup {
    guard let account = claudeAccount(subscription) else { return .none }
    return lookups.claudeStatusLine(account: account, launchDirectory: launchDirectory, waitingUpTo: wait)
  }
}

extension AutomationSettings {
  /// The write gate these settings give (A17, A20): `SignalSupport.automation`, the one place it is built — the planner
  /// and the signals service both read it. `self.` so no local of the same name can stand in for the settings
  /// (review-hard SHOULD-2).
  var signalSupport: SignalSupport {
    .automation(codexWritesEnabled: self.codexWritesEnabled, codexLimitContinue: self.codexLimitContinue)
  }
}
