import Darwin
import XCTest
@testable import CommandOSShell

/// R36 (2026-10-07): a process that joins a run's process group after the run's SIGKILL went through
/// the group still dies before the reap. A process that is inside fork() when the SIGKILL lands
/// finishes the fork before it dies, and its new child joins the group too late for that kill (fake
/// CLIs left 30 s orphans this way, 2026-10-03). That fork is a race; these tests make the late member
/// exact instead: they spawn it into the run's group at a chosen moment (posix_spawn with
/// SETPGROUP — the run's child is in this test's session, so its group takes members from here). Each
/// late member is this test's own child, so the test kills and reaps every one it started.
final class BoundedProcessLateForkTests: XCTestCase {
  private let temporary = URL(fileURLWithPath: NSTemporaryDirectory())

  /// A CLI that prints one line and waits; the line hook kills it on that line, as a watcher does.
  private func killedOnFirstLine() -> BoundedProcessSpec {
    BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo ready; exec /bin/sleep 30"],
      environment: ["PATH": "/usr/bin:/bin"], workingDirectory: temporary, standardInput: Data(), inputEnd: .afterInput,
      timeout: 20, killGrace: 10, stdoutLimit: 4_096, stderrLimit: 4_096)
  }

  private let killOnFirstLine = BoundedProcessHooks(didReadLine: { _ in .kill })

  /// A runner that hands each final-sweep pass to `didSweep`.
  private func sweepWatching(_ didSweep: @escaping @Sendable (ProcessStartIdentity) -> Void) -> BoundedProcess {
    BoundedProcess(uptime: BoundedProcess.awakeUptime, didResume: { _ in }, didSweep: didSweep)
  }

  // MARK: - The run

  /// ⟲ A member that joins the group after every kill the run sends before `willReap` — what a late
  /// fork leaves: a dead leader that is not reaped yet, and a live member — is killed before the reap.
  func testAProcessThatJoinsTheGroupAfterTheKillDiesBeforeTheReap() throws {
    let late = Sleepers()
    defer { late.killAndReapAll() }
    let hooks = BoundedProcessHooks(
      didReadLine: { _ in .kill },
      willReap: { identity in late.spawn(intoGroup: identity.pid) })

    let result = try XCTUnwrap(runOnThread(killedOnFirstLine(), hooks: hooks, limit: 15))

    XCTAssertEqual(result.stop, .hookKilled)
    let member = try XCTUnwrap(late.all.first, "no process joined the group — the test is void")
    XCTAssertEqual(member.group, result.processID, "the late process is not in the run's group — the test is void")
    XCTAssertTrue(Sleepers.endsSoon(member.pid), "a process that joined the group after the kill outlived the run")
  }

  /// ⟲ A member that joins right after the sweep's first SIGKILL pass dies too: the sweep goes on while
  /// anything in the group is alive. A single extra kill before the reap would miss it.
  func testAProcessThatJoinsDuringTheSweepDiesBeforeTheReap() throws {
    let late = Sleepers()
    defer { late.killAndReapAll() }
    let passes = SweepPasses()
    let process = sweepWatching { identity in
      if passes.count() == 1 { late.spawn(intoGroup: identity.pid) }
    }

    let result = try XCTUnwrap(runOnThread(killedOnFirstLine(), hooks: killOnFirstLine, process: process, limit: 15))

    XCTAssertEqual(result.stop, .hookKilled)
    let member = try XCTUnwrap(late.all.first, "no process joined the group — the test is void")
    XCTAssertEqual(member.group, result.processID, "the late process is not in the run's group — the test is void")
    XCTAssertTrue(Sleepers.endsSoon(member.pid), "a process that joined the group during the sweep outlived the run")
  }

  /// ⟲ The sweep is bounded: a group that gains a new member after every pass (a fork that never
  /// stops) holds the run up for `killSweepBudget`, not for good. The test stops adding members after
  /// 200 passes, so a sweep with no bound ends too — later, and only after 200 passes.
  func testTheSweepStopsAtItsBudget() throws {
    let late = Sleepers()
    defer { late.killAndReapAll() }
    let passes = SweepPasses()
    let process = sweepWatching { identity in
      if passes.count() <= 200 { late.spawn(intoGroup: identity.pid) }
    }

    let result = try XCTUnwrap(runOnThread(killedOnFirstLine(), hooks: killOnFirstLine, process: process, limit: 30))

    XCTAssertEqual(result.stop, .hookKilled)
    XCTAssertGreaterThan(passes.total, 2, "the sweep never went on — the test is void")
    XCTAssertLessThan(passes.total, 200, "the sweep ran until the members stopped coming")
    XCTAssertLessThan(passes.span, BoundedProcess.killSweepBudget + 0.5, "the sweep ran past its budget")
  }

  /// ⟲ A run that leaves nothing alive is swept once: the sweep does not wait out its budget when
  /// only the dead child, a zombie, is left in its group.
  func testARunWithNothingLeftIsSweptOnce() throws {
    let passes = SweepPasses()
    let process = sweepWatching { _ in _ = passes.count() }
    let echo = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/bin/echo"), arguments: ["out"], environment: [:],
      workingDirectory: temporary, standardInput: Data(), inputEnd: .afterInput, timeout: 5, killGrace: 1,
      stdoutLimit: 4_096, stderrLimit: 4_096)

    let result = try XCTUnwrap(runOnThread(echo, hooks: BoundedProcessHooks(), process: process, limit: 10))

    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(passes.total, 1)
  }

  // MARK: - What counts as alive

  /// ⟲ A process that has exited is not alive, though its zombie is still present; neither is a pid
  /// read with another start time.
  func testAZombieOrAReusedPIDIsNotAlive() throws {
    let processes = Sleepers()
    defer { processes.killAndReapAll() }
    let pid = try XCTUnwrap(processes.spawn(intoGroup: nil))
    let live = try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
    let stranger = ProcessStartIdentity(
      pid: pid, processGroupID: live.processGroupID, startMicroseconds: live.startMicroseconds - 1)

    XCTAssertTrue(live.isAlive)
    XCTAssertFalse(stranger.isAlive)
    try processes.kill(pid)
    XCTAssertTrue(live.isStillPresent, "the zombie is gone — the test is void")
    XCTAssertFalse(live.isAlive)
  }

  /// ⟲ The tree is alive while anything its signals reach is: a member of the root's group (with the
  /// root itself a zombie), a recorded descendant in no group of its own, or a member of a group that
  /// a recorded zombie leads. Each case alone keeps it alive, and zombies alone never do.
  func testTheTreeIsAliveWhileAnythingItSignalsIs() throws {
    let processes = Sleepers()
    defer { processes.killAndReapAll() }
    let root = try XCTUnwrap(processes.spawn(intoGroup: 0))
    let rootMember = try XCTUnwrap(processes.spawn(intoGroup: root))
    let inThisTestsGroup = try XCTUnwrap(processes.spawn(intoGroup: nil))
    let leader = try XCTUnwrap(processes.spawn(intoGroup: 0))
    let leaderMember = try XCTUnwrap(processes.spawn(intoGroup: leader))
    let identities = try [root, inThisTestsGroup, leader].map { try XCTUnwrap(ProcessStartIdentity.read(pid: $0)) }
    func tree(recording recorded: [ProcessStartIdentity]) -> ProcessTreeTracker {
      ProcessTreeTracker(root: identities[0], recorded: recorded, children: { _ in [] })
    }
    try processes.kill(root)
    try processes.kill(leader)

    XCTAssertTrue(tree(recording: []).isAnyAlive, "a live member of the root's group")
    try processes.kill(rootMember)
    XCTAssertFalse(tree(recording: []).isAnyAlive, "a group of zombies")

    XCTAssertTrue(tree(recording: [identities[1]]).isAnyAlive, "a live recorded descendant")
    try processes.kill(inThisTestsGroup)
    XCTAssertFalse(tree(recording: [identities[1]]).isAnyAlive, "a recorded zombie")

    XCTAssertTrue(tree(recording: [identities[2]]).isAnyAlive, "a live member of a recorded zombie's group")
    try processes.kill(leaderMember)
    XCTAssertFalse(tree(recording: [identities[2]]).isAnyAlive, "a recorded zombie's group of zombies")
  }

  /// ⟲ A recorded descendant that has become another user — it ran a setuid-root binary, as sudo
  /// is — is not alive for the sweep, though it still runs: it can't be read, so its start time can't
  /// be checked and the sweep never signals it. Waiting on it would only spend the sweep's budget.
  func testADescendantThatBecameAnotherUserIsNotAlive() throws {
    let processes = Sleepers()
    defer { processes.killAndReapAll() }
    let root = try XCTUnwrap(processes.spawn(intoGroup: 0))
    let rootIdentity = try XCTUnwrap(ProcessStartIdentity.read(pid: root))
    try processes.kill(root)
    // Stops itself before the exec, so its start time is read while it is still this user's.
    let topWhenWoken = "kill -STOP $$; exec /usr/bin/top -l 0 -s 1 -n 0 >/dev/null"
    let descendant = try XCTUnwrap(processes.spawn(intoGroup: nil, running: ["/bin/sh", "-c", topWhenWoken]))
    XCTAssertTrue(Sleepers.stopsSoon(descendant), "the shell never stopped — the test is void")
    let recorded = try XCTUnwrap(ProcessStartIdentity.read(pid: descendant))
    let tree = ProcessTreeTracker(root: rootIdentity, recorded: [recorded], children: { _ in [] })
    XCTAssertTrue(tree.isAnyAlive, "a stopped descendant of this user")

    kill(descendant, SIGCONT)

    XCTAssertTrue(Sleepers.becomesUnreadableSoon(descendant), "top never ran as root — the test is void")
    XCTAssertFalse(Sleepers.endsSoon(descendant, within: 0), "top ended — the test is void")
    XCTAssertFalse(tree.isAnyAlive, "a descendant that became root held the sweep up")
  }

  // MARK: - Helpers

  private func runOnThread(
    _ spec: BoundedProcessSpec, hooks: BoundedProcessHooks, process: BoundedProcess = BoundedProcess(),
    limit: TimeInterval
  ) -> BoundedProcessResult? {
    let box = LateForkResultBox()
    let done = expectation(description: "run returned")
    Thread.detachNewThread {
      box.set(process.runBlocking(spec, control: BoundedProcessControl(), hooks: hooks))
      done.fulfill()
    }
    guard XCTWaiter().wait(for: [done], timeout: limit) == .completed else { return nil }
    return box.value
  }
}

/// Processes a test started, `/bin/sleep 30` unless it names another command: its own children, each
/// with the group it was in right after its spawn. Each is killed and reaped at the end, so none
/// outlives the test.
private final class Sleepers: @unchecked Sendable {
  struct Sleeper {
    let pid: pid_t
    let group: Int32?
  }

  private let lock = NSLock()
  private var sleepers: [Sleeper] = []

  var all: [Sleeper] { lock.withLock { sleepers } }

  /// `group`: nil keeps this test's group, 0 makes a new group the sleeper leads, any other value is
  /// the group it joins. Returns nil, with nothing started, when the spawn fails.
  @discardableResult
  func spawn(intoGroup group: pid_t?, running command: [String] = ["/bin/sleep", "30"]) -> pid_t? {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    if let group {
      posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
      posix_spawnattr_setpgroup(&attributes, group)
    }
    let argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    guard posix_spawn(&pid, command[0], nil, &attributes, argv, nil) == 0 else { return nil }
    let sleeper = Sleeper(pid: pid, group: ProcessStartIdentity.read(pid: pid)?.processGroupID)
    lock.withLock { sleepers.append(sleeper) }
    return pid
  }

  /// SIGKILL, then wait until it is a zombie, which this test reaps at the end.
  func kill(_ pid: pid_t) throws {
    Darwin.kill(pid, SIGKILL)
    guard Self.endsSoon(pid) else { throw SleeperError.didNotEnd(pid) }
  }

  /// SIGKILL and reap every sleeper: each is this process's child, so its pid is still its own.
  func killAndReapAll() {
    for sleeper in all {
      Darwin.kill(sleeper.pid, SIGKILL)
      var status: Int32 = 0
      while waitpid(sleeper.pid, &status, 0) == -1, errno == EINTR {}
    }
  }

  /// Ended (a zombie this test has not reaped yet) within `seconds`.
  static func endsSoon(_ pid: pid_t, within seconds: TimeInterval = 2) -> Bool {
    waitSoon(seconds) { hasEnded(pid) }
  }

  /// Stopped by a signal within 2 s.
  static func stopsSoon(_ pid: pid_t) -> Bool {
    waitSoon(2) { reports(pid, WSTOPPED, [CLD_STOPPED]) }
  }

  /// No longer readable by this user (it runs as another one) within 2 s.
  static func becomesUnreadableSoon(_ pid: pid_t) -> Bool {
    waitSoon(2) { ProcessStartIdentity.read(pid: pid) == nil }
  }

  private static func waitSoon(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
    for _ in 0..<Int(seconds / 0.05) where !condition() { usleep(50_000) }
    return condition()
  }

  private static func hasEnded(_ pid: pid_t) -> Bool {
    reports(pid, WEXITED, [CLD_EXITED, CLD_KILLED, CLD_DUMPED])
  }

  /// `waitid` reports `pid` with one of `codes`, and leaves it waitable.
  private static func reports(_ pid: pid_t, _ options: Int32, _ codes: [Int32]) -> Bool {
    var info = siginfo_t()
    return waitid(P_PID, id_t(pid), &info, options | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
      && codes.contains(info.si_code)
  }

  enum SleeperError: Error {
    case didNotEnd(pid_t)
  }
}

/// Counts the final sweep's passes, and the time from the first to the last.
private final class SweepPasses: @unchecked Sendable {
  private let lock = NSLock()
  private var passes = 0
  private var first: TimeInterval?
  private var last: TimeInterval?

  /// Notes one pass; returns its number, from 1.
  func count() -> Int {
    let now = BoundedProcess.awakeUptime()
    return lock.withLock {
      passes += 1
      if first == nil { first = now }
      last = now
      return passes
    }
  }

  var total: Int { lock.withLock { passes } }
  var span: TimeInterval { lock.withLock { (last ?? 0) - (first ?? 0) } }
}

private final class LateForkResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: BoundedProcessResult?

  func set(_ result: BoundedProcessResult) { lock.withLock { stored = result } }
  var value: BoundedProcessResult? { lock.withLock { stored } }
}
