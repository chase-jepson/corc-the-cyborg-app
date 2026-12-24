import CommandOSShell
import Foundation
import Observation
import OSLog
import OrchestrationCore
import PlaybookCore
import PlaybookRunner
import SessionAllocation
import SettingsCore
import UsageCore
import WorktreeCore

/// Playbooks in a normal launch (plan §3.12; lane PB3 owns this body, O1: bodies only): thin glue over
/// `PlaybookEngine` (PlaybookRunner/Service, where the rules live and are tested). It builds the
/// engine from the app's real parts — the login environment, this Mac's accounts, live usage, the
/// data folder — maps the engine's snapshot to the seam's types, and runs the scheduler's clock
/// (`PlaybookScheduler`). Nothing runs before `startAfterLaunch`; a snapshot run never builds this.
@MainActor
@Observable
final class PlaybookService: PlaybooksProviding {
  /// Every run's child environment is built from this (plan §3.4).
  private let launchEnvironment: ProcessLaunchEnvironment
  /// The spend guard's usage facts (§3.8, §3.9).
  private let usage: UsageStore
  /// The projects whose playbooks the library scan reads (§3.10), read when a scan starts.
  private let recentProjects: @MainActor () -> [ProjectContext]

  /// The engine's last snapshot in the seam's types.
  private var published = PlaybookLibrary.empty
  private(set) var runToReveal: PlaybookRunRef?
  /// The built-in names until the first `rescan()` reads the Codex accounts' model lists.
  private(set) var knownModels = PlaybookKnownModels.builtIn

  /// `published`, with usage on or off as it is now: Turn On's usage warning follows the toggle at
  /// once, not at the next tick.
  var library: PlaybookLibrary {
    let isUsageOn = usage.isEnabled
    guard published.isUsageOn != isUsageOn else { return published }
    return PlaybookLibrary(
      projects: published.projects, isPauseAll: published.isPauseAll, isSchedulerElsewhere: published.isSchedulerElsewhere,
      isUsageOn: isUsageOn, unreadableState: published.unreadableState, hasUnread: published.hasUnread,
      hasUnreadRun: published.hasUnreadRun, toolbarRun: published.toolbarRun, lastScanned: published.lastScanned)
  }

  @ObservationIgnored private let engine: PlaybookEngine
  @ObservationIgnored private var scheduler: PlaybookScheduler?

  init(
    launchEnvironment: ProcessLaunchEnvironment, usage: UsageStore,
    recentProjects: @escaping @MainActor () -> [ProjectContext]
  ) {
    self.launchEnvironment = launchEnvironment
    self.usage = usage
    self.recentProjects = recentProjects
    engine = Self.makeEngine(launchEnvironment: launchEnvironment, usage: usage, recentProjects: recentProjects)
    engine.onChange = { [weak self] in self?.publish() }
    engine.onNotice = { PlaybookNotifier.post($0) }
    engine.onNote = { Self.log.notice("\($0, privacy: .public)") }
  }

  private static let log = Logger(subsystem: "dev.commandos.app", category: "playbooks")

  /// The real parts: one copy adapter and one login environment for every run, this Mac's accounts
  /// (`AgentToolchain.accounts`, never a fixed four), the wall-clock zone as it is now (it follows a
  /// time-zone change).
  private static func makeEngine(
    launchEnvironment: ProcessLaunchEnvironment, usage: UsageStore,
    recentProjects: @escaping @MainActor () -> [ProjectContext]
  ) -> PlaybookEngine {
    let toolchain = AgentToolchainConfiguration.current
    let accounts = toolchain.accounts
    let copies = GitPlaybookCopies(launchEnvironment: launchEnvironment)
    let timeZone = TimeZone.autoupdatingCurrent
    let dependencies = PlaybookEngineDependencies(
      folder: PlaybookDataFolder(dataFolder: CommandOSDataFolder.url),
      scanner: PlaybookLibraryScanner(launchEnvironment: launchEnvironment), copies: copies,
      usage: PlaybookUsage(store: usage), accounts: accounts.map(\.subscription),
      makeSteps: { request, lock, decide in
        LivePlaybookRunSteps(
          environment: PlaybookRunEnvironment(
            lock: lock, copies: copies, launchEnvironment: launchEnvironment, accounts: accounts,
            defaultClaudeConfigHome: toolchain.claudeDefaultConfigDir, reserved: savedSessionCopies(),
            timeZone: timeZone),
          request: request, decide: decide)
      },
      timeZone: timeZone)
    return PlaybookEngine(dependencies: dependencies, recents: { recentProjects().map(\.url) })
  }

  /// The saved agent sessions' copies: a run's copy never takes one's name, so a Relaunch never lands
  /// in an audit's copy. None when they can't be read (the copy's own name checks still apply).
  private static func savedSessionCopies() -> [ReservedCopy] {
    let saved = (try? AppDelegate.appModel?.agentLauncher?.previousDescriptors()) ?? []
    return saved.compactMap { descriptor in descriptor.worktree.map { ReservedCopy(path: $0.path, branch: $0.branch) } }
  }

  // MARK: Launch and quit

  func startAfterLaunch() {
    guard scheduler == nil else { return }
    let scheduler = PlaybookScheduler(engine: engine)
    self.scheduler = scheduler
    scheduler.start()
  }

  func beginQuit() {
    scheduler?.stop()
    engine.beginQuit()
  }

  func finishQuit() {
    engine.finishQuit()
  }

  // MARK: The list

  func rescan() {
    Task { await engine.scanNow() }
    refreshKnownModels()
  }

  /// Reads this Mac's Codex accounts' model lists off the main actor (`CodexModelCatalog`: slugs
  /// only, a built-in list when one can't be read), then publishes them. Claude's names follow a rule
  /// (`ClaudeModelName`), not a list.
  private func refreshKnownModels() {
    let codexHomes = Workspace.allCases.compactMap { AgentToolchainConfiguration.current.codexHomeByWorkspace[$0] }
    Task {
      let codex = await Task.detached(priority: .utility) { PlaybookKnownModels.codexModels(homes: codexHomes) }.value
      knownModels = PlaybookKnownModels(codex: codex)
    }
  }

  func rescanIfChanged() {
    Task { await engine.refreshIfFilesChanged() }
  }

  /// The engine's snapshot in the seam's types. Each group's project is the recent it was scanned
  /// from, matched by the folder as opened (no file system call here, on the main actor).
  private func publish() {
    let snapshot = engine.snapshot
    let recents = recentProjects()
    published = PlaybookLibrary(
      projects: snapshot.projects.map { project in
        let context =
          recents.first { $0.url.path == project.openedFolder.path } ?? ProjectContext(url: project.openedFolder)
        return PlaybookProjectGroup(project: context, limit: Self.limit(project), playbooks: project.rows.map(Self.row))
      },
      isPauseAll: snapshot.isPauseAll, isSchedulerElsewhere: snapshot.isSchedulerElsewhere,
      isUsageOn: snapshot.isUsageOn, unreadableState: snapshot.unreadableState, hasUnread: snapshot.hasUnread,
      hasUnreadRun: snapshot.hasUnreadRun,
      toolbarRun: snapshot.toolbarRun.map { PlaybookRunRef(playbook: $0.playbook, runID: $0.runID) },
      lastScanned: snapshot.lastScanned)
  }

  private static func limit(_ project: PlaybookProjectSnapshot) -> PlaybookProjectLimit? {
    switch project.place {
    case .listed: project.unreadable.map(PlaybookProjectLimit.unreadable)
    case .copyOfListed: .copyOfListedRepository
    case .notInGitRepository: .notInGitRepository
    case .unsupportedRepository(let kind): .unsupportedRepository(kind)
    }
  }

  private static func row(_ row: PlaybookRowSnapshot) -> PlaybookRow {
    PlaybookRow(
      key: row.key, fileURL: row.fileURL, definition: row.definition, problem: row.problem, record: row.record,
      chip: row.chip, isQueued: row.isQueued, runningSince: row.runningSince, nextRun: row.nextRun,
      lastRun: row.lastRun.map(summary))
  }

  private static func summary(_ record: PlaybookRunRecord) -> PlaybookRunSummary {
    let kept = record.copy.flatMap { copy in
      copy.keptReason.map { _ in Self.copy(record, copy, isRunning: false, isInUse: copy.status.isUnreleased) }
    }
    return PlaybookRunSummary(
      run: PlaybookRunRef(playbook: record.playbook, runID: record.runID), trigger: record.trigger,
      startedAt: record.startedAt, endedAt: record.endedAt, outcome: record.outcome, account: record.account,
      model: record.model, commit: record.commit, isUnread: record.isUnread, keptCopy: kept, fence: record.fenceFacts)
  }

  private static func copy(
    _ record: PlaybookRunRecord, _ copy: PlaybookRunCopy, isRunning: Bool, isInUse: Bool
  ) -> PlaybookCopy {
    PlaybookCopy(
      playbook: record.playbook, playbookName: record.playbookName ?? record.playbook.id, runID: record.runID,
      ownerID: copy.ownerID, projectID: record.projectFolder, worktreePath: copy.worktree.path,
      branch: copy.worktree.branch, baseCommit: copy.worktree.baseCommit, baseBranch: copy.worktree.baseBranch,
      launchDirectory: copy.worktree.launchDirectory, isRunning: isRunning, isInUse: isInUse,
      keptReason: copy.keptReason)
  }

  // MARK: Controls

  func runNow(_ playbook: PlaybookKey, confirmedSpendLinesHash: String) async throws {
    try await engine.runNow(playbook, confirmedSpendLinesHash: confirmedSpendLinesHash)
  }

  func runNowPreview(for playbook: PlaybookKey) async -> PlaybookRunNowPreview? {
    guard let facts = await engine.runNowFacts(for: playbook) else { return nil }
    return PlaybookRunNowPreview(
      account: facts.account, model: facts.model, timeLimitMinutes: facts.timeLimitMinutes, quota: facts.quota,
      spendLinesHash: facts.spendLinesHash)
  }

  func stop(_ playbook: PlaybookKey) async throws {
    try await engine.stop(playbook)
  }

  func pause(_ playbook: PlaybookKey) async throws {
    try await engine.pause(playbook)
  }

  func resume(_ playbook: PlaybookKey) async throws {
    try await engine.resume(playbook)
  }

  /// The first Turn On asks macOS for notification permission (PB3 #5), only then.
  func turnOn(_ playbook: PlaybookKey) async throws {
    try await engine.turnOn(playbook)
    PlaybookNotifier.askPermissionOnFirstTurnOn()
  }

  func turnOff(_ playbook: PlaybookKey) async throws {
    try await engine.turnOff(playbook)
  }

  func approveChanges(_ playbook: PlaybookKey) async throws {
    try await engine.approveChanges(playbook)
  }

  func setPauseAll(_ isPaused: Bool) async throws {
    try await engine.setPauseAll(isPaused)
  }

  func moveStateAside() async throws {
    try await engine.moveStateAside()
  }

  // MARK: Runs

  func runs(of playbook: PlaybookKey) async throws -> [PlaybookRunSummary] {
    await engine.runs(of: playbook).map(Self.summary)
  }

  func runDetail(_ run: PlaybookRunRef) async throws -> PlaybookRunDetail? {
    guard let facts = try await engine.runDetail(run.playbook, runID: run.runID) else { return nil }
    return PlaybookRunDetail(
      summary: Self.summary(facts.record), report: facts.report,
      findings: facts.findings.map { saved in
        PlaybookRunFindings(
          new: saved.new, reopened: saved.reopened, stillOpen: saved.stillOpen, resolved: saved.resolved,
          notRechecked: saved.notRechecked, notSent: saved.notSent, warnings: saved.warnings)
      },
      folder: facts.folder)
  }

  func markRead(_ run: PlaybookRunRef) async throws {
    try await engine.markRead(run.playbook, runID: run.runID)
  }

  // MARK: Add Starter Playbooks…

  func starterOptions(for project: ProjectContext) async throws -> [PlaybookStarterOption] {
    try await engine.starterOptions(for: project.url).map { option in
      PlaybookStarterOption(
        id: option.id, name: option.name, role: option.role, folder: option.folder, isAlreadyThere: option.isAlreadyThere)
    }
  }

  func addStarters(_ ids: [String], to project: ProjectContext) async throws -> [URL] {
    try await engine.addStarters(ids, to: project.url)
  }

  // MARK: Own copies

  func worktreeCopies() async throws -> [PlaybookCopy] {
    try await engine.heldCopies().map { Self.copy($0.record, $0.copy, isRunning: $0.isRunning, isInUse: $0.isInUse) }
  }

  func copyRemovalBlocker() async -> PlaybookCopyRemovalBlocker? {
    await engine.copyRemovalBlocker()
  }

  func markCopyRemoved(at path: String) async throws {
    try await engine.markCopyRemoved(at: path)
  }

  // MARK: Notification click

  func run(forNotificationID id: String) -> PlaybookRunRef? {
    PlaybookNoticeID.parse(id).map { PlaybookRunRef(playbook: $0.key, runID: $0.runID) }
  }

  func reveal(_ run: PlaybookRunRef?) {
    runToReveal = run
  }
}

extension PlaybookKnownModels {
  /// Codex's built-in names, before any model list is read.
  static let builtIn = PlaybookKnownModels(codex: CodexModelCatalog.builtIn)

  /// Every listed slug of the accounts at `homes`, first ones first, without repeats; the built-in
  /// names when there is no account.
  static func codexModels(homes: [String]) -> [String] {
    guard !homes.isEmpty else { return CodexModelCatalog.builtIn }
    var seen = Set<String>()
    return homes.flatMap { CodexModelCatalog.presets(codexHome: $0) }.filter { seen.insert($0).inserted }
  }
}

/// The app's live usage as the spend guard reads it: off until Chase turns it on; only a fresh reading
/// maps to `.exact` facts (`MappedQuota.launchQuota`).
@MainActor
private final class PlaybookUsage: PlaybookUsageSource {
  private let store: UsageStore

  init(store: UsageStore) {
    self.store = store
  }

  var isUsageOn: Bool { store.isEnabled }
  var quotas: [Subscription: LaunchQuota] { store.quotaFacts.mapValues(\.launchQuota) }

  func refresh() async {
    await store.refresh()
  }
}
