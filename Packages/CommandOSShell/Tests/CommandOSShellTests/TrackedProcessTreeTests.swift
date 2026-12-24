import Darwin
import XCTest
@testable import CommandOSShell

/// core-three A8, I19: a pane's tree ends by signal — SIGTERM first, a grace, then the SIGKILL sweep of
/// the tracked tree by pid and start time. Each root is a perl child of this test in a group of its own
/// (as a PTY child is); the test reaps it. Every wait is bounded.
final class TrackedProcessTreeTests: XCTestCase {
  private var scratch: URL!
  private var spawned: [pid_t] = []

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("commandos-tree-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDown() {
    for pid in spawned {
      kill(pid, SIGKILL)
      var status: Int32 = 0
      waitpid(pid, &status, 0)
    }
    try? FileManager.default.removeItem(at: scratch)
  }

  /// ⟲ SIGTERM comes first: a CLI that cleans up on SIGTERM (C0: Claude after `Stop` leaves a whole
  /// transcript) does so, and the tree ends well within the grace, with no SIGKILL.
  func testSIGTERMComesFirstAndAGracefulRootEndsWithinTheGrace() throws {
    let marker = scratch.appendingPathComponent("terminated").path
    let root = try spawnRoot(#"$SIG{TERM} = sub { open(my $f, ">", $ARGV[0]); close $f; exit 0 }; ready(); sleep 30;"#, marker)
    let tree = TrackedProcessTree(root: root)

    let started = Date()
    let isGone = tree.end(grace: 3)

    XCTAssertTrue(isGone)
    XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "the root never heard SIGTERM")
    XCTAssertLessThan(Date().timeIntervalSince(started), 2, "a root that exits on SIGTERM waited out the grace")
    XCTAssertEqual(reap(root.pid), .exited(0))
  }

  /// ⟲ A root that ignores SIGTERM is SIGKILLed once the grace has passed, never before.
  func testARootThatIgnoresSIGTERMIsKilledAfterTheGrace() throws {
    let root = try spawnRoot(#"$SIG{TERM} = 'IGNORE'; ready(); sleep 30;"#)
    let tree = TrackedProcessTree(root: root)

    let started = Date()
    let isGone = tree.end(grace: 0.4)

    XCTAssertTrue(isGone, "the sweep left the root alive")
    XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.4, "SIGKILL came before the grace ended")
    XCTAssertEqual(reap(root.pid), .signaled(SIGKILL))
  }

  /// ⟲ The TRACKED tree: B leaves the root's group (setsid, as Codex's MCP server does) and its parent
  /// exits, so launchd adopts it and no walk from the root finds it any more. A look while its parent
  /// ran recorded it, so the retirement still ends it — a group kill of the root never could.
  func testATrackedDescendantThatLeftTheGroupAndLostItsParentIsEnded() throws {
    let pidFile = scratch.appendingPathComponent("b.pid").path
    let root = try spawnRoot(
      #"""
      my $m = fork;
      if ($m == 0) {
        my $b = fork;
        if ($b == 0) { POSIX::setsid(); $SIG{TERM} = 'IGNORE'; sleep 30; exit 0 }
        open(my $f, ">", "$ARGV[0].tmp"); print $f $b; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
        for (1..500) { last if -e "$ARGV[0].go"; select(undef, undef, undef, 0.01) }
        exit 0;
      }
      ready(); sleep 30;
      """#, pidFile)
    let tree = TrackedProcessTree(root: root)
    let descendant = try XCTUnwrap(waitForPID(in: pidFile), "B never started")
    defer { kill(descendant, SIGKILL) }
    XCTAssertTrue(waitUntil { getpgid(descendant) == descendant }, "B never led its own group")

    tree.refresh()
    FileManager.default.createFile(atPath: pidFile + ".go", contents: nil)
    XCTAssertTrue(waitUntil { ProcessStartIdentity.read(pid: descendant, parent: 1) != nil }, "B was never orphaned")
    let isGone = tree.end(grace: 0.3)

    XCTAssertTrue(isGone, "the retirement says something is left")
    XCTAssertTrue(waitUntil { kill(descendant, 0) == -1 && errno == ESRCH }, "the orphaned descendant survived")
  }

  /// ⟲ lane-mark10 item 6 (headed-mark2: the owner's Stop hook ran a nested `claude`, whose own 330 s hook was orphaned and got SIGTERM at retire), mutants "no origin", "no
  /// origin name" (lane-mark12 item 13) and "the sparing is dropped": a hook (a direct child of the root) → a child → a grandchild leading its own session. The child exits, and
  /// launchd takes the grandchild. The tree lists it as an orphan that came under the hook, with the hook's name as the tracker read it then, and a retirement that spares it ends
  /// the root and the hook, never the orphan.
  func testAnOrphanKeepsItsOriginAndASparedOneOutlivesTheRetirement() throws {
    let pidFile = scratch.appendingPathComponent("g.pid").path
    let root = try spawnRoot(
      #"""
      my $h = fork;
      if ($h == 0) {
        open(my $p, ">", "$ARGV[0].hook.tmp"); print $p $$; close $p; rename("$ARGV[0].hook.tmp", "$ARGV[0].hook");
        my $c = fork;
        if ($c == 0) {
          my $g = fork;
          if ($g == 0) { POSIX::setsid(); $SIG{TERM} = 'IGNORE'; sleep 30; exit 0 }
          open(my $f, ">", "$ARGV[0].tmp"); print $f $g; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
          for (1..500) { last if -e "$ARGV[0].go"; select(undef, undef, undef, 0.01) }
          exit 0;
        }
        sleep 30; exit 0;
      }
      ready(); sleep 30;
      """#, pidFile)
    let tree = TrackedProcessTree(root: root)
    let grandchild = try XCTUnwrap(waitForPID(in: pidFile), "the grandchild never started")
    defer { kill(grandchild, SIGKILL) }
    let hook = try XCTUnwrap(waitForPID(in: pidFile + ".hook"), "the hook never started")
    XCTAssertTrue(waitUntil { getpgid(grandchild) == grandchild }, "the grandchild never led its own group")

    tree.refresh()
    XCTAssertEqual(tree.orphans, [], "nothing has left the tree yet")
    FileManager.default.createFile(atPath: pidFile + ".go", contents: nil)
    XCTAssertTrue(waitUntil { ProcessStartIdentity.read(pid: grandchild, parent: 1) != nil }, "the grandchild was never orphaned")
    let orphans = tree.orphans
    XCTAssertEqual(orphans.map(\.process.pid), [grandchild])
    XCTAssertEqual(orphans.first?.origin?.pid, hook, "the orphan lost the hook it came under")
    XCTAssertEqual(orphans.first?.origin?.startMicroseconds, ProcessStartIdentity.read(pid: hook)?.startMicroseconds)
    XCTAssertEqual(orphans.first?.originName, "perl", "the orphan lost its origin's name (lane-mark12 item 13)")

    _ = tree.end(grace: 0.3, sparing: orphans.map(\.process))

    XCTAssertTrue(waitUntil { kill(root.pid, 0) == -1 || self.hasEnded(root.pid) }, "the root outlived the retirement")
    XCTAssertTrue(waitUntil { kill(hook, 0) == -1 && errno == ESRCH }, "the hook outlived the retirement")
    XCTAssertEqual(kill(grandchild, 0), 0, "the retirement ended the spared orphan")
  }

  /// ⟲ lane-mark13 item 1, mutant "retire signals git": the root has two direct children, a `sleep` and a hook whose own child is `git` reading a pipe the hook holds open. A
  /// retirement that never stops git (`.eachChild`) leaves the hook's whole tree running: no signal reaches the hook or its `git`, and the end says something is left. The
  /// root waits too while that `git` runs in its group (lane-mark14 item 3); past the wait it is held, and nothing of the tree is signalled, the `sleep` included (lane-mark16
  /// item 2). Once git is gone, the next end ends the root and the `sleep`. With `.wholeTree` the same tree gets no signal at all.
  func testARetirementLeavesTheTargetWithGitInItRunning() throws {
    let pidFile = scratch.appendingPathComponent("git.pid").path
    let body = #"""
      my $a = fork();
      if ($a == 0) { exec('/bin/sleep', '30'); POSIX::_exit(127); }
      my $h = fork();
      if ($h == 0) {
        pipe(my $r, my $w);
        my $g = fork();
        if ($g == 0) { close $w; open(STDIN, '<&', $r); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); }
        close $r;
        open(my $f, ">", "$ARGV[0].tmp"); print $f "$a $$ $g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
        sleep 30; POSIX::_exit(0);
      }
      ready(); sleep 30;
      """#
    let whole = try spawnRoot(body, pidFile + ".whole")
    let wholePids = try XCTUnwrap(waitForPIDs(in: pidFile + ".whole"), "the first tree never started")
    defer { wholePids.forEach { kill($0, SIGKILL) } }
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: wholePids[2]) == "git" }, "the first tree's git never started")
    let wholeTree = TrackedProcessTree(root: whole)
    XCTAssertFalse(wholeTree.end(grace: 0.3, neverGit: .wholeTree), "a tree with git in it reads as ended")
    XCTAssertFalse(hasEnded(whole.pid), "the root of a tree with git in it was signalled")
    XCTAssertTrue(wholePids.allSatisfy { kill($0, 0) == 0 }, "a process of a tree with git in it was signalled")

    let root = try spawnRoot(body, pidFile)
    let pids = try XCTUnwrap(waitForPIDs(in: pidFile), "the tree never started")
    defer { pids.forEach { kill($0, SIGKILL) } }
    let (sleep, hook, git) = (pids[0], pids[1], pids[2])
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    let tree = TrackedProcessTree(root: root)

    // lane-mark14 item 3: the hook and its `git` are in the root's group here, so the root itself waits for that `git`, and is left running when it outlives the wait.
    let report = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0.5)
    XCTAssertFalse(report.isEnded, "the end says nothing is left while the hook's git runs")
    XCTAssertTrue(report.isRootLeft, "the root was signalled while git ran in its group: \(report)")

    XCTAssertFalse(hasEnded(root.pid), "the root was signalled while git ran in its group")
    usleep(300_000)
    // The sleep is the root's child, not this test's: ended means gone or a zombie.
    XCTAssertFalse(kill(sleep, 0) == -1 || isZombie(sleep), "the held root's sleep was signalled while git ran")
    XCTAssertEqual(kill(hook, 0), 0, "the retirement signalled the hook whose git runs")
    XCTAssertEqual(kill(git, 0), 0, "the retirement killed git")
    XCTAssertFalse(isZombie(git), "the retirement killed git")

    // Once git is gone, the next end ends the root and the sleep.
    kill(git, SIGKILL)
    XCTAssertTrue(waitUntil { kill(git, 0) == -1 || self.isZombie(git) })
    _ = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 5)
    XCTAssertTrue(waitUntil { self.hasEnded(root.pid) }, "the root outlived the retirement once its git ended")
    XCTAssertTrue(waitUntil { kill(sleep, 0) == -1 || self.isZombie(sleep) }, "the sleep outlived the retirement once git ended")
  }

  /// ⟲ A root pid that names another process now (its start time differs) is never signalled.
  func testARootPidWithAnotherStartTimeIsNeverSignalled() throws {
    let stranger = try spawnRoot(#"ready(); sleep 30;"#)
    let stale = ProcessStartIdentity(
      pid: stranger.pid, processGroupID: stranger.pid, startMicroseconds: stranger.startMicroseconds - 1)
    let tree = TrackedProcessTree(root: stale)

    _ = tree.end(grace: 0.2, killBudget: 0.1)

    let live = try XCTUnwrap(ProcessStartIdentity.readWithExit(pid: stranger.pid), "the stranger is gone")
    XCTAssertFalse(live.hasExited, "a process that only shares the pid was signalled")
  }

  /// ⟲ A STOPPED root that handles SIGTERM still runs its handler within the grace: the SIGCONT after
  /// the SIGTERM lets it run (a stopped process keeps a handled SIGTERM pending). review-i1c's probe.
  func testAStoppedRootStillRunsItsSIGTERMHandler() throws {
    let marker = scratch.appendingPathComponent("terminated").path
    let root = try spawnRoot(#"$SIG{TERM} = sub { open(my $f, ">", $ARGV[0]); close $f; exit 0 }; ready(); sleep 30;"#, marker)
    kill(root.pid, SIGSTOP)
    XCTAssertTrue(waitUntil { isStopped(root.pid) }, "the root never stopped")
    let tree = TrackedProcessTree(root: root)

    let started = Date()
    let isGone = tree.end(grace: 3)

    XCTAssertTrue(isGone)
    XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "the stopped root never ran its SIGTERM handler")
    XCTAssertLessThan(Date().timeIntervalSince(started), 2, "the stopped root waited out the grace")
  }

  /// ⟲ The verified-leader group kill (corc4 ruling: kept): a recorded descendant that leads its own
  /// group is signalled with its group — a member reparented out of every walk ends too — but a pid
  /// whose start time no longer matches is never signalled, nor its group. review-i1c's probe.
  func testOnlyAVerifiedDescendantLeaderHasItsGroupSignalled() throws {
    let leader = try spawnRoot(#"ready(); sleep 30;"#)
    let member = try spawn(["/bin/sleep", "30"], group: leader.pid)
    let stale = ProcessStartIdentity(pid: leader.pid, processGroupID: leader.pid, startMicroseconds: leader.startMicroseconds - 1)
    let root = try spawnRoot(#"ready(); sleep 30;"#)

    _ = TrackedProcessTree(root: root, recorded: [stale], children: { _ in [] }).end(grace: 0.2, killBudget: 0.1)
    let strangerSurvived = !hasEnded(leader.pid) && !hasEnded(member)
    _ = TrackedProcessTree(root: root, recorded: [leader], children: { _ in [] }).end(grace: 0.2, killBudget: 0.2)

    XCTAssertTrue(strangerSurvived, "a leader known only by a stale identity, or its group, was signalled")
    XCTAssertTrue(waitUntil { self.hasEnded(leader.pid) }, "the verified leader was not ended")
    XCTAssertTrue(waitUntil { self.hasEnded(member) }, "the verified leader's group member survived")
  }

  // MARK: - Helpers

  /// Spawns `perl -e <body>` in a process group of its own with default signal handling, and waits for
  /// its `ready()` (a file), so its handlers are set before the test goes on. `$ARGV[0]` is `argument`.
  private func spawnRoot(_ body: String, _ argument: String = "") throws -> ProcessStartIdentity {
    let ready = scratch.appendingPathComponent("ready-\(UUID().uuidString)").path
    let script = "use POSIX; sub ready { open(my $r, '>', '\(ready)'); close $r } " + body
    let pid = try spawn(["/usr/bin/perl", "-e", script, argument], group: 0)
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: ready) }, "the root never got ready")
    return try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
  }

  /// A child of this test in process group `group` (0: a group of its own), default signal handling, /dev/null for its standard descriptors and none of the test's others
  /// (close-on-exec by default, lane-mark16 item 7).
  private func spawn(_ arguments: [String], group: pid_t) throws -> pid_t {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
    posix_spawnattr_setpgroup(&attributes, group)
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
    let envp: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
    defer { (argv + envp).forEach { free($0) } }
    var pid: pid_t = 0
    XCTAssertEqual(posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp), 0)
    spawned.append(pid)
    return pid
  }

  private func isStopped(_ pid: pid_t) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return false }
    return info.pbi_status == UInt32(SSTOP)
  }

  /// Exited (a zombie this test has not reaped yet), without reaping it.
  private func hasEnded(_ pid: pid_t) -> Bool {
    SpawnedChild.hasExited(pid)
  }

  private func reap(_ pid: pid_t) -> BoundedProcessTermination {
    spawned.removeAll { $0 == pid }
    return SpawnedChild.reap(pid)
  }

  /// The pids a tree wrote, space-separated.
  private func waitForPIDs(in file: String) -> [pid_t]? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    let pids = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int32($0) }
    return pids.count == 3 ? pids : nil
  }

  /// Exited and not yet reaped.
  private func isZombie(_ pid: pid_t) -> Bool {
    ProcessStartIdentity.readWithExit(pid: pid)?.hasExited ?? false
  }

  private func waitForPID(in file: String) -> pid_t? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    return (try? String(contentsOfFile: file, encoding: .utf8)).flatMap { Int32($0) }
  }

  /// Polls up to 5 s.
  private func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<250 where !condition() { usleep(20_000) }
    return condition()
  }
}
