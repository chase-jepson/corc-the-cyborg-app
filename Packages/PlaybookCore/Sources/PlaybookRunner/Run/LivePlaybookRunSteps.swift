import CommandOSShell
import Darwin
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import WorktreeCore

/// What every real run shares: the lock this process holds, the stores, git, the login environment,
/// this Mac's accounts.
public struct PlaybookRunEnvironment: Sendable {
  public let lock: SchedulerLockHandle
  public let copies: GitPlaybookCopies
  /// The login environment (`ProcessLaunchEnvironment.baseEnvironment` is the CLI's base).
  public let launchEnvironment: ProcessLaunchEnvironment
  /// `AgentToolchain.accounts`.
  public let accounts: [AgentAccount]
  /// Claude's own `~/.claude` (`AgentToolchain.claudeDefaultConfigDir`).
  public let defaultClaudeConfigHome: String?
  /// Copies the saved agent sessions record; their names are never handed to a run's copy.
  public let reserved: [ReservedCopy]
  public let timeZone: TimeZone
  public let clock: @Sendable () -> Date
  public let process: BoundedProcess

  public init(
    lock: SchedulerLockHandle, copies: GitPlaybookCopies, launchEnvironment: ProcessLaunchEnvironment,
    accounts: [AgentAccount], defaultClaudeConfigHome: String?, reserved: [ReservedCopy] = [],
    timeZone: TimeZone = .current, clock: @escaping @Sendable () -> Date = Date.init,
    process: BoundedProcess = BoundedProcess()
  ) {
    self.lock = lock
    self.copies = copies
    self.launchEnvironment = launchEnvironment
    self.accounts = accounts
    self.defaultClaudeConfigHome = defaultClaudeConfigHome
    self.reserved = reserved
    self.timeZone = timeZone
    self.clock = clock
    self.process = process
  }

  public var stateStore: PlaybookStateStore { PlaybookStateStore(folder: lock.folder) }
  public var runStore: PlaybookRunStore { PlaybookRunStore(folder: lock.folder, timeZone: timeZone) }
}

/// The real steps of one run (plan §3.3): the stores under the lock this process holds, WorktreeCore
/// for the copy, the provider's pinned audit command in a `BoundedProcess` with its watcher (PP8).
public struct LivePlaybookRunSteps: PlaybookRunSteps {
  /// `agent.log` keeps this much, then only the last line (plan §3.4).
  public static let agentLogLimit = 4 * 1_024 * 1_024

  public let environment: PlaybookRunEnvironment
  public let request: PlaybookRunRequest
  /// Step 2: the account chooser and spend guard (PB3 wires usage in).
  let guardDecision: @Sendable (PlaybookDefinition, PlaybookStates) async -> GuardDecision
  /// Tests only: seconds instead of the playbook's minutes.
  let timeLimitOverride: TimeInterval?

  public init(
    environment: PlaybookRunEnvironment, request: PlaybookRunRequest,
    decide: @escaping @Sendable (PlaybookDefinition, PlaybookStates) async -> GuardDecision
  ) {
    self.init(environment: environment, request: request, decide: decide, timeLimitOverride: nil)
  }

  init(
    environment: PlaybookRunEnvironment, request: PlaybookRunRequest,
    decide: @escaping @Sendable (PlaybookDefinition, PlaybookStates) async -> GuardDecision,
    timeLimitOverride: TimeInterval?
  ) {
    self.environment = environment
    self.request = request
    guardDecision = decide
    self.timeLimitOverride = timeLimitOverride
  }

  private var key: PlaybookKey { request.key }
  private var lock: SchedulerLockHandle { environment.lock }

  public func now() -> Date { environment.clock() }

  public func readState() -> PlaybookStateReading { environment.stateStore.read() }

  public func updateState(_ change: @escaping @Sendable (PlaybookStates) throws -> PlaybookStates) throws {
    try environment.stateStore.update(holding: lock, change)
  }

  public func readPlaybook() throws -> PlaybookDefinition {
    let contents = try PlaybookFolderReader().playbookFile(id: key.id, project: request.project)
    return try PlaybookParser.parse(id: key.id, contents: contents)
  }

  public func decide(_ playbook: PlaybookDefinition, states: PlaybookStates) async -> GuardDecision {
    await guardDecision(playbook, states)
  }

  public func checkCLI(account: Subscription, model: String) async throws -> String {
    let agent = try agentAccount(account)
    let adapter = try AuditCommandBuilder.adapter(for: account.provider)
    // `--version` runs in the Playbooks data folder, never in a project.
    let neutral = lock.folder.url
    let environment = try adapter.versionEnvironment(
      base: await baseEnvironment(), account: agent, defaultClaudeConfigHome: environment.defaultClaudeConfigHome,
      folder: neutral)
    let version = try await AuditCLIVersionReader.read(
      executableURL: URL(fileURLWithPath: agent.executablePath), environment: environment, workingDirectory: neutral
    ).get()
    try adapter.checkPinned(version, model: model)
    return version
  }

  public func makeRun(startedAt: Date) throws -> String {
    try environment.runStore.makeRun(for: key, startedAt: startedAt, holding: lock)
  }

  public func saveRun(_ record: PlaybookRunRecord) throws {
    try environment.runStore.save(record, holding: lock)
  }

  public func saveFile(_ file: PlaybookRunOutputFile, _ data: Data, runID: String) throws {
    try environment.runStore.write(data, as: file, for: key, runID: runID, holding: lock)
  }

  public func createCopy(beforeCreating: @escaping @Sendable (CreatedWorktree) async throws -> Void) async throws
    -> CreatedWorktree
  {
    try await environment.copies.create(
      playbookID: key.id, project: request.project, date: now(), reserved: environment.reserved,
      beforeCreating: beforeCreating)
  }

  public func createLeftCopyBehind(_ error: Error) -> Bool { GitPlaybookCopies.createLeftCopyBehind(error) }

  public func lockCopy(_ copy: CreatedWorktree, owner: UUID) async throws {
    try await environment.copies.lock(copy, owner: owner)
  }

  public func unlockCopy(_ copy: CreatedWorktree, owner: UUID) async throws {
    try await environment.copies.unlock(copy, owner: owner)
  }

  public func rollBackCopy(_ copy: CreatedWorktree) async throws {
    try await environment.copies.rollBack(copy)
  }

  public func inspectCopy(_ copy: CreatedWorktree) async throws -> CopySnapshot {
    try await environment.copies.inspect(copy)
  }

  /// `lstat`, so a target that is a link counts as there without being followed.
  public func missingTargets(_ targets: [String], in copy: CreatedWorktree) -> [String] {
    targets.filter { target in
      var info = stat()
      return lstat((copy.launchDirectory as NSString).appendingPathComponent(target), &info) != 0
    }
  }

  public func snapshotMemory(copy: CreatedWorktree, account: Subscription) -> MemorySnapshot {
    // An account this Mac does not have has no store: the run fails at step 3 before this anyway.
    guard let configHome = (try? agentAccount(account))?.configHome else { return MemorySnapshot(stores: []) }
    return AuditMemoryChecks.check(for: account.provider).memorySnapshot(configHome: configHome, copy: copy)
  }

  public func readLedger() throws -> FindingsLedger {
    try environment.runStore.ledger(for: key)
  }

  public func buildPrompt(_ playbook: PlaybookDefinition, commit: String, ledger: FindingsLedger) throws -> AuditPrompt {
    let references = try PlaybookFolderReader().referenceFiles(id: key.id, project: request.project)
    return try AuditPrompt.build(playbook: playbook, commit: commit, referenceFiles: references, ledger: ledger)
  }

  public func timeLimit(for playbook: PlaybookDefinition) -> TimeInterval {
    timeLimitOverride ?? TimeInterval(playbook.timeLimitMinutes * 60)
  }

  public func runAgent(
    _ launch: AgentLaunch, control: PlaybookRunControl,
    didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async throws -> AgentRunResult {
    let agent = try agentAccount(launch.account)
    let command = try AuditCommandBuilder.make(
      AuditCommandRequest(
        account: agent, defaultClaudeConfigHome: environment.defaultClaudeConfigHome,
        reportedVersion: launch.cliVersion, model: launch.model, launchDirectory: launch.launchDirectory,
        prompt: launch.prompt, timeLimit: launch.timeLimit, baseEnvironment: await baseEnvironment(),
        environmentTag: launch.environmentTag, reportFile: reportFile(runID: launch.runID),
        copyFolder: launch.copyFolder))
    // App Nap must not slow a run; a Mac that sleeps still pauses it (the deadline clock stops too).
    let activity = ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep, reason: "A playbook audit is running")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    return await AuditAgentRun.run(
      command, process: environment.process, control: control.process, logLimit: Self.agentLogLimit,
      didStart: didStart, didRecordDescendants: didRecordDescendants)
  }

  /// The login environment (the CLI's base). At launch a read waits for the login shell, up to 15 s:
  /// it waits on a thread of its own, never one of the shared pool's (review L2).
  private func baseEnvironment() async -> [String: String] {
    await environment.launchEnvironment.resolution().environment
  }

  /// `<run folder>/agent-report.txt`, where Codex writes its last message. nil without a usable run
  /// id: a Codex command then refuses to build, saying so; Claude never reads it.
  private func reportFile(runID: String?) -> URL? {
    guard let runID, let folder = try? environment.runStore.runFolder(for: key, runID: runID) else { return nil }
    return folder.appendingPathComponent(CodexAuditCommand.reportFileName)
  }

  public func saveLedger(_ ledger: FindingsLedger) throws {
    try environment.runStore.saveLedger(ledger, for: key, holding: lock)
  }

  private func agentAccount(_ account: Subscription) throws -> AgentAccount {
    guard let agent = environment.accounts.first(where: { $0.subscription == account }) else {
      throw PlaybookRunStepError.noSuchAccount
    }
    return agent
  }
}

public enum PlaybookRunStepError: Error, Equatable, Sendable, CustomStringConvertible {
  case noSuchAccount

  public var description: String {
    switch self {
    case .noSuchAccount: "This Mac has no such account."
    }
  }
}

/// `agent.log`, appended from the run's thread.
final class LineLogBox: @unchecked Sendable {
  private let lock = NSLock()
  private var log: CappedLineLog

  init(limit: Int) {
    log = CappedLineLog(limit: limit)
  }

  func append(_ line: Data) { lock.withLock { log.append(line) } }
  var contents: Data { lock.withLock { log.contents } }
}
