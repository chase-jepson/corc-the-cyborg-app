import CommandOSShell
import Darwin
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// A clock a test moves by hand: wall time, and awake time that stops while the "Mac" sleeps.
final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date
  private var awakeSeconds: TimeInterval = 1_000

  init(_ start: Date) { current = start }

  var now: Date { lock.withLock { current } }
  var awake: TimeInterval { lock.withLock { awakeSeconds } }

  /// Time passes with the Mac awake.
  func set(_ date: Date) {
    lock.withLock {
      awakeSeconds += max(0, date.timeIntervalSince(current))
      current = date
    }
  }

  /// The Mac sleeps until `date`: wall time moves, awake time does not.
  func sleep(until date: Date) { lock.withLock { current = date } }
}

/// Usage a test sets. `refresh()` is logged and can change the reading (`onRefresh`).
@MainActor
final class FakeUsage: PlaybookUsageSource {
  var isUsageOn = true
  var quotas: [Subscription: LaunchQuota] = [:]
  private(set) var refreshes = 0
  var onRefresh: (FakeUsage) -> Void = { _ in }
  /// Set: a refresh waits for it to open (at most 10 s), like a slow usage probe.
  var refreshGate: Gate?

  func refresh() async {
    refreshes += 1
    onRefresh(self)
    let deadline = Date().addingTimeInterval(ServiceSteps.agentDeadline)
    while let refreshGate, !refreshGate.isOpen, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
  }

  static func quota(_ account: Subscription, fiveHour: Double = 0.1, weekly: Double = 0.1) -> LaunchQuota {
    LaunchQuota(
      facts: QuotaFacts(
        subscription: account, fiveHourFraction: fiveHour, weeklyFraction: weekly, perModelFraction: [:],
        freshness: .exact),
      hasFiveHourWindow: true, hasWeeklyWindow: true)
  }
}

/// Counts library scans (each one runs git in the app).
final class ScanCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var scans = 0
  var count: Int { lock.withLock { scans } }
  func increment() { lock.withLock { scans += 1 } }
}

/// Holds library scans while its gate is closed (at most `ServiceSteps.agentDeadline`), like a slow
/// git: a test sets the gate after launch.
final class ScanHold: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Gate?
  var gate: Gate? {
    get { lock.withLock { current } }
    set { lock.withLock { current = newValue } }
  }
}

/// Lists each recent folder as its own repository's main worktree, without git: the scan's folder
/// reading is the real one (`PlaybookLibraryScanner.playbooks`).
struct FolderScanner: PlaybookLibraryScanning {
  var counter: ScanCounter?
  var hold: ScanHold?

  func scan(recents: [URL]) async -> PlaybookLibraryScan {
    counter?.increment()
    let deadline = Date().addingTimeInterval(ServiceSteps.agentDeadline)
    while let gate = hold?.gate, !gate.isOpen, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return PlaybookLibraryScan(
      projects: recents.filter { FileManager.default.fileExists(atPath: $0.path) }.map { recent in
        let folder = URL(fileURLWithPath: PathIdentity.canonical(recent.path), isDirectory: true)
        let repository = ProjectRepository(repository: folder.path, projectSubpath: "", isLinkedWorktree: false)
        let (playbooks, unreadable) = PlaybookLibraryScanner.playbooks(
          in: folder, repository: folder.path, projectSubpath: "")
        return ScannedProject(folder: folder, place: .listed(repository), playbooks: playbooks, unreadable: unreadable)
      })
  }
}

/// The launch sweep's copy handling, for runs whose copies were never real.
struct NoCopies: PlaybookCopyHandling {
  func unlock(_ copy: CreatedWorktree, owner: UUID) async throws {}
  func rollBack(_ copy: CreatedWorktree) async throws {}
  func inspect(_ copy: CreatedWorktree) async throws -> CopySnapshot { ServiceSteps.clean(copy) }
  func isListed(_ copy: CreatedWorktree) async throws -> Bool { false }
  func deleteLeftoverBranch(_ copy: CreatedWorktree) async throws {}
}

/// What the fake audit CLI does.
enum FakeAgent: Sendable {
  /// Ends at once with this report.
  case report(String)
  /// Runs until the run is stopped (or `gate` opens), at most `ServiceSteps.agentDeadline`: a stop
  /// ends it as the runner would (`stop: .stopRequested`), an open gate with `report`.
  case wait(Gate, report: String)
  /// A real child under `BoundedProcess` with the run's control: SIGTERM, SIGKILL, reaping.
  case process(script: String)
}

/// What the fake steps did, for tests that check a step never ran.
final class StepEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [String] = []
  var all: [String] { lock.withLock { entries } }
  func append(_ entry: String) { lock.withLock { entries.append(entry) } }
}

/// Opened by a test to let a waiting fake agent finish.
final class Gate: @unchecked Sendable {
  private let lock = NSLock()
  private var opened = false
  var isOpen: Bool { lock.withLock { opened } }
  func open() { lock.withLock { opened = true } }
}

/// A run's steps with the REAL stores (state, records, ledger — all under the lock) and the real
/// playbook reader and guard, and a fake copy and CLI: the service's exactly-once and queue rules
/// run against real `state.json` writes, without git or Claude.
struct ServiceSteps: PlaybookRunSteps {
  static let agentDeadline: TimeInterval = 10
  static let version = "2.1.286 (Claude Code)"

  let live: LivePlaybookRunSteps
  let agent: FakeAgent
  /// Each run's identity, for tests that check the process.
  let started: Box<ProcessStartIdentity>
  /// Set: the run stalls after its CLI ended until the gate opens (at most `agentDeadline`) — as if
  /// CommandOS exited there, so nothing after the CLI is written.
  let freezeAfterAgent: Gate?
  /// Set: unlocking the copy (step 11, after the CLI) waits for it to open.
  let freezeAtUnlock: Gate?
  /// Set: the first `run.json` save after it is set gives up the lock — CommandOS exits right after
  /// that save, so nothing later is written.
  let exitAfterNextSave: Flag?
  /// Set: the CLI check (step 3, while the run gets ready, before it takes its slot) waits for it to
  /// open.
  let freezeAtCheckCLI: Gate?
  let events: StepEvents

  init(
    request: PlaybookRunRequest, lock: SchedulerLockHandle, decide: @escaping PlaybookGuard, agent: FakeAgent,
    clock: TestClock, started: Box<ProcessStartIdentity> = Box(), freezeAfterAgent: Gate? = nil,
    freezeAtUnlock: Gate? = nil, exitAfterNextSave: Flag? = nil, freezeAtCheckCLI: Gate? = nil,
    events: StepEvents = StepEvents()
  ) {
    let launch = ProcessLaunchEnvironment(base: PB2bScratch.environment)
    live = LivePlaybookRunSteps(
      environment: PlaybookRunEnvironment(
        lock: lock, copies: GitPlaybookCopies(launchEnvironment: launch), launchEnvironment: launch, accounts: [],
        defaultClaudeConfigHome: nil, timeZone: ServiceFixture.timeZone, clock: { clock.now }),
      request: request, decide: decide)
    self.agent = agent
    self.started = started
    self.freezeAfterAgent = freezeAfterAgent
    self.freezeAtUnlock = freezeAtUnlock
    self.exitAfterNextSave = exitAfterNextSave
    self.freezeAtCheckCLI = freezeAtCheckCLI
    self.events = events
  }

  static func copy(for project: URL, id: String) -> CreatedWorktree {
    let path = project.path + ".worktrees/playbook-" + id
    return CreatedWorktree(
      path: path, branch: "cos/playbook-\(id)", baseCommit: String(repeating: "a", count: 40), baseBranch: "main",
      launchDirectory: path, repositoryToplevel: project.path)
  }

  static func clean(_ copy: CreatedWorktree) -> CopySnapshot {
    CopySnapshot(head: copy.baseCommit, headBranch: copy.branch, branchTip: copy.baseCommit, changes: [], tagsDigest: "tags")
  }

  func now() -> Date { live.now() }
  func readState() -> PlaybookStateReading { live.readState() }
  func updateState(_ change: @escaping @Sendable (PlaybookStates) throws -> PlaybookStates) throws {
    try live.updateState(change)
  }
  func readPlaybook() throws -> PlaybookDefinition { try live.readPlaybook() }
  func decide(_ playbook: PlaybookDefinition, states: PlaybookStates) async -> GuardDecision {
    await live.decide(playbook, states: states)
  }
  func checkCLI(account: Subscription, model: String) async throws -> String {
    let deadline = Date().addingTimeInterval(Self.agentDeadline)
    while let freezeAtCheckCLI, !freezeAtCheckCLI.isOpen, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return Self.version
  }
  func makeRun(startedAt: Date) throws -> String { try live.makeRun(startedAt: startedAt) }
  func saveRun(_ record: PlaybookRunRecord) throws {
    try live.saveRun(record)
    if exitAfterNextSave?.value == true { live.environment.lock.release() }
  }
  func saveFile(_ file: PlaybookRunOutputFile, _ data: Data, runID: String) throws { try live.saveFile(file, data, runID: runID) }

  func createCopy(beforeCreating: @escaping @Sendable (CreatedWorktree) async throws -> Void) async throws
    -> CreatedWorktree
  {
    let copy = Self.copy(for: live.request.project, id: live.request.key.id)
    events.append("createCopy")
    try await beforeCreating(copy)
    return copy
  }
  func createLeftCopyBehind(_ error: Error) -> Bool { false }
  func lockCopy(_ copy: CreatedWorktree, owner: UUID) async throws {}
  func unlockCopy(_ copy: CreatedWorktree, owner: UUID) async throws {
    let deadline = Date().addingTimeInterval(Self.agentDeadline)
    while let freezeAtUnlock, !freezeAtUnlock.isOpen, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
  }
  func rollBackCopy(_ copy: CreatedWorktree) async throws {}
  func inspectCopy(_ copy: CreatedWorktree) async throws -> CopySnapshot { Self.clean(copy) }
  func missingTargets(_ targets: [String], in copy: CreatedWorktree) -> [String] { [] }
  func snapshotMemory(copy: CreatedWorktree, account: Subscription) -> MemorySnapshot { MemorySnapshot(stores: []) }
  func readLedger() throws -> FindingsLedger { try live.readLedger() }
  func buildPrompt(_ playbook: PlaybookDefinition, commit: String, ledger: FindingsLedger) throws -> AuditPrompt {
    try AuditPrompt.build(playbook: playbook, commit: commit, referenceFiles: [], ledger: ledger)
  }
  func timeLimit(for playbook: PlaybookDefinition) -> TimeInterval { 30 }
  func saveLedger(_ ledger: FindingsLedger) throws { try live.saveLedger(ledger) }

  func runAgent(
    _ launch: AgentLaunch, control: PlaybookRunControl, didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async throws -> AgentRunResult {
    let result = await runFakeAgent(
      launch, control: control, didStart: didStart, didRecordDescendants: didRecordDescendants)
    if let freezeAfterAgent {
      let deadline = Date().addingTimeInterval(Self.agentDeadline)
      while !freezeAfterAgent.isOpen, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }
    return result
  }

  private func runFakeAgent(
    _ launch: AgentLaunch, control: PlaybookRunControl, didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async -> AgentRunResult {
    switch agent {
    case .report(let report):
      let identity = ProcessStartIdentity(pid: 999_999, processGroupID: 999_999, startMicroseconds: 1)
      didStart(identity)
      return Self.ended(identity, report: report, stop: nil)
    case .wait(let gate, let report):
      let identity = ProcessStartIdentity(pid: 999_998, processGroupID: 999_998, startMicroseconds: 1)
      didStart(identity)
      let deadline = Date().addingTimeInterval(Self.agentDeadline)
      while Date() < deadline {
        if control.stopReason != nil { return Self.ended(identity, report: nil, stop: .stopRequested) }
        if gate.isOpen { return Self.ended(identity, report: report, stop: nil) }
        try? await Task.sleep(for: .milliseconds(10))
      }
      return Self.ended(identity, report: nil, stop: .deadline)
    case .process(let script):
      let environment = PB2bScratch.environment.merging([AuditEnvironment.runTagVariable: launch.environmentTag]) {
        _, tag in tag
      }
      let spec = BoundedProcessSpec(
        executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: environment,
        workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), inputEnd: .afterInput,
        timeout: Self.agentDeadline, killGrace: AuditCommand.killGrace, stdoutLimit: 4_096, stderrLimit: 4_096)
      let started = self.started
      let result = await BoundedProcess().run(
        spec, control: control.process,
        hooks: BoundedProcessHooks(
          didStart: { identity in
            started.set(identity)
            didStart(identity)
          }, didRecordDescendants: didRecordDescendants))
      return AgentRunResult(
        identity: result.identity, termination: result.termination, stop: result.stop, violation: nil, result: nil,
        log: Data())
    }
  }

  private static func ended(_ identity: ProcessStartIdentity, report: String?, stop: BoundedProcessStop?) -> AgentRunResult {
    AgentRunResult(
      identity: identity, termination: .exited(stop == nil ? 0 : 143), stop: stop, violation: nil,
      result: report.map { ClaudeRunResult(subtype: "success", isError: false, report: $0, deniedTools: [], turns: 1) },
      log: Data())
  }
}

/// One test's data folder, projects and engine.
@MainActor
final class ServiceFixture {
  nonisolated static let timeZone = TimeZone(identifier: "America/New_York")!
  nonisolated static let account = Subscription(provider: .claude, workspace: .personal)
  /// Monday 2026-09-28 07:00 in New York.
  nonisolated static let monday7am = Date(timeIntervalSince1970: 1_790_593_200)

  let scratch: PB2bScratch
  let clock: TestClock
  let usage = FakeUsage()
  var recents: [URL] = []
  var agent: FakeAgent = .report(ServiceFixture.report(title: "Unbounded cache"))
  /// Runs stall after their CLI ended until this opens (`ServiceSteps.freezeAfterAgent`).
  var freezeAfterAgent: Gate?
  var freezeAtUnlock: Gate?
  /// Runs wait in their CLI check, while they get ready, until this opens.
  var freezeAtCheckCLI: Gate?
  let exitAfterNextSave = Flag()
  let events = StepEvents()
  let scans = ScanCounter()
  let scanHold = ScanHold()
  private(set) var notices: [PlaybookNotice] = []
  /// Every run's request, in start order.
  private(set) var requests: [PlaybookRunRequest] = []
  let started = Box<ProcessStartIdentity>()

  init(start: Date = ServiceFixture.monday7am) throws {
    scratch = try PB2bScratch()
    clock = TestClock(start)
    usage.quotas = [Self.account: FakeUsage.quota(Self.account)]
  }

  var folder: PlaybookDataFolder { PlaybookDataFolder(dataFolder: scratch.url("CommandOS")) }
  var stateStore: PlaybookStateStore { PlaybookStateStore(folder: folder) }
  var runStore: PlaybookRunStore { PlaybookRunStore(folder: folder, timeZone: Self.timeZone) }

  static func report(title: String, id: String? = nil, status: String = "open") -> String {
    let idText = id.map { "\"\($0)\"" } ?? "null"
    return """
      Report.

      ```playbook-findings
      {"version":1,"findings":[{"id":\(idText),"status":"\(status)","severity":"high","title":"\(title)",\
      "location":"App/A.swift:1","detail":"Grows."}]}
      ```
      """
  }

  /// A project folder with these playbooks (`id` → schedule), added to recents.
  @discardableResult
  func project(_ name: String, playbooks: [String: String]) throws -> URL {
    let folder = scratch.url(name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (id, schedule) in playbooks { try writePlaybook(id, schedule: schedule, in: folder) }
    recents.append(folder)
    return folder
  }

  func writePlaybook(_ id: String, schedule: String, in project: URL, extra: String = "") throws {
    try scratch.write(
      "---\nrole: Reviewer\nschedule: \(schedule)\n\(extra)---\nRead the code.\n",
      to: project.appendingPathComponent(".commandos/playbooks/\(id)/PLAYBOOK.md"))
  }

  func key(_ id: String, in project: URL) -> PlaybookKey {
    PlaybookKey(repository: PathIdentity.canonical(project.path), projectSubpath: "", id: id)
  }

  func makeEngine(accounts: [Subscription] = [ServiceFixture.account]) -> PlaybookEngine {
    let clock = self.clock
    let dependencies = PlaybookEngineDependencies(
      folder: folder, scanner: FolderScanner(counter: scans, hold: scanHold), copies: NoCopies(), usage: usage, accounts: accounts,
      makeSteps: { [weak self] request, lock, decide in
        self?.requests.append(request)
        return ServiceSteps(
          request: request, lock: lock, decide: decide, agent: self?.agent ?? .report(""), clock: clock,
          started: self?.started ?? Box(), freezeAfterAgent: self?.freezeAfterAgent,
          freezeAtUnlock: self?.freezeAtUnlock, exitAfterNextSave: self?.exitAfterNextSave,
          freezeAtCheckCLI: self?.freezeAtCheckCLI, events: self?.events ?? StepEvents())
      },
      clock: { clock.now }, awakeUptime: { clock.awake }, timeZone: Self.timeZone,
      socketDirectory: scratch.url("cc-socks").path)
    let engine = PlaybookEngine(dependencies: dependencies, recents: { [weak self] in self?.recents ?? [] })
    engine.onNotice = { [weak self] in self?.notices.append($0) }
    return engine
  }

  func remove() {
    scratch.remove()
  }

  /// The scheduled and Run Now runs recorded for `key`, oldest first, skipped slots included.
  func runs(_ key: PlaybookKey) -> [PlaybookRunRecord] {
    runStore.runs(of: key).records.reversed()
  }

  func record(_ key: PlaybookKey) -> PlaybookRecord? {
    stateStore.read().states?.record(for: key)
  }
}

extension Date {
  /// `self` plus hours/minutes, for readable test times.
  func plus(hours: Double = 0, minutes: Double = 0, seconds: Double = 0) -> Date {
    addingTimeInterval(hours * 3_600 + minutes * 60 + seconds)
  }
}

extension PlaybookEngine {
  /// Run Now as the window does it: the confirm's facts first, then a run bound to the spend lines
  /// they showed (review L4). Tests of the binding itself call `runNow(_:confirmedSpendLinesHash:)`.
  func runNow(_ key: PlaybookKey) async throws {
    let facts = await runNowFacts(for: key)
    try await runNow(key, confirmedSpendLinesHash: facts?.spendLinesHash ?? "")
  }
}
