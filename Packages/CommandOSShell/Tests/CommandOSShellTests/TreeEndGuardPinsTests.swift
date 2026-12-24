import Darwin
import XCTest
@testable import CommandOSShell

/// lane-mark15 item 4 (review-mark5 R8 F4): guards of a tree end that no full suite reached. Real trees: every `git` reads a fifo this test holds open, so it ends only when the
/// test closes it, by a signal, or at the tear-down. Every wait is bounded.
final class TreeEndGuardPinsTests: XCTestCase {
  private var scratch: URL!
  private var spawned: [pid_t] = []
  private var extra: [pid_t] = []
  private var holders: [Int32] = []

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/tegp-\(UUID().uuidString.prefix(8))", isDirectory: true)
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

  /// ⟲ Mutant "the sweep's root SIGKILL goes whatever runs in the root's group" (the sweep's root guard): the CLI, a PTY session leader, starts `git` in its own group from its
  /// TERM trap, during the grace, and keeps running. The sweep sends the root no SIGKILL while that `git` runs: the root's end would hang up its group, and git with it.
  func testTheSweepNeverKillsARootWhoseGroupGotAGitDuringTheGrace() throws {
    let fifo = try makeFifo("s")
    let gitFile = scratch.appendingPathComponent("s.git").path
    let ready = scratch.appendingPathComponent("s.ready").path
    let body = "use POSIX; $SIG{TERM} = sub { \(Self.forkGit) }; open(my $r, '>', '\(ready)'); close $r; while (1) { sleep 1 }"
    _ = try spawn(["/usr/bin/script", "-q", "/dev/null", "/usr/bin/perl", "-e", body, gitFile, fifo])
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: ready) }, "the root never got ready")
    let rootPID = try XCTUnwrap(perlChild(ofScript: try XCTUnwrap(spawned.first)))
    extra.append(rootPID)
    let tree = TrackedProcessTree(root: try XCTUnwrap(ProcessStartIdentity.read(pid: rootPID)))

    let report = tree.endReport(grace: 0.5, neverGit: .eachChild, rootGitWait: 0)

    let git = try XCTUnwrap(waitForPID(in: gitFile), "the trap never started git")
    extra.append(git)
    XCTAssertEqual(ProcessStartIdentity.read(pid: git)?.processGroupID, rootPID, "git is not in the root's group")
    usleep(1_000_000)
    XCTAssertTrue(isRunning(git), "the sweep's root SIGKILL hung up a git in the root's group: \(report)")
    XCTAssertTrue(isRunning(rootPID), "the root got its SIGKILL while its group ran git")
  }

  /// ⟲ Mutant "a group that can't be read has no git" (the group check): a recorded process H leads its own group, in which an orphan G runs that no look recorded. When the
  /// group can't be read, it stands for a `git`: H gets its SIGTERM by pid only, never a group signal, and G lives. Through the click's end (`.wholeTree`).
  func testAGroupThatCantBeReadGetsNoGroupSignal() throws {
    let out = scratch.appendingPathComponent("g.pids").path
    let body = #"""
      my $h = fork();
      if ($h == 0) {
        POSIX::setsid();
        my $c = fork();
        if ($c == 0) { my $g = fork(); if ($g == 0) { exec('/bin/sleep', '30'); POSIX::_exit(127); } open(my $f, '>', "$ARGV[0].tmp"); print $f "$g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]); POSIX::_exit(0); }
        sleep 30; POSIX::_exit(0);
      }
      ready(); sleep 30;
      """#
    let root = try spawnRoot(body, out)
    let orphan = try XCTUnwrap(waitForPID(in: out), "the orphan never started")
    extra.append(orphan)
    XCTAssertTrue(waitUntil { self.parent(of: orphan) == 1 }, "G never left H's tree")
    let tree = TrackedProcessTree(root: root, recorded: [], children: { ProcessTable.children(of: $0) }, groupMembers: { _ in nil })
    tree.refresh()
    let hook = try XCTUnwrap(tree.descendants.first, "H was never recorded")
    extra.append(hook.pid)
    XCTAssertFalse(tree.descendants.contains { $0.pid == orphan }, "G was recorded after all")

    _ = tree.endReport(grace: 0.3, neverGit: .wholeTree)

    XCTAssertTrue(waitUntil { !self.isRunning(hook.pid) }, "control: H got its SIGTERM by pid")
    usleep(500_000)
    XCTAssertTrue(isRunning(orphan), "a group that can't be read got a group signal")
  }

  /// ⟲ Mutant "the root's wait reads no git in a group it can't read": the root's group can't be read, so it stands for a `git` the root's end would reach. The root waits, then
  /// is held running, and its job gets no signal: a leak, never a kill.
  func testARootWhoseGroupCantBeReadIsHeld() throws {
    let out = scratch.appendingPathComponent("r.pids").path
    let body = "my $j = fork(); if ($j == 0) { POSIX::setsid(); $SIG{TERM} = sub { open(my $f, '>', \"$ARGV[0].term\"); close $f; POSIX::_exit(0); }; sleep 1 while 1; } "
      + "open(my $f, '>', \"$ARGV[0].tmp\"); print $f \"$j\"; close $f; rename(\"$ARGV[0].tmp\", $ARGV[0]); ready(); sleep 30;"
    let root = try spawnRoot(body, out)
    let job = try XCTUnwrap(waitForPID(in: out), "the job never started")
    extra.append(job)
    let tree = TrackedProcessTree(root: root, recorded: [], children: { ProcessTable.children(of: $0) }, groupMembers: { _ in nil })
    tree.refresh()

    let report = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0.3)

    XCTAssertTrue(report.isRootLeft, "\(report)")
    usleep(500_000)
    XCTAssertTrue(isRunning(root.pid), "the root ended though its group could not be read")
    XCTAssertFalse(FileManager.default.fileExists(atPath: out + ".term"), "the job got a signal")
  }

  /// ⟲ Mutant "the root's wait reads its group only" (the recorded-tree half of the root's look): the CLI's hook H, a session leader of its own, runs `git`; the CLI ends H's
  /// group as it shuts down (its TERM trap), as a CLI may end its own hooks. The root's wait finds that `git` in the recorded tree, outside the root's group, and sends the
  /// root nothing while it runs; once git ends, the root ends.
  func testTheRootWaitsForAGitInItsRecordedTreeOutsideItsGroup() throws {
    let fifo = try makeFifo("t")
    let out = scratch.appendingPathComponent("t.pids").path
    let body = #"""
      my $h = fork();
      if ($h == 0) {
        POSIX::setsid();
        my $g = fork();
        if ($g == 0) { open(STDIN, '<', $ARGV[1]) or POSIX::_exit(126); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); }
        open(my $f, '>', "$ARGV[0].tmp"); print $f "$$ $g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
        sleep 30; POSIX::_exit(0);
      }
      $SIG{TERM} = sub { kill('TERM', -$h); POSIX::_exit(0); };
      ready(); sleep 1 while 1;
      """#
    let root = try spawnRoot(body, out, fifo)
    let pids = try XCTUnwrap(waitForPIDs(in: out), "the hook never started")
    let (hook, git) = (pids[0], pids[1])
    extra += [hook, git]
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    XCTAssertNotEqual(ProcessStartIdentity.read(pid: git)?.processGroupID, root.pid, "git is in the root's group")
    let tree = TrackedProcessTree(root: root)
    tree.refresh()
    let ended = Beacon()
    Thread.detachNewThread {
      _ = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 10)
      ended.signal()
    }

    usleep(800_000)
    XCTAssertTrue(isRunning(git), "the root's end reached a git in its recorded tree")
    XCTAssertTrue(isRunning(root.pid), "the root was signalled while a git ran in its tree")
    XCTAssertFalse(ended.isSignalled)

    for fd in holders { close(fd) }
    holders = []
    XCTAssertTrue(ended.wait(seconds: 8), "the end never went on once git ended")
    XCTAssertTrue(waitUntil { !self.isRunning(root.pid) }, "the root never ended once its git did")
    _ = fifo
  }

  /// ⟲ lane-mark16 item 6 (review-mark6 MD), mutant "a held tree waits the full wait again": a root held for its own `git` (the first end's wait ran out) is not waited for again
  /// by the next end. The replaced pane's close ends it between quiet looks, and its first end comes right after retire's: with a second full wait it would sit 30 s more
  /// before its first look, while that `git` runs. The next end returns at once, the root still held.
  func testAHeldRootsNextEndDoesNotWaitAgain() throws {
    let fifo = try makeFifo("w")
    let out = scratch.appendingPathComponent("w.pid").path
    let body = "my $g = fork(); if ($g == 0) { open(STDIN, '<', $ARGV[1]) or POSIX::_exit(126); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); } "
      + "open(my $f, '>', \"$ARGV[0].tmp\"); print $f \"$g\"; close $f; rename(\"$ARGV[0].tmp\", $ARGV[0]); ready(); sleep 30;"
    let root = try spawnRoot(body, out, fifo)
    let git = try XCTUnwrap(waitForPID(in: out), "git never started")
    extra.append(git)
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let tree = TrackedProcessTree(root: root)
    tree.refresh()
    XCTAssertTrue(tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0.3).isRootLeft, "control: the first end holds the root")

    let started = BoundedProcess.awakeUptime()
    let next = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 3)
    let took = BoundedProcess.awakeUptime() - started

    XCTAssertTrue(next.isRootLeft, "\(next)")
    XCTAssertLessThan(took, 1, "MD: a held root's next end waited for its git again (\(took) s)")
    XCTAssertTrue(isRunning(git), "the end reached git")
    XCTAssertTrue(isRunning(root.pid), "the end reached the held root")
    _ = fifo
  }

  // MARK: Helpers

  /// A TERM trap's body: forks `git hash-object --stdin` reading the fifo `$ARGV[1]`, writes its pid to `$ARGV[0]`. The child unblocks SIGTERM first (a fork inside perl's
  /// handler inherits the mask that blocks it).
  private static let forkGit = #"my $g = fork(); if ($g == 0) { POSIX::sigprocmask(POSIX::SIG_UNBLOCK, POSIX::SigSet->new(POSIX::SIGTERM)); open(STDIN, '<', $ARGV[1]) or POSIX::_exit(126); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); } open(my $f, '>', "$ARGV[0].tmp"); print $f "$g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]);"#

  /// The `perl` that `script` runs on its PTY: `script`'s child.
  private func perlChild(ofScript script: pid_t) -> pid_t? {
    var found: pid_t?
    _ = waitUntil {
      found = ProcessTable.children(of: script).first { ProcessTable.executableName(of: $0) == "perl" }
      return found != nil
    }
    return found
  }

  /// A fifo this test holds open for reading and writing, close-on-exec, so a reader sees its end once this test closes it.
  private func makeFifo(_ name: String) throws -> String {
    let path = scratch.appendingPathComponent(name).path
    XCTAssertEqual(mkfifo(path, 0o600), 0)
    let fd = open(path, O_RDWR | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    holders.append(fd)
    return path
  }

  private func parent(of pid: pid_t) -> pid_t? {
    ProcessTable.parent(of: pid)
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
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: ready) }, "the root never got ready")
    return try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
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

  private func waitForPIDs(in file: String) -> [pid_t]? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    let pids = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return pids.count == 2 ? pids : nil
  }

  private func waitForPID(in file: String) -> pid_t? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    return Int32(((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Polls up to 5 s.
  private func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<250 where !condition() { usleep(20_000) }
    return condition()
  }
}

/// A one-shot signal across threads, bounded.
private final class Beacon: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var signalled = false

  var isSignalled: Bool { lock.withLock { signalled } }

  func signal() {
    lock.withLock { signalled = true }
    semaphore.signal()
  }

  func wait(seconds: Double) -> Bool {
    semaphore.wait(timeout: .now() + seconds) == .success
  }
}
