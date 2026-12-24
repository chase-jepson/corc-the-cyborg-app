import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark14 items 3, 5 and 6 through `AgentPaneProcesses`, as the App's launcher ends a pane: the CLI is left running while a `git` runs where its end would reach it, the
/// pane's close waits for that (`endKeepingGit`), the report says what was left, and launch recovery of a CLI that ended signals nothing of what it left. Real trees: every `git`
/// reads a fifo this test holds open, so it ends only by a signal or at the tear-down. Every wait is bounded.
final class RetireKeepsGitTests: XCTestCase {
  private var scratch: URL!
  private var spawned: [pid_t] = []
  private var extra: [pid_t] = []
  private var holders: [Int32] = []
  private let agent = AgentRef(agentID: AgentID(), generation: .first)

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/rkg-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDown() {
    for pid in extra { kill(pid, SIGKILL) }
    for pid in spawned {
      kill(pid, SIGKILL)
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }
    for fd in holders { close(fd) }
    // lane-mark16 item 7: also a `git` reading this test's fifos that no file recorded (a TERM trap that ran twice), by pid.
    TestGitSweep.endGits(readingUnder: scratch.path)
    try? FileManager.default.removeItem(at: scratch)
  }

  /// ⟲ lane-mark14 items 3 and 6, mutant "the close's end goes once": the App's close of a retired predecessor (and a discard) ends the pane's tree as retire does, and while the
  /// CLI, a PTY session leader, is left running for its own `git`, it tries again after each wait; only then may the pane's teardown run. Here two waits pass with git alive and
  /// the CLI running; once git ends, the CLI ends and the close goes on.
  func testThePanesCloseWaitsWhileTheCLIIsLeftForItsGit() async throws {
    let (root, git) = try ptyRootWithOwnGit("k")
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.4)
    let pane = UUID()
    XCTAssertTrue(processes.track(paneID: pane, agent: agent, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds)))
    let closed = Task { await processes.endKeepingGit(pane) }

    try await Task.sleep(nanoseconds: 1_500_000_000)
    XCTAssertTrue(isRunning(git), "the close's end hung up the CLI's git")
    XCTAssertTrue(processes.isRootRunning(ofPane: pane), "the CLI was signalled while its git ran")

    kill(git, SIGKILL)
    let isDone = await bounded(seconds: 8) { await closed.value }
    XCTAssertTrue(isDone, "the close never went on once git ended")
    XCTAssertFalse(processes.isRootRunning(ofPane: pane), "the CLI outlived its close once its git ended")
  }

  /// ⟲ lane-mark14 item 5, mutant "the report drops what was left": retire's end reports the target it left for a `git` under it. That `git` is in the CLI's recorded tree, so
  /// the CLI is held, and nothing of it is signalled while git runs (lane-mark16 item 2): the agent's job runs on, and the report names nothing as ended. Once git ends, the
  /// next end ends the rest and reports what it signalled. The run builds its stopped note from that.
  func testRetiresReportNamesWhatItLeftForGit() async throws {
    let fifo = try makeFifo("r")
    let pidFile = scratch.appendingPathComponent("r.pids").path
    // The CLI: a `sleep` (the agent's job) and a hook H, a session leader whose child is `git`.
    let body = #"""
      my $a = fork();
      if ($a == 0) { exec('/bin/sleep', '30'); POSIX::_exit(127); }
      my $h = fork();
      if ($h == 0) {
        POSIX::setsid();
        my $g = fork();
        if ($g == 0) { open(STDIN, '<', $ARGV[1]) or POSIX::_exit(126); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); }
        open(my $f, ">", "$ARGV[0].tmp"); print $f "$a $$ $g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
        sleep 30; POSIX::_exit(0);
      }
      ready(); sleep 30;
      """#
    let root = try spawnRoot(body, pidFile, fifo)
    let pids = try XCTUnwrap(waitForPIDs(in: pidFile))
    let (sleep, hook, git) = (pids[0], pids[1], pids[2])
    extra += pids
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let processes = AgentPaneProcesses(grace: 0.3, refreshInterval: nil, rootGitWait: 0.3)
    let pane = UUID()
    XCTAssertTrue(processes.track(paneID: pane, agent: agent, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds)))

    let report = await processes.endReport(pane, neverGit: .eachChild)

    XCTAssertFalse(report.isEnded)
    XCTAssertTrue(report.isRootLeft, "\(report)")
    XCTAssertFalse(report.isEndedButForGit, "the note would name a job nothing ended: \(report)")
    XCTAssertTrue(report.leftForGit.isSuperset(of: [hook, git, root.pid]), "\(report)")
    XCTAssertFalse(report.leftForGit.contains(sleep), "\(report)")
    XCTAssertEqual(report.gits[git], "git", "\(report)")
    // lane-mark15 item 3: what retire signalled while it ran, for the note: nothing, while the CLI is held.
    XCTAssertEqual(report.signalled, [], "\(report)")
    usleep(300_000)
    XCTAssertTrue(isRunning(sleep), "retire signalled the agent's job while the CLI was held for git")
    XCTAssertTrue(isRunning(git), "retire killed git")

    // git ends: the next end ends the CLI, its job and the hook, and says what it signalled.
    for fd in holders { close(fd) }
    holders = []
    XCTAssertTrue(waitUntil { !self.isRunning(git) }, "git never ended at the end of its input")
    let last = await processes.endReport(pane, neverGit: .eachChild)
    XCTAssertFalse(last.isRootLeft, "\(last)")
    XCTAssertTrue(last.signalled.isSuperset(of: [sleep, hook]), "\(last)")
    XCTAssertTrue(waitUntil { kill(sleep, 0) == -1 || self.isZombie(sleep) }, "the agent's job outlived retire")
    _ = fifo
  }

  /// lane-mark14 item 5 (the brief: confirm it): no `.retired` while a `git` subtree retire left still runs, so launch recovery ends the old CLI by its saved identity. Once that
  /// CLI has ended, recovery finds it gone and signals nothing: the hook and its `git`, reparented, run on.
  func testLaunchRecoveryOfAnEndedCLISignalsNothingItLeft() async throws {
    let fifo = try makeFifo("l")
    let pidFile = scratch.appendingPathComponent("l.pids").path
    let body = #"""
      my $h = fork();
      if ($h == 0) {
        POSIX::setsid();
        my $g = fork();
        if ($g == 0) { open(STDIN, '<', $ARGV[1]) or POSIX::_exit(126); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); }
        open(my $f, ">", "$ARGV[0].tmp"); print $f "0 $$ $g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
        sleep 30; POSIX::_exit(0);
      }
      ready(); sleep 30;
      """#
    let root = try spawnRoot(body, pidFile, fifo)
    let pids = try XCTUnwrap(waitForPIDs(in: pidFile))
    let (hook, git) = (pids[1], pids[2])
    extra += [hook, git]
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    // The old CLI ends on its own, and is reaped, as the pane's read loop reaps it.
    kill(root.pid, SIGKILL)
    var status: Int32 = 0
    waitpid(root.pid, &status, 0)
    spawned.removeAll { $0 == root.pid }

    let isGone = await AgentPaneProcesses(grace: 0.3, refreshInterval: nil).end(process: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds))

    XCTAssertTrue(isGone)
    usleep(500_000)
    XCTAssertTrue(isRunning(hook), "recovery signalled the hook the ended CLI left")
    XCTAssertTrue(isRunning(git), "recovery signalled the git the ended CLI left")
  }

  /// ⟲ lane-mark14 item 5, mutant "the control drops the seams' outcome": `PaneRotationControl.retire` reports what the App's retire left for a `git`, and with a seam that never
  /// said, `retire`'s answer with nothing left.
  func testTheControlCarriesRetiresOutcome() async {
    let seams = FakeRotationSeams(outcome: .recorded(at: Date()))
    let control = PaneRotationControl(seams: seams)
    let plain = await control.retire(agent)
    XCTAssertEqual(plain, RetireOutcome(isEnded: true))
    seams.retireLeftForGit = [4_242]
    let left = await control.retire(agent)
    XCTAssertEqual(left, RetireOutcome(isEnded: false, leftForGit: [4_242]))
    XCTAssertEqual(seams.retired, [agent, agent])
  }

  // MARK: Helpers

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

  /// A PTY session leader (`script` gives it one, as a pane's CLI has) that starts `git` in its own group, then sleeps.
  private func ptyRootWithOwnGit(_ name: String) throws -> (ProcessStartIdentity, pid_t) {
    _ = try makeFifo(name)
    let dir = scratch.path
    let script = "echo $$ > \"$0/\(name).root.tmp\"; mv \"$0/\(name).root.tmp\" \"$0/\(name).root\"; /usr/bin/git hash-object --stdin < \"$0/\(name)\" & "
      + "echo $! > \"$0/\(name).git.tmp\"; mv \"$0/\(name).git.tmp\" \"$0/\(name).git\"; exec /bin/sleep 30"
    _ = try spawn(["/usr/bin/script", "-q", "/dev/null", "/bin/sh", "-c", script, dir])
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: dir + "/\(name).git") }, "the PTY root never started git")
    let rootPID = try XCTUnwrap(readPID(dir + "/\(name).root"))
    let git = try XCTUnwrap(readPID(dir + "/\(name).git"))
    extra += [rootPID, git]
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    XCTAssertEqual(ProcessStartIdentity.read(pid: git)?.processGroupID, rootPID, "git is not in the root's group")
    return (try XCTUnwrap(ProcessStartIdentity.read(pid: rootPID)), git)
  }

  /// A fifo this test holds open for reading and writing, close-on-exec (lane-mark16 item 7: without it, every process this test spawned held a writer, and a `git` reading it
  /// never saw its end), so a reader sees the end once this test closes it.
  private func makeFifo(_ name: String) throws -> String {
    let path = scratch.appendingPathComponent(name).path
    XCTAssertEqual(mkfifo(path, 0o600), 0)
    let fd = open(path, O_RDWR | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    holders.append(fd)
    return path
  }

  private func isZombie(_ pid: pid_t) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return false }
    return info.pbi_status == UInt32(SZOMB)
  }

  /// Alive and not a zombie: a `git` that died under a parent that never reaps it still answers `kill(pid, 0)`.
  private func isRunning(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 && !isZombie(pid)
  }

  private func spawnRoot(_ body: String, _ argument: String, _ second: String) throws -> ProcessStartIdentity {
    let ready = scratch.appendingPathComponent("ready-\(UUID().uuidString)").path
    let script = "use POSIX; sub ready { open(my $r, '>', '\(ready)'); close $r } " + body
    let pid = try spawn(["/usr/bin/perl", "-e", script, argument, second])
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: ready) }, "the root never got ready")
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

  private func waitForPIDs(in file: String) -> [pid_t]? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    let pids = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return pids.count == 3 ? pids : nil
  }

  private func readPID(_ file: String) -> pid_t? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    return Int32(((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Polls up to 5 s.
  private func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<250 where !condition() { usleep(20_000) }
    return condition()
  }
}

/// Set once a bounded body has ended.
private final class EndFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var isSet = false

  var value: Bool { lock.withLock { isSet } }
  func set() { lock.withLock { isSet = true } }
}
