import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import XCTest
@testable import OrchestrationCore

/// lane-mark16 item 1 (review-mark6 R9 F1, headed-mark7 R3): a CLI held for a `git` ends within about a second of that `git`'s end. The close looks every 0.5 s, with no
/// back-off: with looks 1, 2, 4 … 30 s apart, a CLI left running ran on, unsignalled, for up to 30 s after its `git` ended, and a fresh CLI ran its kickoff turn in that time.
/// lane-mark16 item 3 (R9 F3): the same past the close's limit, which ends only its log line.
/// Real trees: every `git` reads a fifo this test holds open (close-on-exec; every spawn closes the test's other descriptors), so it ends only when the test closes it, by a
/// signal, or at the tear-down, which ends every process the test started by pid. Every wait is bounded.
final class HeldRootLooksTests: XCTestCase {
  private var scratch: URL!
  private var spawned: [pid_t] = []
  private var extra: [pid_t] = []
  private var holders: [Int32] = []
  private let agent = AgentRef(agentID: AgentID(), generation: .first)
  private let paneID = UUID()

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/hrl-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDown() {
    for pid in extra { kill(pid, SIGCONT); kill(pid, SIGKILL) }
    for pid in spawned {
      kill(pid, SIGCONT)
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

  /// ⟲ review-mark6 testR9A, mutant "the close's looks back off": the CLI's hook H (a session leader whose stdout the CLI reads, as Claude reads its hooks' output) runs `git`,
  /// and the agent's job J runs beside it. Discard's order (an end with no wait for git, then the close) and retire's (an end that waits a moment, then the close): the CLI is
  /// held, with nothing of it signalled while git runs. git ends 3.6 s into the close, between two looks of the old back-off (3 s, 7 s): the CLI ends within a second of it.
  func testACLIHeldForItsHooksGitEndsWithinASecondOfIt() async throws {
    for (order, rootGitWait) in [("discard", 0.0), ("retire", 0.3)] {
      let fifo = try makeFifo("a-\(order)")
      let out = scratch.appendingPathComponent("a-\(order).pids").path
      let root = try spawnRoot(Self.hookGitScript, fifo, out)
      let pids = try XCTUnwrap(waitForPIDs(in: out, count: 3), "(\(order)) the tree never started")
      let (git, job) = (pids[0], pids[1])
      extra += [root.pid] + pids
      XCTAssertTrue(waitUntil(5) { ProcessTable.executableName(of: git) == "git" }, "(\(order)) git never started")
      let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.3)
      XCTAssertTrue(processes.track(paneID: paneID, agent: agent, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds)))
      processes.refreshAll()

      let first = await processes.endReport(paneID, neverGit: .eachChild, rootGitWait: rootGitWait)
      XCTAssertTrue(first.isRootLeft, "(\(order)) \(first)")
      let started = BoundedProcess.awakeUptime()
      let pane = paneID
      let closing = Task.detached { [processes] in await processes.endKeepingGit(pane) }
      while BoundedProcess.awakeUptime() - started < 3.6 { usleep(50_000) }
      XCTAssertTrue(isRunning(root.pid), "(\(order)) the CLI ended while its git ran")
      XCTAssertFalse(FileManager.default.fileExists(atPath: out + ".term"), "(\(order)) the agent's job got a signal while the CLI was held")

      closeHolders()
      XCTAssertTrue(waitUntil(5) { !self.isRunning(git) }, "(\(order)) git never ended at the end of its input")
      let gitEnded = BoundedProcess.awakeUptime()
      XCTAssertTrue(waitUntil(10) { !self.isRunning(root.pid) }, "(\(order)) the CLI never ended")
      let ran = BoundedProcess.awakeUptime() - gitEnded
      print("lane-mark16 measured (\(order)): the held CLI ended \(ran) s after its git")
      XCTAssertLessThanOrEqual(ran, 1, "(\(order)) R9-A: the CLI held for git ran on \(ran) s after git ended")
      XCTAssertTrue(waitUntil(5) { !self.isRunning(job) }, "(\(order)) the agent's job outlived the close")
      _ = await closing.value
      processes.forget(paneID)
      _ = fifo
    }
  }

  /// ⟲ headed-mark7 R3 (live on e1560152), mutant "the close's looks back off": a rollback after the launch discards the fresh CLI while its kickoff UserPromptSubmit hook H
  /// runs `git` (git's stdout is H's, a socket whose other end the CLI holds). The CLI is held, nothing of it signalled. When git ends, H ends, and the CLI (reading H to its
  /// end) starts its kickoff turn: a tool that writes a file 1.5 s later. Live, the slow look let that turn run. Now the CLI ends within a second of H, and no tool runs.
  func testADiscardedCLIEndsBeforeItsKickoffTurnRunsATool() async throws {
    let fifo = try makeFifo("k")
    let out = scratch.appendingPathComponent("k.pids").path
    let root = try spawnRoot(Self.kickoffHookScript, fifo, out)
    let pids = try XCTUnwrap(waitForPIDs(in: out, count: 2), "the tree never started")
    let (git, hook) = (pids[0], pids[1])
    extra += [root.pid] + pids
    XCTAssertTrue(waitUntil(5) { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.3)
    XCTAssertTrue(processes.track(paneID: paneID, agent: agent, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds)))
    processes.refreshAll()

    // Discard: an end with no wait for git, then the close on a task of its own.
    let first = await processes.endReport(paneID, neverGit: .eachChild, rootGitWait: 0)
    XCTAssertTrue(first.isRootLeft, "\(first)")
    let started = BoundedProcess.awakeUptime()
    let pane = paneID
    let closing = Task.detached { [processes] in await processes.endKeepingGit(pane) }
    // Past the old back-off's look at 3 s; its next is at 7 s.
    while BoundedProcess.awakeUptime() - started < 3.8 { usleep(50_000) }
    XCTAssertTrue(isRunning(hook), "the hook ended while its git ran")
    XCTAssertTrue(isRunning(root.pid), "the fresh CLI ended while its hook's git ran")

    closeHolders()
    XCTAssertTrue(waitUntil(5) { !self.isRunning(hook) }, "the hook never ended once its git did")
    let hookEnded = BoundedProcess.awakeUptime()
    XCTAssertTrue(waitUntil(10) { !self.isRunning(root.pid) }, "the fresh CLI never ended")
    let ran = BoundedProcess.awakeUptime() - hookEnded
    print("lane-mark16 measured (R3): the discarded CLI ended \(ran) s after its hook")
    XCTAssertLessThanOrEqual(ran, 1, "R3: the discarded CLI ran on \(ran) s after its kickoff hook ended")
    usleep(2_500_000)
    XCTAssertFalse(FileManager.default.fileExists(atPath: out + ".tool"), "R3: the discarded CLI ran its kickoff turn's tool after its hook ended")
    _ = await closing.value
    _ = fifo
  }

  // MARK: Past the limit (lane-mark16 item 3)

  /// ⟲ review-mark6 testR9A2, mutant "the close stops at the limit": the same CLI, with a 1 s limit on the real clock. Past it, the close writes one line for the system log
  /// and looks on: the CLI still runs, unsignalled, with the close still waiting on it (so its caller still holds the pane). Then git ends, and the CLI ends within a second.
  func testACLIHeldPastTheLimitEndsWithinASecondOfItsGit() async throws {
    let fifo = try makeFifo("p")
    let out = scratch.appendingPathComponent("p.pids").path
    let root = try spawnRoot(Self.hookGitScript, fifo, out)
    let pids = try XCTUnwrap(waitForPIDs(in: out, count: 3), "the tree never started")
    let (git, job) = (pids[0], pids[1])
    extra += [root.pid] + pids
    XCTAssertTrue(waitUntil(5) { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let lines = Lines()
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.3, closeWait: .init(limit: 1, log: { lines.add($0) }))
    XCTAssertTrue(processes.track(paneID: paneID, agent: agent, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds)))
    processes.refreshAll()
    let done = Flag()
    let pane = paneID
    Task.detached { [processes] in
      await processes.endKeepingGit(pane)
      done.set()
    }

    usleep(2_500_000)
    XCTAssertEqual(lines.values.count, 1, "\(lines.values)")
    XCTAssertTrue(lines.values.first?.contains("git (pid \(git))") == true, "\(lines.values)")
    XCTAssertFalse(done.value, "R9-A2: the close stopped at its limit, with the CLI still held")
    XCTAssertTrue(isRunning(root.pid), "the CLI ended while its git ran")
    XCTAssertFalse(FileManager.default.fileExists(atPath: out + ".term"), "the agent's job got a signal while the CLI was held")

    closeHolders()
    XCTAssertTrue(waitUntil(5) { !self.isRunning(git) }, "git never ended at the end of its input")
    let gitEnded = BoundedProcess.awakeUptime()
    XCTAssertTrue(waitUntil(10) { !self.isRunning(root.pid) }, "R9-A2: the CLI held past the limit never ended once its git did")
    let ran = BoundedProcess.awakeUptime() - gitEnded
    print("lane-mark16 measured (past the limit): the held CLI ended \(ran) s after its git")
    XCTAssertLessThanOrEqual(ran, 1, "R9-A2: the CLI held past the limit ran on \(ran) s after git ended")
    XCTAssertTrue(waitUntil(5) { !self.isRunning(job) }, "the agent's job outlived the close")
    XCTAssertTrue(waitUntil(5) { done.value }, "the close never returned once the CLI ended")
    XCTAssertEqual(lines.values.count, 1, "\(lines.values)")
    _ = fifo
  }

  /// ⟲ Mutant "the close stops at the limit", the quit path (review-mark6 R9 F3: the registry keeps a detached pane only weakly, so a close that returned let the app's quit
  /// miss it): past the limit the close still waits on the held CLI, so its caller still holds the pane. The app's quit then ends that pane's CLI (here as the quit's teardown
  /// does: SIGHUP to its group, then SIGKILL), and the close returns at its next look, sending nothing to the `git` the CLI left.
  func testTheAppsQuitEndsACLIHeldPastTheLimitAndTheCloseReturns() async throws {
    let fifo = try makeFifo("q")
    let out = scratch.appendingPathComponent("q.pids").path
    let root = try spawnRoot(Self.hookGitScript, fifo, out)
    let pids = try XCTUnwrap(waitForPIDs(in: out, count: 3), "the tree never started")
    let git = pids[0]
    extra += [root.pid] + pids
    XCTAssertTrue(waitUntil(5) { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.3, closeWait: .init(limit: 1, log: { _ in }))
    XCTAssertTrue(processes.track(paneID: paneID, agent: agent, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds)))
    processes.refreshAll()
    let done = Flag()
    let pane = paneID
    Task.detached { [processes] in
      await processes.endKeepingGit(pane)
      done.set()
    }

    usleep(2_000_000)
    XCTAssertFalse(done.value, "the close stopped at its limit: its caller no longer holds the pane, and the app's quit can miss it")
    XCTAssertTrue(isRunning(root.pid), "the CLI ended while its git ran")

    // The quit's teardown of that pane; the pane's read loop reaps its CLI.
    killpg(root.pid, SIGHUP)
    kill(root.pid, SIGKILL)
    var status: Int32 = 0
    waitpid(root.pid, &status, 0)
    spawned.removeAll { $0 == root.pid }
    XCTAssertTrue(waitUntil(5) { done.value }, "the close never returned once the quit ended the held CLI")
    XCTAssertTrue(isRunning(git), "the close ended the git the quit's CLI left")
    _ = fifo
  }

  // MARK: Helpers

  /// The CLI: a hook H (a session leader whose stdout is a pipe the CLI keeps) running `git cat-file --batch` on the fifo `$ARGV[0]`, git's stdout a pipe H keeps; and the
  /// agent's job J, a session leader whose TERM trap writes `$ARGV[1].term`. Writes "G J H" to `$ARGV[1]`. (review-mark6's R9-A tree.)
  private static let hookGitScript = #"""
    my ($fifo, $out) = @ARGV;
    pipe(my $keep, my $give) or die;
    pipe(my $gr, my $gw) or die;
    my $h = fork();
    if ($h == 0) {
      POSIX::setsid(); close $keep; open(STDOUT, '>&', $give) or POSIX::_exit(125);
      my $c = fork();
      if ($c == 0) { close $gr; open(STDIN, '<', $fifo) or POSIX::_exit(126); open(STDOUT, '>&', $gw) or POSIX::_exit(125); exec('/usr/bin/git', 'cat-file', '--batch'); POSIX::_exit(127); }
      close $gw; open(my $f, '>', "$out.git"); print $f "$c"; close $f;
      sleep 1 while 1;
    }
    close $gr; close $gw; close $give;
    for (1..250) { last if -e "$out.git"; select(undef, undef, undef, 0.02); }
    open(my $r, '<', "$out.git"); my $g = <$r>; close $r; chomp $g;
    my $j = fork();
    if ($j == 0) { POSIX::setsid(); $SIG{TERM} = sub { open(my $f, '>', "$out.term"); close $f; POSIX::_exit(0); }; sleep 1 while 1; }
    open(my $f, '>', "$out.tmp"); print $f "$g $j $h"; close $f; rename("$out.tmp", $out);
    ready(); sleep 120;
    """#

  /// The fresh CLI: its kickoff hook H, a session leader whose stdout is a socket pair's end (the CLI keeps the other), runs `git cat-file --batch` on the fifo `$ARGV[0]` with
  /// that stdout, waits for it, and ends. The CLI reads H to its end, then runs its turn: a tool that writes `$ARGV[1].tool` 1.5 s later. Writes "G H" to `$ARGV[1]`.
  private static let kickoffHookScript = #"""
    use Socket;
    my ($fifo, $out) = @ARGV;
    socketpair(my $keep, my $give, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die;
    my $h = fork();
    if ($h == 0) {
      POSIX::setsid(); close $keep; open(STDOUT, '>&', $give) or POSIX::_exit(125); close $give;
      my $c = fork();
      if ($c == 0) { open(STDIN, '<', $fifo) or POSIX::_exit(126); exec('/usr/bin/git', 'cat-file', '--batch'); POSIX::_exit(127); }
      open(my $f, '>', "$out.git"); print $f "$c"; close $f;
      waitpid($c, 0);
      POSIX::_exit(0);
    }
    close $give;
    for (1..250) { last if -e "$out.git"; select(undef, undef, undef, 0.02); }
    open(my $r, '<', "$out.git"); my $g = <$r>; close $r; chomp $g;
    open(my $f, '>', "$out.tmp"); print $f "$g $h"; close $f; rename("$out.tmp", $out);
    ready();
    my $buf;
    while (sysread($keep, $buf, 4096)) {}
    my $t = fork();
    if ($t == 0) { select(undef, undef, undef, 1.5); open(my $m, '>', "$out.tool"); close $m; POSIX::_exit(0); }
    sleep 120;
    """#

  /// A fifo this test holds open for reading and writing, close-on-exec, so a reader sees its end only when the test closes it.
  private func makeFifo(_ name: String) throws -> String {
    let path = scratch.appendingPathComponent(name).path
    XCTAssertEqual(mkfifo(path, 0o600), 0)
    let fd = open(path, O_RDWR | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    holders.append(fd)
    return path
  }

  private func closeHolders() {
    for fd in holders { close(fd) }
    holders = []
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

  private func spawnRoot(_ body: String, _ arguments: String...) throws -> ProcessStartIdentity {
    let ready = scratch.appendingPathComponent("ready-\(UUID().uuidString)").path
    let script = "use POSIX; sub ready { open(my $r, '>', '\(ready)'); close $r } " + body
    let pid = try spawn(["/usr/bin/perl", "-e", script] + arguments)
    XCTAssertTrue(waitUntil(5) { FileManager.default.fileExists(atPath: ready) }, "the root never got ready")
    return try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
  }

  /// A child of this test in a group of its own, default signal handling, /dev/null for its standard descriptors and none of the test's others (close-on-exec by default).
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

  private func waitForPIDs(in file: String, count: Int) -> [pid_t]? {
    _ = waitUntil(5) { FileManager.default.fileExists(atPath: file) }
    let pids = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return pids.count == count ? pids : nil
  }

  private func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let rounds = Int(seconds / 0.02)
    for _ in 0..<rounds where !condition() { usleep(20_000) }
    return condition()
  }
}

/// Lines added from any thread.
private final class Lines: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String] = []

  var values: [String] { lock.withLock { stored } }
  func add(_ value: String) { lock.withLock { stored.append(value) } }
}

/// Set once, from any thread.
private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var isSet = false

  var value: Bool { lock.withLock { isSet } }
  func set() { lock.withLock { isSet = true } }
}
