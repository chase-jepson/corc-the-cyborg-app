import CommandOSShell
import Darwin
import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// PP3 review MED-1: the sweep stops a proven process before it can start one that escapes. A
/// recorded process P keeps spawning grandchildren G that escape at once: C forks G after setsid,
/// then C exits, so G is orphaned in its own session, runs an OS binary and shows no tag. A G born
/// after P is stopped can't exist; without the stop P keeps making them until its SIGKILL. Real
/// processes with hard deadlines (P quits at 10 s, each G at 10 s); tearDown kills every process the
/// test spawned or the forker wrote down (`killEverythingRecorded`).
final class RunTreeSweepFreezeTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var learned: [ProcessStartIdentity] = []
  private var children: [pid_t] = []
  private var pidFile: String { scratch.url("g.pids").path }
  /// Each C writes its pid here before its setsid.
  private var childPidFile: String { scratch.url("c.pids").path }
  private var testStart: UInt64 = 0

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    testStart = UInt64(Date().timeIntervalSince1970 * 1_000_000)
  }

  override func tearDown() {
    usleep(100_000)
    killEverythingRecorded()
    scratch?.remove()
  }

  /// On every way out, a failed assertion included. A STOPPED perl (ppid 1) outlived a run (review,
  /// 2026-10-02); with the old teardown, a sweep mutant that stops and never kills left 94. A stopped
  /// process ignores SIGTERM until continued, and a C that called setsid leads a group that was
  /// orphaned already, so the kernel's SIGHUP for an orphaned stopped group never comes. SIGKILL ends a
  /// stopped process at once. Each spawned child and its group go first, so P makes no more C; then
  /// each written C's group, and every C and G written down by pid and start time, until a pass finds
  /// none left. One still there fails the test.
  private func killEverythingRecorded() {
    for child in children {
      // Ours and not reaped yet, so the pid and the group id are still its own.
      killpg(child, SIGKILL)
      kill(child, SIGKILL)
      var status: Int32 = 0
      waitpid(child, &status, 0)
    }
    var left: [ProcessStartIdentity] = []
    for _ in 0..<100 {
      // Every C's group, the C alive or not (review-nits1002 LOW-2): a G stopped before it wrote its
      // pid stays in it after its C is gone (90 did, under sweep mutants). A pid is not handed out
      // again while a group with that id exists, so the id still names that C's group.
      for c in pids(in: childPidFile) { killpg(c, SIGKILL) }
      left = recordedProcesses().compactMap { recorded in
        ProcessStartIdentity.read(pid: recorded.pid).flatMap { $0.isSameProcess(as: recorded) ? $0 : nil }
      }
      guard !left.isEmpty else { return }
      for process in left {
        if process.processGroupID == process.pid { killpg(process.pid, SIGKILL) }
        kill(process.pid, SIGKILL)
      }
      usleep(20_000)
    }
    XCTFail("\(Set(left.map(\.pid)).sorted()) outlived the teardown")
  }

  /// Every process this test learned of, and every C and G the forker wrote down that started after
  /// the test did. The spawned children are reaped already.
  private func recordedProcesses() -> [ProcessStartIdentity] {
    let written = (pids(in: childPidFile) + pids(in: pidFile)).compactMap { pid in
      ProcessStartIdentity.read(pid: pid).flatMap { $0.startMicroseconds >= testStart ? $0 : nil }
    }
    return (learned + written).filter { !children.contains($0.pid) }
  }

  /// ⟲ No tag scan (the tag is not a UUID): the stops alone keep P from making escapees once the
  /// sweep has started. Without any SIGSTOP, 9–10 escaped in the review's runs.
  func testNoGrandchildEscapesAfterTheSweepStartsWhenNoScanRuns() async throws {
    let escaped = try await escapesDuringSweep(tag: "not-a-uuid")
    XCTAssertLessThanOrEqual(escaped, 2, "\(escaped) grandchildren escaped after the sweep started")
  }

  /// ⟲ With a valid tag, the scan reads every process of the user; P is stopped before it starts.
  /// With the scan first, 1–3 escaped in the review's runs (so this one is a statistical guard; the
  /// order test below is the exact one).
  func testNoGrandchildEscapesAfterTheSweepStartsWithATagScan() async throws {
    let escaped = try await escapesDuringSweep(tag: UUID().uuidString)
    XCTAssertLessThanOrEqual(escaped, 2, "\(escaped) grandchildren escaped after the sweep started (tag scan)")
  }

  /// ⟲ The exact order: when the tag scan runs, every recorded process is already stopped, and each
  /// tagged process is stopped the moment the scan hands it over — before the scan reads the rest.
  func testRecordedProcessesStopBeforeTheScanAndTaggedOnesAsFound() async throws {
    let tag = UUID().uuidString
    let recorded = try spawn("/bin/sleep", ["10"], environment: [])
    let tagged = try spawn(
      "/usr/bin/python3", ["-c", "import time; time.sleep(10)"], environment: ["COMMANDOS_AUDIT_RUN=\(tag)"])
    let p = try XCTUnwrap(ProcessStartIdentity.read(pid: recorded))
    learned.append(p)
    XCTAssertTrue(
      waitUntil { ProcessTable.environment(of: tagged)?.contains("COMMANDOS_AUDIT_RUN=\(tag)") == true },
      "the tagged python's environment can't be read")
    var record = Self.record()
    record.processTree = RunProcessTree(environmentTag: tag).recording([p], isPresent: { _ in true })
    var recordedAtScan: [UInt32] = []
    var taggedAsFound: [UInt32] = []

    let result = await RunTreeSweep.killDescendants(of: record) { entry, whenFound in
      recordedAtScan.append(Self.status(recorded))
      return ProcessTable.processes(carrying: entry) { found in
        whenFound(found)
        if found.pid == tagged { taggedAsFound.append(Self.status(tagged)) }
      }
    }

    XCTAssertFalse(recordedAtScan.isEmpty, "the scan never ran")
    XCTAssertEqual(recordedAtScan.first, UInt32(SSTOP), "the recorded process ran during the scan")
    XCTAssertEqual(taggedAsFound.first, UInt32(SSTOP), "the tagged process ran on after the scan found it")
    XCTAssertEqual(result.killed, [recorded, tagged].sorted())
  }

  // MARK: - Helpers

  private static func record() -> PlaybookRunRecord {
    PlaybookRunRecord(
      runID: "2026-10-01-120000-ffff", playbook: FakeRunSteps.key, projectFolder: FakeRunSteps.key.repository,
      trigger: .runNow, slot: nil, startedAt: Date(timeIntervalSince1970: 1_000))
  }

  private static func status(_ pid: pid_t) -> UInt32 {
    RunProcessReaper.info(of: pid)?.pbi_status ?? 0
  }

  /// Sweeps a recorded P that forks every 2 ms; returns how many G born after the sweep started
  /// are still running after it.
  private func escapesDuringSweep(tag: String) async throws -> Int {
    let script = scratch.url("forker.pl")
    try scratch.write(
      #"""
      use POSIX; $| = 1;
      $SIG{CHLD} = 'IGNORE';
      my ($file, $cfile) = @ARGV;
      my $end = time + 10;
      while (time < $end) {
        my $c = fork;
        if (defined $c && $c == 0) {
          open(my $cf, ">>", $cfile); syswrite($cf, "$$\n"); close $cf;
          POSIX::setsid();
          my $g = fork;
          if (defined $g && $g == 0) {
            open(my $f, ">>", $file); syswrite($f, "$$\n"); close $f;
            exec "/bin/sleep", "10";
          }
          POSIX::_exit(0);
        }
        select(undef, undef, undef, 0.002);
      }
      """#, to: script)
    let forker = try spawn("/usr/bin/perl", [script.path, pidFile, childPidFile], environment: [])
    let p = try XCTUnwrap(ProcessStartIdentity.read(pid: forker))
    learned.append(p)
    XCTAssertTrue(waitUntil { self.pids(in: self.pidFile).count >= 3 }, "the forker made no grandchildren")
    var record = Self.record()
    record.processTree = RunProcessTree(environmentTag: tag).recording([p], isPresent: { _ in true })

    let start = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    let result = await RunTreeSweep.killDescendants(of: record)
    usleep(400_000)

    XCTAssertTrue(result.killed.contains(forker), "the recorded forker was not killed")
    var escaped = 0
    for pid in pids(in: pidFile) {
      guard let identity = ProcessStartIdentity.read(pid: pid) else { continue }
      learned.append(identity)
      if RunProcessReaper.isRunning(pid), identity.startMicroseconds >= start { escaped += 1 }
    }
    return escaped
  }

  private func pids(in path: String) -> [Int32] {
    ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int32($0) }
  }

  /// In a group of its own, so no sweep guard about this process's group decides the test. Its input
  /// and output are /dev/null: a process left behind holding the test's output kept `swift test`
  /// waiting until its time limit.
  private func spawn(_ path: String, _ arguments: [String], environment: [String]) throws -> pid_t {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
    posix_spawnattr_setpgroup(&attributes, 0)
    var files: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&files)
    defer { posix_spawn_file_actions_destroy(&files) }
    posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0)
    var pid: pid_t = 0
    let argv = ([path] + arguments).map { strdup($0) } + [nil]
    let envp = (environment + ["PATH=/usr/bin:/bin"]).map { strdup($0) } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    let status = posix_spawn(&pid, path, &files, &attributes, argv, envp)
    guard status == 0 else { throw NSError(domain: "spawn", code: Int(status)) }
    children.append(pid)
    return pid
  }

  private func waitUntil(seconds: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      usleep(20_000)
    }
    return condition()
  }
}
