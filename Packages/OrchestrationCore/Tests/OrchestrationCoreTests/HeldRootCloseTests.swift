import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import XCTest
@testable import OrchestrationCore

/// lane-mark15 item 1 (review-mark5 R8 F1, R8-A): the root left for git has an end. git's own background helpers end with the old CLI; a CLI held for real git work is looked at
/// again quietly by the replaced pane's close, with a cap, and is never stopped (lane-mark16 item 2). Real trees and real git daemons in a /private/tmp repository
/// (`core.fsmonitor` only through `-c`); every daemon this starts is stopped by pid at the tear-down, and every wait is bounded.
final class HeldRootCloseTests: XCTestCase {
  private var scratch: URL!
  private var spawned: [pid_t] = []
  private var extra: [pid_t] = []
  private var holders: [Int32] = []
  private let agent = AgentRef(agentID: AgentID(), generation: .first)

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/hrc-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch.appendingPathComponent("repo"), withIntermediateDirectories: true)
    // The credential cache refuses a socket folder others can read.
    XCTAssertEqual(chmod(scratch.path, 0o700), 0)
  }

  override func tearDown() {
    for pid in extra { kill(pid, SIGKILL) }
    for pid in spawned {
      kill(pid, SIGKILL)
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }
    for fd in holders { close(fd) }
    usleep(200_000)
    // lane-mark16 item 7: also a `git` reading this test's fifos that no file recorded (a TERM trap that ran twice), by pid.
    TestGitSweep.endGits(readingUnder: scratch.path)
    try? FileManager.default.removeItem(at: scratch)
  }

  // MARK: git's helpers end with the old CLI (Chase's ruling, 2026-11-06)

  /// ⟲ review-mark5 R8-A, mutant "the root's wait counts git's helpers": the CLI's own `git status` with `core.fsmonitor=true` starts git's fsmonitor daemon, which stays in
  /// the CLI's group (ppid 1) until stopped. It held the old CLI for the whole wait, the agent's job was ended under a CLI left running, and the close never ended. Now the
  /// daemon is no git work: the CLI ends at once, the close goes on, and the kernel's hang-up of the CLI's group ends the daemon with it (measured: it dies on SIGHUP).
  func testAnFsmonitorDaemonInTheCLIsGroupEndsWithTheOldCLI() async throws {
    try runGit(["init", "-q"])
    try "x\n".write(to: scratch.appendingPathComponent("repo/a.txt"), atomically: true, encoding: .utf8)
    let (rootPID, job) = try ptyRoot(starting: "cd \"$0/repo\" && /usr/bin/git -c core.fsmonitor=true status --short > /dev/null 2>&1")
    let daemon = try XCTUnwrap(helper(inGroup: rootPID, "fsmonitor--daemon"), "no fsmonitor daemon in the CLI's group: \(String(describing: ProcessTable.members(ofGroup: rootPID)))")
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 5)
    let pane = try track(rootPID, in: processes)
    let started = BoundedProcess.awakeUptime()

    let report = await processes.endReport(pane, neverGit: .eachChild)

    XCTAssertLessThan(BoundedProcess.awakeUptime() - started, 4, "the end waited for the fsmonitor daemon")
    XCTAssertFalse(report.isRootLeft, "R8-A: git's fsmonitor daemon in the CLI's group left the old CLI running: \(report)")
    XCTAssertTrue(report.gits.isEmpty, "the daemon was taken for git: \(report)")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(rootPID) }, "the old CLI outlived its end")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(job) }, "the agent's job outlived the end")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(daemon) }, "the fsmonitor daemon outlived the old CLI")
    let isClosed = await bounded(seconds: 8) { await processes.endKeepingGit(pane) }
    XCTAssertTrue(isClosed, "R8-A3: the replaced pane's close (endKeepingGit) never ended")
  }

  /// ⟲ The same with git's credential-cache daemon (`git credential-cache store`, a socket in this test's folder, no credential of the owner's): the CLI ends at once, and the
  /// daemon with it.
  func testACredentialCacheDaemonInTheCLIsGroupEndsWithTheOldCLI() async throws {
    let store = "printf 'protocol=https\\nhost=example.invalid\\nusername=u\\npassword=p\\n\\n' | /usr/bin/git credential-cache --timeout=120 --socket \"$0/cc.sock\" store"
    let (rootPID, _) = try ptyRoot(starting: store)
    let daemon = try XCTUnwrap(helper(inGroup: rootPID, "credential-cache--daemon"), "no credential-cache daemon in the CLI's group")
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 5)
    let pane = try track(rootPID, in: processes)

    let report = await processes.endReport(pane, neverGit: .eachChild)

    XCTAssertFalse(report.isRootLeft, "git's credential-cache daemon left the old CLI running: \(report)")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(rootPID) }, "the old CLI outlived its end")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(daemon) }, "the credential-cache daemon outlived the old CLI")
  }

  // MARK: The close's quiet looks

  /// ⟲ lane-mark15 item 1 (d), mutant "an end per look"; lane-mark16 item 1, mutant "the looks back off"; lane-mark16 item 3, mutant "the close stops at the limit": a CLI
  /// held for its own `git`. The close looks again every 0.5 s of its clock and signals nothing; at its limit (3 s here) it writes one line for the system log and looks on.
  /// At 6 s of its clock the CLI still runs, never stopped, and git with it; then git ends, and one more end (the second on a thread of its own) ends the CLI.
  func testTheClosesLooksComeEveryHalfSecondAndGoOnPastTheLimitWithOneLogLine() async throws {
    let fifo = try makeFifo("c")
    let holder = try XCTUnwrap(holders.popLast())
    let (rootPID, _) = try ptyRoot(starting: "/usr/bin/git hash-object --stdin < \"$0/c\" > /dev/null 2>&1 & echo $! > \"$0/c.git.tmp\"; mv \"$0/c.git.tmp\" \"$0/c.git\"")
    let git = try XCTUnwrap(readPID(scratch.path + "/c.git"))
    extra.append(git)
    XCTAssertTrue(waitUntil(5) { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let polls = Recorder<TimeInterval>()
    let lines = Recorder<String>()
    let atSixSeconds = Recorder<String>()
    let ending = OnceCloser(holder)
    let wait = AgentPaneProcesses.HeldRootWait(
      limit: 3, sleep: { seconds in
        polls.add(seconds)
        if polls.values.count == 12 {
          // 6 s of the close's clock, past its limit: what runs now, then git's input ends.
          atSixSeconds.add("lines \(lines.values.count) running \(kill(rootPID, 0) == 0) stopped \(ProcessTable.isStopped(rootPID)) git \(kill(git, 0) == 0)")
          ending.close()
        }
        if ending.isClosed { try? await Task.sleep(nanoseconds: 20_000_000) } else { await Task.yield() }
      }, log: { lines.add($0) })
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.3, closeWait: wait)
    let pane = try track(rootPID, in: processes)

    let isDone = await bounded(seconds: 15) { await processes.endKeepingGit(pane) }
    ending.close()

    XCTAssertTrue(isDone, "the close never went on once git ended")
    XCTAssertEqual(atSixSeconds.values, ["lines 1 running true stopped false git true"], "R9-A2: at 6 s of the close's clock, past its 3 s limit")
    XCTAssertGreaterThanOrEqual(polls.values.count, 12, "the close stopped looking at its limit")
    XCTAssertTrue(polls.values.allSatisfy { $0 == 0.5 }, "\(polls.values.prefix(12))")
    XCTAssertEqual(lines.values.count, 1, "\(lines.values)")
    XCTAssertTrue(lines.values.first?.contains("git (pid \(git))") == true, "\(lines.values)")
    XCTAssertEqual(processes.ownThreadCount, 2, "a look ran an end on a thread of its own")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(rootPID) }, "the held CLI never ended once its git did")
    _ = fifo
  }

  /// ⟲ Mutants "the look never sees git end" and (lane-mark16 item 2) "the freeze is back": the same CLI on the real clock (0.2 s looks), with the agent's job J. While its
  /// `git` runs, the CLI runs on, never stopped, and J gets no signal. Once git ends, the next look finds none, and one more end ends the CLI and J: the close goes on.
  func testTheCloseFinishesAHeldCLIOnceItsGitEnds() async throws {
    _ = try makeFifo("e")
    let (rootPID, job) = try ptyRoot(starting: "/usr/bin/git hash-object --stdin < \"$0/e\" > /dev/null 2>&1 & echo $! > \"$0/e.git.tmp\"; mv \"$0/e.git.tmp\" \"$0/e.git\"")
    let git = try XCTUnwrap(readPID(scratch.path + "/e.git"))
    extra.append(git)
    XCTAssertTrue(waitUntil(5) { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.3, closeWait: .init(limit: 60, poll: 0.2))
    let pane = try track(rootPID, in: processes)
    let closing = Task { await processes.endKeepingGit(pane) }

    for _ in 0..<75 {
      XCTAssertFalse(ProcessTable.isStopped(rootPID), "the CLI held for its git was stopped")
      usleep(20_000)
    }
    XCTAssertTrue(isRunning(git), "the close reached git")
    XCTAssertTrue(isRunning(rootPID), "the close ended the CLI while its git ran")
    XCTAssertTrue(isRunning(job), "the close signalled the agent's job while the CLI's git ran")
    for fd in holders { close(fd) }
    holders = []

    let isDone = await bounded(seconds: 8) { await closing.value }
    XCTAssertTrue(isDone, "the close never went on once git ended")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(rootPID) }, "the held CLI never ended once its git did")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(job) }, "the agent's job outlived the close")
  }

  // MARK: Helpers

  /// A PTY session leader (`script` gives it one, as a pane's CLI has) with the agent's job (a session leader of its own) that runs `command` in its own group, then sleeps.
  /// Returns the root's pid and the job's.
  private func ptyRoot(starting command: String) throws -> (pid_t, pid_t) {
    let dir = scratch.path
    let script = "echo $$ > \"$0/root.tmp\"; mv \"$0/root.tmp\" \"$0/root\"; "
      + "/usr/bin/perl -e 'use POSIX; POSIX::setsid(); sleep 60' & echo $! > \"$0/job.tmp\"; mv \"$0/job.tmp\" \"$0/job\"; "
      + command + "; echo done > \"$0/status\"; exec /bin/sleep 60"
    _ = try spawn(["/usr/bin/script", "-q", "/dev/null", "/bin/sh", "-c", script, dir])
    XCTAssertTrue(waitUntil(10) { FileManager.default.fileExists(atPath: dir + "/status") }, "the CLI's command never ran")
    let rootPID = try XCTUnwrap(readPID(dir + "/root"))
    let job = try XCTUnwrap(readPID(dir + "/job"))
    extra += [rootPID, job]
    return (rootPID, job)
  }

  /// git's helper running `subcommand` in group `group`, waited for up to 10 s; it is stopped by pid at the tear-down.
  private func helper(inGroup group: pid_t, _ subcommand: String) -> pid_t? {
    var found: pid_t?
    _ = waitUntil(10) {
      found = ProcessTable.members(ofGroup: group)?.first { pid in
        ProcessTable.executableName(of: pid) == "git" && ProcessTable.arguments(of: pid)?.dropFirst().first == subcommand
      }
      return found != nil
    }
    if let found { extra.append(found) }
    return found
  }

  private func track(_ rootPID: pid_t, in processes: AgentPaneProcesses) throws -> UUID {
    let root = try XCTUnwrap(ProcessStartIdentity.read(pid: rootPID))
    let pane = UUID()
    XCTAssertTrue(processes.track(paneID: pane, agent: agent, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds)))
    processes.refreshAll()
    return pane
  }

  private func runGit(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = scratch.appendingPathComponent("repo")
    process.environment = ["PATH": "/usr/bin:/bin", "HOME": scratch.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
  }

  /// A fifo this test holds open for reading and writing, so a reader never sees its end until the test closes it.
  private func makeFifo(_ name: String) throws -> String {
    let path = scratch.appendingPathComponent(name).path
    XCTAssertEqual(mkfifo(path, 0o600), 0)
    // Close-on-exec: a spawned tree never holds the writer, so a reader sees the end once this test closes it.
    let fd = open(path, O_RDWR | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    holders.append(fd)
    return path
  }

  /// Runs `body` on a task of its own and looks every 20 ms, up to `seconds`, for its end, never awaiting it: a body that never ends (a close with no cap) fails the caller's
  /// assert by name, and never holds the suite, as a task group would (it waits for its children, cancelled or not).
  private func bounded(seconds: Double, _ body: @escaping @Sendable () async -> Void) async -> Bool {
    let done = EndFlag()
    Task.detached {
      await body()
      done.set()
    }
    let deadline = Date().addingTimeInterval(seconds)
    while !done.value, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
    return done.value
  }

  private func isZombie(_ pid: pid_t) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return false }
    return info.pbi_status == UInt32(SZOMB)
  }

  /// Alive and not a zombie.
  private func isRunning(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 && !isZombie(pid)
  }

  private func spawn(_ arguments: [String]) throws -> pid_t {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
    posix_spawnattr_setpgroup(&attributes, 0)
    var all = sigset_t()
    sigfillset(&all)
    posix_spawnattr_setsigdefault(&attributes, &all)
    var none = sigset_t()
    sigemptyset(&none)
    posix_spawnattr_setsigmask(&attributes, &none)
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), strdup("HOME=" + scratch.path), nil]
    defer { (argv + envp).forEach { free($0) } }
    var pid: pid_t = 0
    XCTAssertEqual(posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp), 0)
    spawned.append(pid)
    return pid
  }

  private func readPID(_ file: String) -> pid_t? {
    _ = waitUntil(5) { FileManager.default.fileExists(atPath: file) }
    return Int32(((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let rounds = Int(seconds / 0.02)
    for _ in 0..<rounds where !condition() { usleep(20_000) }
    return condition()
  }
}

/// Values added from any thread, read once a run is over.
private final class Recorder<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [Value] = []

  var values: [Value] { lock.withLock { stored } }
  func add(_ value: Value) { lock.withLock { stored.append(value) } }
}

/// One descriptor, closed once, from any thread.
private final class OnceCloser: @unchecked Sendable {
  private let lock = NSLock()
  private var descriptor: Int32?

  init(_ descriptor: Int32) { self.descriptor = descriptor }

  var isClosed: Bool { lock.withLock { descriptor == nil } }

  func close() {
    lock.withLock {
      if let descriptor { Darwin.close(descriptor) }
      descriptor = nil
    }
  }
}

/// Set once a bounded body has ended.
private final class EndFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var isSet = false

  var value: Bool { lock.withLock { isSet } }
  func set() { lock.withLock { isSet = true } }
}
