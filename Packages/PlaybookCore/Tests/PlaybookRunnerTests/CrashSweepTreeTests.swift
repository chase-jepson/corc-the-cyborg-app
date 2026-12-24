import CommandOSShell
import Darwin
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PP3 #4–#5 (O5, A4): a crash leaves an audit's processes running; the next launch's sweep kills
/// every one it can prove the run's, and nothing else. Real processes only (`/bin/sh`, perl, the
/// Xcode python), never claude or codex. Every wait has a deadline, every escapee ends on its own
/// within 30 s, and tearDown kills, by pid and start time, whatever a failing run left.
final class CrashSweepTreeTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var folder: PlaybookDataFolder!
  private var copy: CreatedWorktree!
  private var sockets: URL!
  private let key = FakeRunSteps.key
  /// Processes a test learned of: killed in tearDown if still the same process.
  private var learned: [ProcessStartIdentity] = []
  private var crashing: CrashingAgentSteps?
  private var runEnded: Flag?

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
    let path = PathIdentity.canonical(scratch.url("repo.worktrees/playbook-security").path)
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    copy = CreatedWorktree(
      path: path, branch: FakeRunSteps.copy.branch, baseCommit: FakeRunSteps.copy.baseCommit, baseBranch: "main",
      launchDirectory: path, repositoryToplevel: PathIdentity.canonical(scratch.url("repo").path))
    // Short: a socket path must fit in 104 bytes.
    sockets = URL(fileURLWithPath: "/private/tmp/pp3-s-\(UUID().uuidString.prefix(6).lowercased())")
    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    crashing?.resume.open()
    if let runEnded { _ = await waitUntil(seconds: 10) { runEnded.value } }
    let left = learned + leftByTheRun()
    for identity in left where identity.isStillPresent { kill(identity.pid, SIGKILL) }
    // A child forked while a kill of its group landed lives on in that group (`PB2bScratch.endGroup`).
    for identity in left {
      XCTAssertTrue(PB2bScratch.endGroup(of: identity), "a process group the run left outlived its SIGKILLs")
    }
    if let sockets { try? FileManager.default.removeItem(at: sockets) }
    scratch?.remove()
  }

  /// What a test that failed early may not have learned: the CLI and the descendants the run's tree
  /// watch put in run.json, and every process that still carries the run's tag.
  private func leftByTheRun() -> [ProcessStartIdentity] {
    let record = folder == nil ? nil : try? savedRecord()
    let tagged = crashing?.launchedTag.flatMap { ProcessTable.processes(carrying: "COMMANDOS_AUDIT_RUN=\($0)") }
    return [record?.process].compactMap { $0 } + (record?.processTree?.descendants ?? []) + (tagged ?? [])
  }

  // MARK: - A crash, then the sweep

  /// ⟲ PP3 #5a (#1, #2, #4c): a child that made its own session and group, then lost its parent, so
  /// neither the CLI's group nor a walk reaches it, and that carries no tag. The run's tree watch
  /// recorded it in `run.json`; the run is abandoned without any stop (a crash); a fresh sweep kills
  /// it by that record.
  func testARecordedChildInItsOwnGroupIsKilledAfterACrash() async throws {
    let escape = try script(
      "escape.pl",
      #"""
      use POSIX; $| = 1;
      my $p = fork;
      if ($p == 0) { POSIX::setsid(); exec "/usr/bin/env", "-i", "/bin/sleep", "30"; }
      print "escapee $p\n";
      select(undef, undef, undef, 0.5);
      """#)
    let steps = try await crashRun("/usr/bin/perl '\(escape)'; echo crash; /bin/sleep 30")
    let escapee = try XCTUnwrap(steps.lines.compactMap { Int32($0.dropFirst("escapee ".count)) }.first)
    let identity = try learn(escapee)
    XCTAssertEqual(identity.processGroupID, escapee, "the child must lead its own group")
    let waited = await waitUntil { self.parent(of: escapee) == 1 }
    XCTAssertTrue(waited, "the child must be orphaned")
    XCTAssertFalse(carriesTag(escapee), "the child must carry no tag")
    let record = try XCTUnwrap(runningRecord())
    XCTAssertTrue(record.processTree?.descendants.contains { $0.isSameProcess(as: identity) } == true,
      "run.json does not name the child")

    let result = try await sweep()

    XCTAssertTrue(PB2bScratch.waitUntilGone(escapee), "the recorded child survived the sweep")
    XCTAssertTrue(result.killedDescendants.contains(escapee))
    XCTAssertEqual(try savedRecord()?.outcome, PlaybookRunOutcome(.interrupted))
  }

  /// ⟲ PP3 #5b (#3, #4b): after the crash, a child double-forks and its grandchild calls setsid, so
  /// it is in no recorded tree and its parent is launchd. It still carries the run's tag (it runs the
  /// Xcode python, whose environment the kernel shows), and the sweep kills it by the tag.
  func testAChildThatDoubleForksAndCallsSetsidAfterTheCrashIsKilledByTheTag() async throws {
    let pidFile = scratch.url("grandchild.pid").path
    let go = scratch.url("go").path
    let detach = try script(
      "detach.py",
      """
      import os, sys, time
      pid = os.fork()
      if pid == 0:
          os.setsid()
          if os.fork() == 0:
              with open(sys.argv[1] + ".tmp", "w") as f:
                  f.write(str(os.getpid()))
              os.rename(sys.argv[1] + ".tmp", sys.argv[1])
              time.sleep(30)
          os._exit(0)
      os.waitpid(pid, 0)
      """)
    let steps = try await crashRun("echo crash; \(waitFor(go)); /usr/bin/python3 '\(detach)' '\(pidFile)'; /bin/sleep 30")
    let tag = try XCTUnwrap(steps.launchedTag)
    FileManager.default.createFile(atPath: go, contents: Data())
    let grandchild = try await pid(in: pidFile)
    let identity = try learn(grandchild)
    let waited = await waitUntil { self.parent(of: grandchild) == 1 }
    XCTAssertTrue(waited, "the grandchild must be orphaned")
    let root = try XCTUnwrap(try runningRecord()?.process)
    XCTAssertNotEqual(identity.processGroupID, root.processGroupID, "the grandchild must have left the CLI's group")
    XCTAssertTrue(
      ProcessTable.environment(of: grandchild)?.contains("COMMANDOS_AUDIT_RUN=\(tag)") == true,
      "the grandchild's environment can't be read or lacks the tag: nothing but the tag can find it")
    XCTAssertFalse(try XCTUnwrap(runningRecord()).processTree?.descendants.contains { $0.pid == grandchild } == true)

    let result = try await sweep()

    XCTAssertTrue(PB2bScratch.waitUntilGone(grandchild), "the tagged grandchild survived the sweep")
    XCTAssertTrue(result.killedDescendants.contains(grandchild))
  }

  /// ⟲ PP3 #4a: after the crash, the CLI's child starts a grandchild that makes its own session and
  /// group and drops its environment (no tag), while the child stays alive. Only a new walk of the
  /// tree, from the CLI that is still running, finds it.
  func testAChildStartedAfterTheCrashUnderALiveParentIsFoundByTheWalk() async throws {
    let pidFile = scratch.url("walked.pid").path
    let go = scratch.url("go").path
    let stay = try script(
      "stay.pl",
      #"""
      use POSIX;
      my $p = fork;
      if ($p == 0) { POSIX::setsid(); exec "/usr/bin/env", "-i", "/bin/sleep", "30"; }
      open(my $f, ">", "$ARGV[0].tmp"); print $f $p; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
      sleep 30;
      """#)
    _ = try await crashRun("echo crash; \(waitFor(go)); /usr/bin/perl '\(stay)' '\(pidFile)'")
    FileManager.default.createFile(atPath: go, contents: Data())
    let walked = try await pid(in: pidFile)
    let identity = try learn(walked)
    XCTAssertEqual(identity.processGroupID, walked, "it must have left the CLI's group")
    let waited = await waitUntil { self.carriesTag(walked) == false && self.parent(of: walked) > 1 }
    XCTAssertTrue(waited)
    XCTAssertFalse(try XCTUnwrap(runningRecord()).processTree?.descendants.contains { $0.pid == walked } == true)

    let result = try await sweep()

    XCTAssertTrue(PB2bScratch.waitUntilGone(walked), "the walked child survived the sweep")
    XCTAssertTrue(result.killedDescendants.contains(walked))
  }

  // MARK: - What is left alone (#4c)

  /// ⟲ A recorded descendant whose pid now names another process (another start time) is left
  /// alone — here a bystander that even started with the run's tag, but runs an OS binary, so its
  /// environment can't be read: no proof, no kill. The same bystander recorded with its real start
  /// time IS killed, so the test can see a kill.
  func testAReusedPidWithoutAReadableTagIsLeftAlone() async throws {
    let tag = UUID().uuidString
    let bystander = try spawn("/bin/sleep", ["30"], environment: ["COMMANDOS_AUDIT_RUN=\(tag)"], ownGroup: true)
    defer { reap(bystander) }
    let live = try learn(bystander)
    let stale = ProcessStartIdentity(
      pid: live.pid, processGroupID: live.processGroupID, startMicroseconds: live.startMicroseconds - 1)
    try leaveRunInFlight(runID: "2026-10-01-120000-aaaa", tree: RunProcessTree(environmentTag: tag).recording([stale]))

    let result = try await sweep()

    XCTAssertTrue(PB2bScratch.isRunning(bystander), "a stranger on a reused pid was killed")
    XCTAssertEqual(result.killedDescendants, [])

    try leaveRunInFlight(runID: "2026-10-01-120001-bbbb", tree: RunProcessTree(environmentTag: tag).recording([live]))
    let control = try await sweep()
    XCTAssertTrue(control.killedDescendants.contains(bystander), "control: the matching record was not killed")
  }

  /// ⟲ Never this process's own group, even for a process that carries the run's tag and is
  /// recorded: a sweep must not reach the app (or the test runner) or its siblings.
  func testAProcessInTheSweepersOwnGroupIsNeverSignalled() async throws {
    let tag = UUID().uuidString
    let sibling = try spawn(
      "/usr/bin/python3", ["-c", "import time; time.sleep(30)"], environment: ["COMMANDOS_AUDIT_RUN=\(tag)"],
      ownGroup: false)
    defer { reap(sibling) }
    let waited = await waitUntil { self.carriesTag(sibling, tag: tag) }
    XCTAssertTrue(waited, "the sibling's tag can't be read")
    let identity = try learn(sibling)
    XCTAssertEqual(identity.processGroupID, getpgrp())
    try leaveRunInFlight(runID: "2026-10-01-120000-cccc", tree: RunProcessTree(environmentTag: tag).recording([identity]))

    let result = try await sweep()

    XCTAssertTrue(PB2bScratch.isRunning(sibling), "a process in the sweeper's own group was killed")
    XCTAssertEqual(result.killedDescendants, [])
  }

  // MARK: - What the sweep could not look for (review L3)

  /// ⟲ When run.json could not keep every descendant, the sweep says so in the log and on the run's
  /// record, so the gap is visible.
  func testUnrecordedDescendantsAreNotedInTheLogAndOnTheRecord() async throws {
    let runID = "2026-10-01-120000-dddd"
    var tree = RunProcessTree(environmentTag: UUID().uuidString)
    tree.unrecordedDescendants = 3
    try leaveRunInFlight(runID: runID, tree: tree)

    let result = try await sweep()

    let note =
      "3 of the audit's processes were never recorded (run.json keeps 256 at most), so the launch sweep may have missed some."
    XCTAssertTrue(result.notes.contains("Run \(runID): \(note)"), "\(result.notes)")
    XCTAssertEqual(try PlaybookRunStore(folder: folder).record(for: key, runID: runID)?.warnings, [note])
  }

  // MARK: - Helpers

  /// Runs a playbook whose CLI is `/bin/sh -c command` until the CLI prints `crash`; returns once
  /// the run has "crashed" there.
  private func crashRun(_ command: String) async throws -> CrashingAgentSteps {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    let steps = CrashingAgentSteps(lock: lock, key: key, copy: copy, command: command)
    crashing = steps
    let ended = Flag()
    runEnded = ended
    let request = PlaybookRunRequest(
      key: key, project: URL(fileURLWithPath: copy.repositoryToplevel), trigger: .runNow, slot: nil, dayKey: "2026-10-01")
    Task.detached {
      _ = await PlaybookRun.run(request, steps: steps, control: PlaybookRunControl())
      ended.set(true)
    }
    let crashed = await waitUntil(seconds: 15) { steps.crashed.isOpen }
    XCTAssertTrue(crashed, "the fake CLI never reached its crash line")
    if !crashed { throw CrashTestError.noCrash }
    let root = try XCTUnwrap(try runningRecord()?.process)
    learned.append(root)
    return steps
  }

  private func sweep() async throws -> LaunchSweepResult {
    let outcome = try await LaunchSweep.runIfScheduler(
      folder: folder, copies: FakeCopies(), now: { Date(timeIntervalSince1970: 9_000) }, socketDirectory: sockets.path)
    guard case .swept(let lock, let result) = outcome else { throw CrashTestError.notSwept }
    lock.release()
    return result
  }

  /// What a crashed CommandOS leaves for a test that needs no CLI: a run in flight with this tree.
  private func leaveRunInFlight(runID: String, tree: RunProcessTree) throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    defer { lock.release() }
    let runs = PlaybookRunStore(folder: folder)
    try folder.makeFolders(upTo: try runs.runFolder(for: key, runID: runID))
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: key.repository, trigger: .runNow, slot: nil,
      startedAt: Date(timeIntervalSince1970: 1_000))
      .withCopy(PlaybookRunCopy(ownerID: UUID(), worktree: copy, status: .inUse, baseline: FakeRunSteps.clean))
    record.processTree = tree
    try runs.save(record, holding: lock)
  }

  private func runningRecord() throws -> PlaybookRunRecord? {
    PlaybookRunStore(folder: folder).runs(of: key).records.first { $0.isRunning }
  }

  private func savedRecord() throws -> PlaybookRunRecord? {
    PlaybookRunStore(folder: folder).runs(of: key).records.first
  }

  /// The process `pid` names now, remembered for tearDown.
  private func learn(_ pid: Int32) throws -> ProcessStartIdentity {
    let identity = try XCTUnwrap(ProcessStartIdentity.read(pid: pid), "process \(pid) is gone")
    learned.append(identity)
    return identity
  }

  private func script(_ name: String, _ text: String) throws -> String {
    let url = scratch.url(name)
    try scratch.write(text, to: url)
    return url.path
  }

  /// A shell loop that waits for `path` to exist, for at most 20 s.
  private func waitFor(_ path: String) -> String {
    "i=0; while [ ! -e '\(path)' ] && [ $i -lt 400 ]; do /bin/sleep 0.05; i=$((i+1)); done"
  }

  /// The pid a script wrote to `path` (written whole by a rename).
  private func pid(in path: String) async throws -> Int32 {
    let found = await waitUntil(seconds: 10) { FileManager.default.fileExists(atPath: path) }
    XCTAssertTrue(found, "no pid was written to \(path)")
    let text = try String(contentsOfFile: path, encoding: .utf8)
    return try XCTUnwrap(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
  }

  private func parent(of pid: Int32) -> Int32 {
    RunProcessReaper.info(of: pid).map { Int32(bitPattern: $0.pbi_ppid) } ?? -1
  }

  private func carriesTag(_ pid: Int32, tag: String? = nil) -> Bool {
    let entry = "COMMANDOS_AUDIT_RUN=\(tag ?? crashing?.launchedTag ?? "")"
    return ProcessTable.environment(of: pid)?.contains(entry) == true
  }

  private func spawn(_ path: String, _ arguments: [String], environment: [String], ownGroup: Bool) throws -> pid_t {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    if ownGroup {
      posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
      posix_spawnattr_setpgroup(&attributes, 0)
    }
    var pid: pid_t = 0
    let argv = ([path] + arguments).map { strdup($0) } + [nil]
    let envp = (environment + ["PATH=/usr/bin:/bin"]).map { strdup($0) } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    let status = posix_spawn(&pid, path, nil, &attributes, argv, envp)
    guard status == 0 else { throw CrashTestError.spawn(status) }
    return pid
  }

  private func reap(_ pid: pid_t) {
    kill(pid, SIGKILL)
    var status: Int32 = 0
    waitpid(pid, &status, 0)
  }

  private func waitUntil(seconds: TimeInterval = 5, _ condition: @escaping () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }
}

private enum CrashTestError: Error {
  case noCrash
  case notSwept
  case spawn(Int32)
}

/// Run steps for a crash: the real stores under the lock, a real copy folder, and a fake CLI
/// (`/bin/sh -c command`) under `BoundedProcess`, with the run's tagged environment
/// (`AuditEnvironment`). The CLI's stdout line `crash` stands in for CommandOS dying there: the lock
/// goes, as at exit, and the run's thread stops — no more looks at the tree, no stop, no kill, no
/// reap — until `resume` opens (at most 30 s).
final class CrashingAgentSteps: PlaybookRunSteps, @unchecked Sendable {
  static let crashLine = "crash"
  let live: LivePlaybookRunSteps
  let copy: CreatedWorktree
  let command: String
  let crashed = Gate()
  let resume = Gate()
  private let lock: SchedulerLockHandle
  private let state = NSLock()
  private var seenLines: [String] = []
  private var tag: String?

  init(lock: SchedulerLockHandle, key: PlaybookKey, copy: CreatedWorktree, command: String) {
    let launch = ProcessLaunchEnvironment(base: PB2bScratch.environment)
    live = LivePlaybookRunSteps(
      environment: PlaybookRunEnvironment(
        lock: lock, copies: GitPlaybookCopies(launchEnvironment: launch), launchEnvironment: launch, accounts: [],
        defaultClaudeConfigHome: nil),
      request: PlaybookRunRequest(
        key: key, project: URL(fileURLWithPath: copy.repositoryToplevel), trigger: .runNow, slot: nil, dayKey: "2026-10-01"),
      decide: { _, _ in .run(account: FakeRunSteps.account, model: "sonnet") })
    self.lock = lock
    self.copy = copy
    self.command = command
  }

  var lines: [String] { state.withLock { seenLines } }
  var launchedTag: String? { state.withLock { tag } }

  func now() -> Date { Date() }
  func readState() -> PlaybookStateReading { live.readState() }
  func updateState(_ change: @escaping @Sendable (PlaybookStates) throws -> PlaybookStates) throws {
    try live.updateState(change)
  }
  func readPlaybook() throws -> PlaybookDefinition { FakeRunSteps.playbook() }
  func decide(_ playbook: PlaybookDefinition, states: PlaybookStates) async -> GuardDecision {
    .run(account: FakeRunSteps.account, model: "sonnet")
  }
  func checkCLI(account: Subscription, model: String) async throws -> String { "2.1.286 (Claude Code)" }
  func makeRun(startedAt: Date) throws -> String { try live.makeRun(startedAt: startedAt) }
  func saveRun(_ record: PlaybookRunRecord) throws { try live.saveRun(record) }
  func saveFile(_ file: PlaybookRunOutputFile, _ data: Data, runID: String) throws {
    try live.saveFile(file, data, runID: runID)
  }
  func createCopy(beforeCreating: @escaping @Sendable (CreatedWorktree) async throws -> Void) async throws
    -> CreatedWorktree
  {
    try await beforeCreating(copy)
    return copy
  }
  func createLeftCopyBehind(_ error: Error) -> Bool { false }
  func lockCopy(_ copy: CreatedWorktree, owner: UUID) async throws {}
  func unlockCopy(_ copy: CreatedWorktree, owner: UUID) async throws {}
  func rollBackCopy(_ copy: CreatedWorktree) async throws {}
  func inspectCopy(_ copy: CreatedWorktree) async throws -> CopySnapshot { FakeRunSteps.clean }
  func missingTargets(_ targets: [String], in copy: CreatedWorktree) -> [String] { [] }
  func snapshotMemory(copy: CreatedWorktree, account: Subscription) -> MemorySnapshot { MemorySnapshot(stores: []) }
  func readLedger() throws -> FindingsLedger { .empty }
  func buildPrompt(_ playbook: PlaybookDefinition, commit: String, ledger: FindingsLedger) throws -> AuditPrompt {
    try AuditPrompt.build(playbook: playbook, commit: commit, referenceFiles: [], ledger: ledger)
  }
  func timeLimit(for playbook: PlaybookDefinition) -> TimeInterval { 40 }
  func saveLedger(_ ledger: FindingsLedger) throws {}

  func runAgent(
    _ launch: AgentLaunch, control: PlaybookRunControl, didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async throws -> AgentRunResult {
    state.withLock { tag = launch.environmentTag }
    let environment = try AuditEnvironment.claude(
      base: ["HOME": "/private/tmp", "PATH": "/usr/bin:/bin"], configHome: "/private/tmp/commandos-test/.claude",
      defaultConfigHome: "/private/tmp/commandos-test/.claude", launchDirectory: launch.launchDirectory,
      runTag: launch.environmentTag)
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command], environment: environment,
      workingDirectory: launch.launchDirectory, standardInput: Data(), inputEnd: .afterInput, timeout: 40,
      killGrace: AuditCommand.killGrace, stdoutLimit: 4_096, stderrLimit: 4_096)
    let result = await BoundedProcess().run(
      spec, control: control.process,
      hooks: BoundedProcessHooks(
        didStart: didStart,
        didReadLine: { [self] line in
          let text = String(decoding: line, as: UTF8.self)
          state.withLock { seenLines.append(text) }
          guard text == Self.crashLine else { return .proceed }
          crash()
          return .kill
        },
        didRecordDescendants: didRecordDescendants))
    return AgentRunResult(
      identity: result.identity, termination: result.termination, stop: result.stop, violation: nil, result: nil,
      log: Data())
  }

  /// On the run's thread: the lock goes, then the thread stops until the test is done.
  private func crash() {
    lock.release()
    crashed.open()
    let deadline = Date().addingTimeInterval(30)
    while !resume.isOpen, Date() < deadline { usleep(10_000) }
  }
}
