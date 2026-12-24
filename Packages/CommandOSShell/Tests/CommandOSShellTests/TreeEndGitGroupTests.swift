import Darwin
import XCTest
@testable import CommandOSShell

/// lane-mark14 items 2, 3 and 8 (review-mark5 F2, F3, R5-A/B/C/D): a tree end with a `git` rule never reaches a `git`, by a group signal, by the root's hang-up, or by the
/// SIGKILL sweep. Real trees: every `git` here reads a fifo this test holds open, so it ends only by a signal or at the tear-down. Every wait is bounded.
final class TreeEndGitGroupTests: XCTestCase {
  private var scratch: URL!
  private var spawned: [pid_t] = []
  private var extra: [pid_t] = []
  private var holders: [Int32] = []

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/tegg-\(UUID().uuidString.prefix(8))", isDirectory: true)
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

  // MARK: Item 2: no group signal reaches a git (R5-A, R5-B)

  /// ⟲ review-mark5 R5-A, mutant "noteGit after forget(sparing)": retire (`.eachChild`) with a passed hook H, a session leader as Claude 2.1.318 starts every hook, whose `git`
  /// left H's tree while H runs (its parent ended), so it is an orphan of the CLI's own that retire spares. It stays in H's group: H's group signal killed it. Now the spared
  /// `git` leaves H alone, and no group signal goes where a `git` is.
  func testRetireNeverKillsASparedOrphanGitThroughItsHooksGroup() throws {
    let (tree, hook, git) = try hookWithOrphanGit(cSleeps: "1.5", isRecorded: true)
    let orphan = try XCTUnwrap(tree.orphans.first { $0.process.pid == git }, "git is no orphan: \(tree.orphans)")
    XCTAssertEqual(orphan.origin?.pid, hook, "control: the orphan came under the hook")

    let report = tree.endReport(grace: 0.3, sparing: [orphan.process], neverGit: .eachChild, rootGitWait: 0)

    settle()
    XCTAssertTrue(isRunning(git), "R5-A: retire killed a spared orphan git through its hook's group")
    XCTAssertTrue(report.leftForGit.contains(hook), "the hook its git came from was signalled: \(report)")
  }

  /// R5-A's shape at the click (`.wholeTree`): a `git` on record anywhere in the tree stops every signal. Control: it held before this lane too.
  func testTheClickSendsNothingWhileARecordedOrphanGitRuns() throws {
    let (tree, _, git) = try hookWithOrphanGit(cSleeps: "1.5", isRecorded: true)

    XCTAssertFalse(tree.end(grace: 0.3, neverGit: .wholeTree))

    settle()
    XCTAssertEqual(kill(git, 0), 0)
  }

  /// ⟲ review-mark5 R5-B, mutant "a group signal with no member check": the same, with a `git` that left H's tree before any look recorded it. No look can see it, so the group
  /// signal reads the group's members right before it goes: with a `git` among them, H gets its SIGTERM by pid only. With `.eachChild` (retire) and `.wholeTree` (the click's tree
  /// with H under it).
  func testNoGroupSignalReachesAnUnrecordedOrphanGit() throws {
    for rule in [TrackedProcessTree.GitSparing.eachChild, .wholeTree] {
      let (tree, hook, git) = try hookWithOrphanGit(cSleeps: "0", isRecorded: false)

      _ = tree.endReport(grace: 0.3, neverGit: rule, rootGitWait: 0)

      settle()
      XCTAssertTrue(isRunning(git), "R5-B (\(rule)): an unrecorded orphan git died by its target's group signal")
      XCTAssertTrue(waitUntil { kill(hook, 0) != 0 || self.isZombie(hook) }, "control (\(rule)): the hook itself got its SIGTERM by pid")
    }
  }

  /// ⟲ review-mark5 R5-D control: the click (`.wholeTree`, the hook itself the root) never signals the root's group, so H's orphaned git there lives.
  func testTheClickSparesAnOrphanGitInTheHooksOwnGroup() throws {
    let fifo = try makeFifo("d")
    let pidFile = scratch.appendingPathComponent("d.pids").path
    _ = try spawnRoot(Self.hookWithOrphanGitScript(cSleeps: "0"), pidFile, fifo)
    let pids = try XCTUnwrap(waitForPIDs(in: pidFile), "the tree never started")
    let (hookPID, git) = (pids[0], pids[2])
    extra += [hookPID, git]
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" && self.parent(of: git) == 1 }, "git never started as an orphan")
    let hook = try XCTUnwrap(ProcessStartIdentity.read(pid: hookPID))
    let tree = TrackedProcessTree(root: ProcessStartIdentity(pid: hook.pid, processGroupID: hook.pid, startMicroseconds: hook.startMicroseconds))

    _ = tree.end(grace: 0.3, neverGit: .wholeTree)

    settle()
    XCTAssertTrue(isRunning(git), "the click killed an orphan git in the hook's own group")
  }

  // MARK: Item 3: the root waits for a git its end would reach (R5-C)

  /// ⟲ review-mark5 R5-C, mutant "no wait for the root's git": the root is a PTY session leader, as a pane's CLI is (`script` gives it one). Its own `git`, a direct child in its
  /// group, is left by `.eachChild`; when the root died, the kernel hung up the terminal's foreground group, and git with it. Now the root's signal waits while that `git` runs:
  /// git lives, the root still runs after 0.8 s; once git ends, the root ends.
  func testRetireOfAPTYRootWaitsForItsOwnGitThenEnds() throws {
    let (tree, root, git) = try ptyRootWithOwnGit("c")
    let ended = Beacon()
    let report = ReportBox()
    Thread.detachNewThread {
      report.set(tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 10))
      ended.signal()
    }
    usleep(800_000)
    XCTAssertTrue(isRunning(git), "R5-C: retire's end of the PTY root hung up the root's own git")
    XCTAssertTrue(tree.isRootRunning, "the root was signalled while its git ran")
    XCTAssertFalse(ended.isSignalled, "the end went on while git ran")

    kill(git, SIGKILL)
    XCTAssertTrue(ended.wait(seconds: 8), "the end never went on once git ended")
    XCTAssertEqual(report.value?.isRootLeft, false)
    XCTAssertTrue(waitUntil { kill(root, 0) != 0 || self.isZombie(root) }, "the root never ended once its git did")
  }

  /// ⟲ Mutant "the root goes after its wait whatever runs": a `git` in the root's group that still runs when the wait is over (a hung `git fetch`). The root is left running, a
  /// leak, never a git kill; the end reports it, with git named.
  func testARootWhoseGitOutlivesTheWaitIsLeftRunning() throws {
    let (tree, root, git) = try ptyRootWithOwnGit("l")

    let report = tree.endReport(grace: 0.3, neverGit: .eachChild, rootGitWait: 0.6)

    settle()
    XCTAssertFalse(report.isEnded)
    XCTAssertTrue(report.isRootLeft, "\(report)")
    XCTAssertTrue(report.leftForGit.contains(root), "\(report)")
    XCTAssertEqual(report.gits[git], "git", "\(report)")
    XCTAssertTrue(isRunning(git), "the root's end hung up its git after the wait")
    XCTAssertTrue(tree.isRootRunning, "the root was signalled while its git ran")
  }

  // MARK: Item 8: the sweep's own look for git

  /// ⟲ review-mark5 (mutants of the sweep's git look survived both suites), mutant "the sweep sends SIGKILL without looking for git": a target's TERM trap starts `git` as it
  /// shuts down. The grace (0.09 s) is shorter than its own look's interval (0.1 s), so only the sweep's look can see that `git`: it sends no SIGKILL to it. With `.wholeTree` (the
  /// target the root) and `.eachChild` (the target a direct child of the root).
  func testTheSweepNeverKillsAGitBornInTheGrace() throws {
    for rule in [TrackedProcessTree.GitSparing.wholeTree, .eachChild] {
      let tag = rule == .wholeTree ? "w" : "e"
      let fifo = try makeFifo("s\(tag)")
      let gitFile = scratch.appendingPathComponent("s\(tag).git").path
      let tree: TrackedProcessTree
      if rule == .wholeTree {
        let root = try spawnRoot("$SIG{TERM} = sub { \(Self.forkGit) }; ready(); while (1) { sleep 1 }", gitFile, fifo)
        tree = TrackedProcessTree(root: root)
      } else {
        let hookFile = scratch.appendingPathComponent("s\(tag).hook").path
        let body = "my $h = fork(); if ($h == 0) { POSIX::setsid(); $SIG{TERM} = sub { \(Self.forkGit) }; open(my $f, '>', '\(hookFile)'); close $f; while (1) { sleep 1 } } "
          + "ready(); sleep 30;"
        let root = try spawnRoot(body, gitFile, fifo)
        XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: hookFile) }, "the hook never started")
        tree = TrackedProcessTree(root: root)
        tree.refresh()
        XCTAssertEqual(tree.descendants.count, 1, "the hook was never recorded")
        extra += tree.descendants.map(\.pid)
      }

      _ = tree.endReport(grace: 0.09, neverGit: rule, rootGitWait: 0)

      let git = try XCTUnwrap(waitForPID(in: gitFile), "(\(rule)) the trap never started git")
      extra.append(git)
      settle()
      XCTAssertTrue(isRunning(git), "(\(rule)) the sweep killed a git born in the grace")
    }
  }

  /// ⟲ Mutant "a target found in the grace gets SIGTERM whatever it is left for": a direct child's TERM trap starts `git` at once; the grace's look (every 0.1 s of a 1 s grace)
  /// finds it, leaves its target alone, and sends what it found no SIGTERM.
  func testTheGracesLookNeverSignalsAGitItFound() throws {
    let fifo = try makeFifo("g")
    let gitFile = scratch.appendingPathComponent("g.git").path
    let hookFile = scratch.appendingPathComponent("g.hook").path
    let body = "my $h = fork(); if ($h == 0) { POSIX::setsid(); $SIG{TERM} = sub { \(Self.forkGit) }; open(my $f, '>', '\(hookFile)'); close $f; while (1) { sleep 1 } } "
      + "ready(); sleep 30;"
    let root = try spawnRoot(body, gitFile, fifo)
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: hookFile) }, "the hook never started")
    let tree = TrackedProcessTree(root: root)
    tree.refresh()
    extra += tree.descendants.map(\.pid)

    let report = tree.endReport(grace: 1.0, neverGit: .eachChild, rootGitWait: 0)

    let git = try XCTUnwrap(waitForPID(in: gitFile), "the trap never started git")
    extra.append(git)
    settle()
    XCTAssertTrue(isRunning(git), "the grace's look signalled the git it found")
    XCTAssertFalse(report.isEnded)
  }

  // MARK: Helpers

  /// A TERM trap's body: forks `git hash-object --stdin` reading the fifo `$ARGV[1]`, writes its pid to `$ARGV[0]`. The child unblocks SIGTERM first: a fork inside
  /// perl's handler inherits the mask that blocks it, and a `git` that never sees SIGTERM would hide a SIGTERM sent to it.
  private static let forkGit = #"my $g = fork(); if ($g == 0) { POSIX::sigprocmask(POSIX::SIG_UNBLOCK, POSIX::SigSet->new(POSIX::SIGTERM)); open(STDIN, '<', $ARGV[1]) or POSIX::_exit(126); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); } open(my $f, '>', "$ARGV[0].tmp"); print $f "$g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]);"#

  /// The root forks H, a session leader (a Claude 2.1.318 hook). H forks C; C forks G = `git hash-object --stdin`, writes "H C G", sleeps `cSleeps` and ends, so launchd
  /// takes G, which stays in H's group. `isRecorded`: a look records G while C still holds it. Returns the tree over the root, H and G.
  private func hookWithOrphanGit(cSleeps: String, isRecorded: Bool) throws -> (TrackedProcessTree, pid_t, pid_t) {
    let name = UUID().uuidString.prefix(6)
    let fifo = try makeFifo("o\(name)")
    let pidFile = scratch.appendingPathComponent("o\(name).pids").path
    let root = try spawnRoot(Self.hookWithOrphanGitScript(cSleeps: cSleeps), pidFile, fifo)
    let pids = try XCTUnwrap(waitForPIDs(in: pidFile), "the tree never started")
    let (hook, git) = (pids[0], pids[2])
    extra += [hook, git]
    let tree = TrackedProcessTree(root: root)
    if isRecorded {
      XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
      tree.refresh()
      XCTAssertTrue(tree.descendants.contains { $0.pid == git }, "git was never recorded")
      XCTAssertTrue(waitUntil { self.parent(of: git) == 1 }, "git never left H's tree")
      tree.refresh()
    } else {
      XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" && self.parent(of: git) == 1 }, "git never started as an orphan")
      tree.refresh()
      XCTAssertFalse(tree.descendants.contains { $0.pid == git }, "git was recorded after all")
    }
    XCTAssertEqual(ProcessStartIdentity.read(pid: git)?.processGroupID, hook, "git is not in H's group")
    return (tree, hook, git)
  }

  private static func hookWithOrphanGitScript(cSleeps: String) -> String {
    #"""
    my $h = fork();
    if ($h == 0) {
      POSIX::setsid();
      my $c = fork();
      if ($c == 0) {
        my $g = fork();
        if ($g == 0) { open(STDIN, '<', $ARGV[1]) or POSIX::_exit(126); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); }
        my $hp = getppid();
        open(my $f, ">", "$ARGV[0].tmp"); print $f "$hp $$ $g"; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
        select(undef, undef, undef, CSLEEPS); POSIX::_exit(0);
      }
      sleep 30; POSIX::_exit(0);
    }
    ready(); sleep 30;
    """#.replacingOccurrences(of: "CSLEEPS", with: cSleeps)
  }

  /// A PTY session leader (`script` gives it one, as a pane's CLI has) that starts `git` in its own group, then sleeps. Returns the tree over it, its pid and git's.
  private func ptyRootWithOwnGit(_ name: String) throws -> (TrackedProcessTree, pid_t, pid_t) {
    _ = try makeFifo(name)
    let dir = scratch.path
    let script = "echo $$ > \"$0/\(name).root.tmp\"; mv \"$0/\(name).root.tmp\" \"$0/\(name).root\"; /usr/bin/git hash-object --stdin < \"$0/\(name)\" & "
      + "echo $! > \"$0/\(name).git.tmp\"; mv \"$0/\(name).git.tmp\" \"$0/\(name).git\"; exec /bin/sleep 30"
    _ = try spawn(["/usr/bin/script", "-q", "/dev/null", "/bin/sh", "-c", script, dir], group: 0)
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: dir + "/\(name).git") }, "the PTY root never started git")
    let rootPID = try XCTUnwrap(waitForPID(in: dir + "/\(name).root"))
    let git = try XCTUnwrap(waitForPID(in: dir + "/\(name).git"))
    extra += [rootPID, git]
    XCTAssertTrue(waitUntil { ProcessTable.executableName(of: git) == "git" }, "git never started")
    XCTAssertEqual(ProcessStartIdentity.read(pid: git)?.processGroupID, rootPID, "git is not in the root's group")
    let root = try XCTUnwrap(ProcessStartIdentity.read(pid: rootPID))
    let tree = TrackedProcessTree(root: root)
    tree.refresh()
    return (tree, rootPID, git)
  }

  /// A fifo this test holds open for reading and writing, so a reader never sees its end while the test runs. Close-on-exec (lane-mark16 item 7, review-mark6 R9 F7): without
  /// it every process this test spawned, `git` included, held a writer, so a `git` no tear-down signal reached never saw its end, and outlived the run.
  private func makeFifo(_ name: String) throws -> String {
    let path = scratch.appendingPathComponent(name).path
    XCTAssertEqual(mkfifo(path, 0o600), 0)
    let fd = open(path, O_RDWR | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    holders.append(fd)
    return path
  }

  private func parent(of pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return nil }
    return pid_t(info.pbi_ppid)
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
    let pid = try spawn(["/usr/bin/perl", "-e", script, argument, second], group: 0)
    XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: ready) }, "the root never got ready")
    return try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
  }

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

  private func waitForPID(in file: String) -> pid_t? {
    _ = waitUntil { FileManager.default.fileExists(atPath: file) }
    return Int32(((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Polls up to 5 s.
  private func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<250 where !condition() { usleep(20_000) }
    return condition()
  }

  /// 1.5 s for a death to land, so the next assert reads the outcome.
  private func settle() {
    usleep(1_500_000)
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

/// One end's report, set on the end's thread and read on the test's.
private final class ReportBox: @unchecked Sendable {
  private let lock = NSLock()
  private var report: TrackedProcessTree.EndReport?

  var value: TrackedProcessTree.EndReport? { lock.withLock { report } }

  func set(_ value: TrackedProcessTree.EndReport) {
    lock.withLock { report = value }
  }
}
