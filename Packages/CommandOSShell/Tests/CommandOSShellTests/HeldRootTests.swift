import Darwin
import XCTest
@testable import CommandOSShell

/// lane-mark15 item 1 (review-mark5 R8 F1): a root left for a `git` has an end. git's background helpers are no git work; once the `git` ends, the next end finishes the root.
/// lane-mark16 item 2 (review-mark6 R9 F2): past the root's wait, nothing of the tree is signalled while that `git` runs, and the root is never stopped: a frozen CLI blocked
/// a `git` that waited on it over TCP or a pty. Real trees: every `git` here reads a fifo this test holds open (close-on-exec; every spawn closes the test's other descriptors),
/// so it ends only when the test closes it, by a signal, or at the tear-down. Every wait is bounded.
final class HeldRootTests: XCTestCase {
  private var scratch: URL!
  private var spawned: [pid_t] = []
  private var extra: [pid_t] = []
  private var holders: [Int32] = []

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/hrt-\(UUID().uuidString.prefix(8))", isDirectory: true)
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

  // MARK: git's helpers

  /// ⟲ Chase's ruling of 2026-11-06 (git's helpers): the fsmonitor and credential-cache daemons are told by their arguments, as git starts them; real git work never is.
  func testGitsBackgroundHelpersAreToldByTheirArguments() {
    XCTAssertTrue(GitBackgroundHelper.isHelper(name: "git", arguments: ["/Applications/Xcode.app/Contents/Developer/usr/libexec/git-core/git", "fsmonitor--daemon", "run", "--detach"]))
    XCTAssertTrue(GitBackgroundHelper.isHelper(name: "git", arguments: ["git", "credential-cache--daemon", "/private/tmp/s"]))
    XCTAssertTrue(GitBackgroundHelper.isHelper(name: "git-fsmonitor--daemon", arguments: nil))
    XCTAssertTrue(GitBackgroundHelper.isHelper(name: "git-credential-cache--daemon", arguments: nil))
    XCTAssertFalse(GitBackgroundHelper.isHelper(name: "git", arguments: ["git", "status"]))
    XCTAssertFalse(GitBackgroundHelper.isHelper(name: "git", arguments: ["git", "-C", "/private/tmp", "fsmonitor--daemon", "run"]), "only git's own start shape")
    XCTAssertFalse(GitBackgroundHelper.isHelper(name: "git", arguments: nil), "unreadable arguments stay git work")
    XCTAssertFalse(GitBackgroundHelper.isHelper(name: "git", arguments: ["/usr/local/bin/notgit", "fsmonitor--daemon"]))
    XCTAssertFalse(GitBackgroundHelper.isHelper(name: "git-remote-https", arguments: ["git-remote-https", "origin"]))
  }

  // MARK: A held root: nothing of it is signalled, and it is never stopped (lane-mark16 item 2)

  /// ⟲ lane-mark16 item 2, mutants "the freeze is back" and "the hold ends the rest": the CLI (a PTY session leader) with its own `git cat-file --batch` in its group and the
  /// agent's job J. The `git` outlives the root's wait: the end returns at the wait's end, the root runs on and is never stopped, J gets no signal, and git gets nothing. Once
  /// git ends, the next end finishes the root and J (J's trap reads the root's state as it lands: never stopped).
  func testARootWhoseGitOutlivesTheWaitIsLeftRunningWithNothingOfItSignalled() throws {
    let fifo = try makeFifo("f")
    let dir = scratch.path
    try Self.jobScript.write(toFile: dir + "/job.pl", atomically: true, encoding: .utf8)
    let script = "echo $$ > \"$0/root.tmp\"; mv \"$0/root.tmp\" \"$0/root\"; /usr/bin/perl \"$0/job.pl\" $$ \"$0/job\" & "
      + "/usr/bin/git cat-file --batch < \"$0/f\" > /dev/null 2>&1 & echo $! > \"$0/git.tmp\"; mv \"$0/git.tmp\" \"$0/git\"; exec /bin/sleep 30"
    _ = try spawn(["/usr/bin/script", "-q", "/dev/null", "/bin/sh", "-c", script, dir])
    let rootPID = try XCTUnwrap(waitForPID(in: dir + "/root"))
    let git = try XCTUnwrap(waitForPID(in: dir + "/git"))
    extra += [rootPID, git]
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: dir + "/job.ready") }, "the job never started")
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    XCTAssertEqual(ProcessStartIdentity.read(pid: git)?.processGroupID, rootPID, "git is not in the root's group")
    let tree = TrackedProcessTree(root: try XCTUnwrap(ProcessStartIdentity.read(pid: rootPID)))
    tree.refresh()
    extra += tree.descendants.map(\.pid)

    let started = BoundedProcess.awakeUptime()
    let report = tree.endReport(grace: 0.5, neverGit: .eachChild, rootGitWait: 0.4)
    let took = BoundedProcess.awakeUptime() - started

    XCTAssertTrue(report.isRootLeft, "\(report)")
    XCTAssertTrue(report.signalled.isEmpty, "the held end signalled \(report.signalled)")
    XCTAssertFalse(report.isEndedButForGit, "the note would name a job nothing ended: \(report)")
    // The wait for git, and no grace: nothing was signalled. Continue waits on this end.
    print("lane-mark16 measured: a held end took \(took) s with a 0.4 s wait for git")
    XCTAssertLessThan(took, 0.4 + 0.3, "the held end waited past its wait for git: \(took) s")
    XCTAssertTrue(isNeverStopped(rootPID, for: 1), "a root held for git was stopped (SIGSTOP)")
    XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/job"), "the job got a signal while the root was held for git")
    XCTAssertTrue(isRunning(rootPID), "the held root ended")
    XCTAssertTrue(isRunning(git), "the end reached git")
    XCTAssertEqual(tree.lookAtTheHeldRoot(), .gitRuns)
    XCTAssertFalse(ProcessTable.isStopped(rootPID), "a look at the held root stopped it")

    // git ends by itself (end of its input): the next end finishes the root, and the job with it.
    for fd in holders { close(fd) }
    holders = []
    XCTAssertTrue(waitUntil { !self.isRunning(git) }, "git never ended at the end of its input")
    XCTAssertEqual(tree.lookAtTheHeldRoot(), .noGit)
    let last = tree.endReport(grace: 0.5, neverGit: .eachChild, rootGitWait: 0)
    XCTAssertFalse(last.isRootLeft, "\(last)")
    XCTAssertTrue(waitUntil { !self.isRunning(rootPID) }, "the held root never ended once its git did")
    let seen = try XCTUnwrap(waitForText(in: dir + "/job"), "the job never got its SIGTERM")
    XCTAssertFalse(seen.hasPrefix("T"), "the root was stopped when its job got SIGTERM: \(seen)")
    _ = fifo
  }

  /// ⟲ review-mark6 testR9B1, mutant "the freeze is back": the CLI hosts a localhost HTTP proxy (Claude's sandbox proxy shape: `http.proxy` names the CLI's own port) that
  /// answers each request after 1.5 s; its child `git ls-remote` (its own session, /dev/null for its standard descriptors) goes through it. The `git` outlives the root's wait:
  /// the root is held, never stopped, so git gets its answer and ends. Frozen, the CLI never answered, and git waited for good: no look at pipes can see a socket like this.
  func testAGitTalkingToTheHeldCLIOverTCPEnds() throws {
    let out = scratch.appendingPathComponent("b1.pid").path
    let root = try spawnPython(Self.proxyRoot, scratch.path, out)
    let git = try XCTUnwrap(waitForPID(in: out), "git never started")
    extra += [root.pid, git]
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    usleep(300_000)
    let tree = TrackedProcessTree(root: root)
    tree.refresh()
    extra += tree.descendants.map(\.pid)

    let report = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0.3)

    XCTAssertTrue(report.isRootLeft, "control: git outlived the root's wait: \(report)")
    XCTAssertTrue(waitUntil { !self.isRunning(git) }, "R9-B1: a git that talks to the held CLI over TCP never ended (5 s)")
    XCTAssertFalse(ProcessTable.isStopped(root.pid), "R9-B1: the held CLI is stopped")
  }

  /// ⟲ review-mark6 testR9B2, mutant "the freeze is back": the CLI holds a pty's master and reads it; its child `git hash-object --stdin-paths` writes to the slave and reads
  /// a fifo this test feeds after the end (more output than the pty holds). The root is held, never stopped, so it drains the pty and git ends. Frozen, the pty filled and git
  /// blocked writing.
  func testAGitWritingToAPtyTheHeldCLIReadsEnds() throws {
    let fifo = try makeFifo("b2")
    let out = scratch.appendingPathComponent("b2.pid").path
    let root = try spawnPython(Self.ptyRoot, scratch.path, fifo, out)
    let git = try XCTUnwrap(waitForPID(in: out), "git never started")
    extra += [root.pid, git]
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let tree = TrackedProcessTree(root: root)
    tree.refresh()

    let report = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0.3)
    XCTAssertTrue(report.isRootLeft, "control: git outlived the root's wait: \(report)")

    // As much as the fifo takes at once (8 KB of paths, ~30 KB of hashes to the pty), then the end of input.
    let writer = open(fifo, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(writer, 0)
    let lines = String(repeating: "/etc/hosts\n", count: 1000)
    let wrote = lines.withCString { write(writer, $0, strlen($0)) }
    close(writer)
    for fd in holders { close(fd) }
    holders = []
    XCTAssertGreaterThan(wrote, 4096, "control: the fifo took too little to fill the pty")

    XCTAssertTrue(waitUntil { !self.isRunning(git) }, "R9-B2: a git writing to a pty the held CLI reads never ended (5 s)")
    XCTAssertFalse(ProcessTable.isStopped(root.pid), "R9-B2: the held CLI is stopped")
  }

  /// ⟲ lane-mark15 item 1 (c): a `git` whose stdout is a pipe the root reads, one whose stdout is a socket pair's end (node's child pipes are socket pairs), and one under a hook
  /// H whose own stdout the root reads (git's output reaches the root through H: headed-mark6 R6, a kickoff hook's `sleep 600 | git cat-file --batch`). The root is left
  /// running, and its other target J gets no signal at all (a leak, the safe side). lane-mark16 item 2: the same now holds for every `git`, whatever joins it to the CLI.
  func testARootThatAGitWritesToIsLeftRunningAndItsOtherTargetsWait() throws {
    for mode in ["pipe", "socket", "hook"] {
      let fifo = try makeFifo("p\(mode)")
      let out = scratch.appendingPathComponent("p\(mode).pids").path
      let root = try spawnRoot(Self.pipedGitScript, mode, fifo, out)
      let pids = try XCTUnwrap(waitForPIDs(in: out, count: 3), "(\(mode)) the tree never started")
      let (git, job) = (pids[0], pids[1])
      extra += [root.pid] + pids.filter { $0 > 0 }
      XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "(\(mode)) git never started")
      let tree = TrackedProcessTree(root: root)
      tree.refresh()

      let report = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0.3)

      XCTAssertTrue(report.isRootLeft, "(\(mode)) \(report)")
      XCTAssertFalse(ProcessTable.isStopped(root.pid), "(\(mode)) the root is stopped")
      usleep(500_000)
      XCTAssertFalse(FileManager.default.fileExists(atPath: out + ".term"), "(\(mode)) the job got a signal while the root was left running")
      XCTAssertTrue(isRunning(job), "(\(mode)) the job ended")
      XCTAssertTrue(isRunning(git), "(\(mode)) the end reached git")
      XCTAssertFalse(report.isEndedButForGit, "(\(mode)) the note would name a job nothing ended: \(report)")
    }
  }

  // MARK: What an end signalled (lane-mark15 item 3)

  /// ⟲ review-mark5 R8 F3, mutant "an end reports every process it sent a signal": of two recorded targets, A still runs and B ended by itself (a zombie its parent never
  /// reaped) before the end. The end reports only A as signalled: retire's note names only what it ended.
  func testAnEndReportsOnlyWhatItSignalledWhileItRan() throws {
    let out = scratch.appendingPathComponent("s.pids").path
    let body = "my $a = fork(); if ($a == 0) { exec('/bin/sleep', '30'); POSIX::_exit(127); } "
      + "my $b = fork(); if ($b == 0) { select(undef, undef, undef, 0.6); POSIX::_exit(0); } "
      + "open(my $f, '>', \"$ARGV[0].tmp\"); print $f \"$a $b\"; close $f; rename(\"$ARGV[0].tmp\", $ARGV[0]); ready(); sleep 30;"
    let root = try spawnRoot(body, out)
    let pids = try XCTUnwrap(waitForPIDs(in: out, count: 2), "the targets never started")
    let (running, ended) = (pids[0], pids[1])
    extra += pids
    let tree = TrackedProcessTree(root: root)
    tree.refresh()
    XCTAssertEqual(Set(tree.descendants.map(\.pid)), Set(pids), "control: both were recorded while they ran")
    XCTAssertTrue(waitUntil { self.isZombie(ended) }, "B never ended")

    let report = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0)

    XCTAssertEqual(report.signalled, [running], "\(report)")
  }

  // MARK: Helpers

  /// The agent's job J: a session leader whose TERM trap writes the root's state (`ps -o stat=`) to `$ARGV[1]`.
  private static let jobScript = #"""
    use POSIX;
    my ($root, $out) = @ARGV;
    POSIX::setsid();
    $SIG{TERM} = sub { my $s = `/bin/ps -o stat= -p $root`; open(my $f, '>', "$out.tmp"); print $f $s; close $f; rename("$out.tmp", $out); POSIX::_exit(0); };
    open(my $r, '>', "$out.ready"); close $r;
    sleep 1 while 1;
    """#

  /// The root: `git cat-file --batch` reading the fifo `$ARGV[1]`, its stdout a pipe (`$ARGV[0]` "pipe") or a socket pair's end ("socket") whose other end the root keeps; or
  /// ("hook") under a hook H, a session leader whose stdout is that pipe, with git's stdout a pipe H keeps; and J, a session leader whose TERM trap writes `$ARGV[2].term`.
  /// Writes "G J H" to `$ARGV[2]` (H 0 with no hook).
  private static let pipedGitScript = #"""
    use Socket;
    my ($mode, $fifo, $out) = @ARGV;
    my ($keep, $give);
    if ($mode eq 'socket') { socketpair($keep, $give, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die; } else { pipe($keep, $give) or die; }
    my ($g, $h) = (0, 0);
    if ($mode eq 'hook') {
      pipe(my $gr, my $gw) or die;
      $h = fork();
      if ($h == 0) {
        POSIX::setsid(); close $keep; open(STDOUT, '>&', $give) or POSIX::_exit(125);
        my $c = fork();
        if ($c == 0) { close $gr; open(STDIN, '<', $fifo) or POSIX::_exit(126); open(STDOUT, '>&', $gw) or POSIX::_exit(125); exec('/usr/bin/git', 'cat-file', '--batch'); POSIX::_exit(127); }
        close $gw; open(my $f, '>', "$out.git"); print $f "$c"; close $f;
        sleep 1 while 1;
      }
      close $gr; close $gw;
      for (1..250) { last if -e "$out.git"; select(undef, undef, undef, 0.02); }
      open(my $r, '<', "$out.git"); $g = <$r>; close $r; chomp $g;
    } else {
      $g = fork();
      if ($g == 0) { close $keep; open(STDIN, '<', $fifo) or POSIX::_exit(126); open(STDOUT, '>&', $give) or POSIX::_exit(125); exec('/usr/bin/git', 'cat-file', '--batch'); POSIX::_exit(127); }
    }
    close $give;
    my $j = fork();
    if ($j == 0) { POSIX::setsid(); $SIG{TERM} = sub { open(my $f, '>', "$out.term"); close $f; POSIX::_exit(0); }; sleep 1 while 1; }
    open(my $f, '>', "$out.tmp"); print $f "$g $j $h"; close $f; rename("$out.tmp", $out);
    ready(); sleep 30;
    """#

  /// argv: dir, pid file. A localhost proxy on an ephemeral port; a child in its own session runs git through it with /dev/null for its std fds. (review-mark6's R9-B1.)
  private static let proxyRoot = #"""
    import os, sys, socket, time
    d, out = sys.argv[1], sys.argv[2]
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(('127.0.0.1', 0)); s.listen(8)
    port = s.getsockname()[1]
    pid = os.fork()
    if pid == 0:
        os.setsid()
        n = os.open('/dev/null', os.O_RDWR); os.dup2(n, 0); os.dup2(n, 1); os.dup2(n, 2)
        s.close()
        env = {'PATH': '/usr/bin:/bin', 'HOME': d, 'GIT_TERMINAL_PROMPT': '0', 'GIT_CONFIG_NOSYSTEM': '1'}
        os.execve('/usr/bin/git', ['git', '-c', 'http.proxy=http://127.0.0.1:%d' % port, '-c', 'credential.helper=', 'ls-remote', 'http://example.invalid/r.git'], env)
        os._exit(127)
    with open(out + '.tmp', 'w') as f: f.write(str(pid))
    os.rename(out + '.tmp', out)
    while True:
        c, _ = s.accept()
        time.sleep(1.5)
        try: c.sendall(b'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
        except Exception: pass
        c.close()
    """#

  /// argv: dir, fifo, pid file. Holds a pty's master and drains it; its child git writes to the slave. (review-mark6's R9-B2.)
  private static let ptyRoot = #"""
    import os, sys, time
    d, fifo, out = sys.argv[1], sys.argv[2], sys.argv[3]
    m, sl = os.openpty()
    pid = os.fork()
    if pid == 0:
        os.setsid()
        fi = os.open(fifo, os.O_RDONLY)
        os.dup2(fi, 0); os.dup2(sl, 1); os.dup2(sl, 2)
        os.close(m); os.close(sl); os.close(fi)
        env = {'PATH': '/usr/bin:/bin', 'HOME': d, 'GIT_CONFIG_NOSYSTEM': '1'}
        os.chdir(d)
        os.execve('/usr/bin/git', ['git', 'hash-object', '--stdin-paths'], env)
        os._exit(127)
    os.close(sl)
    with open(out + '.tmp', 'w') as f: f.write(str(pid))
    os.rename(out + '.tmp', out)
    while True:
        try:
            if not os.read(m, 65536): time.sleep(0.05)
        except OSError:
            time.sleep(0.05)
    """#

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

  /// Whether `pid` is not stopped at any of the looks every 20 ms for `seconds`.
  private func isNeverStopped(_ pid: pid_t, for seconds: Double) -> Bool {
    for _ in 0..<Int(seconds / 0.02) {
      if ProcessTable.isStopped(pid) { return false }
      usleep(20_000)
    }
    return !ProcessTable.isStopped(pid)
  }

  private func spawnRoot(_ body: String, _ arguments: String...) throws -> ProcessStartIdentity {
    let ready = scratch.appendingPathComponent("ready-\(UUID().uuidString)").path
    let script = "use POSIX; sub ready { open(my $r, '>', '\(ready)'); close $r } " + body
    let pid = try spawn(["/usr/bin/perl", "-e", script] + arguments)
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: ready) }, "the root never got ready")
    return try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
  }

  private func spawnPython(_ body: String, _ arguments: String...) throws -> ProcessStartIdentity {
    let pid = try spawn(["/usr/bin/python3", "-I", "-c", body] + arguments)
    usleep(100_000)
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
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    let pids = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return pids.count == count ? pids : nil
  }

  private func waitForPID(in file: String) -> pid_t? {
    waitForText(in: file).flatMap { Int32($0) }
  }

  private func waitForText(in file: String) -> String? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    return (try? String(contentsOfFile: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Polls up to 5 s.
  private func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<250 where !condition() { usleep(20_000) }
    return condition()
  }
}
