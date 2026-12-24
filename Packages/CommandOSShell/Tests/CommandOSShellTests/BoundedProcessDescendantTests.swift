import Darwin
import XCTest
@testable import CommandOSShell

/// PP3 #1 (O5, A4): the tree watch reports each descendant it records, so a run can write it to
/// `run.json` before a crash could lose it. Tiny local commands only; every run has a deadline.
final class BoundedProcessDescendantTests: XCTestCase {
  private let temporary = URL(fileURLWithPath: NSTemporaryDirectory())

  /// ⟲ Each new descendant reaches `didRecordDescendants` exactly once, with its start time and the
  /// group it was in when seen, while the run goes on and before `willReap`. A leaves the CLI's
  /// session (setsid); B is born in A's new session, so its group is A's, never the CLI's.
  func testEachRecordedDescendantIsReportedOnceWithItsGroupAndStartTime() throws {
    let script = #"""
      use POSIX; $| = 1;
      my $x = fork;
      if ($x == 0) { POSIX::setsid(); my $y = fork; if ($y == 0) { sleep 30; exit 0 } print "$$ $y\n"; sleep 30; exit 0 }
      sleep 30;
      """#
    let events = DescendantEvents()
    let hooks = BoundedProcessHooks(
      didReadLine: { line in
        events.note(line: String(decoding: line, as: UTF8.self))
        return .proceed
      },
      didRecordDescendants: { events.record($0) },
      willReap: { _ in events.noteReap() })
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script],
      environment: ["PATH": "/usr/bin:/bin"], workingDirectory: temporary, standardInput: Data(), inputEnd: .afterInput,
      timeout: 1.5, killGrace: 0.3, stdoutLimit: 4_096, stderrLimit: 4_096)

    let result = try XCTUnwrap(runOnThread(spec, hooks: hooks, limit: 15))
    let pids = (events.line ?? "").split(separator: " ").compactMap { Int32($0) }
    defer { pids.forEach { if !isGone($0) { kill($0, SIGKILL) } } }

    XCTAssertEqual(result.stop, .deadline)
    XCTAssertEqual(pids.count, 2, "the escapees never printed their pids")
    guard pids.count == 2 else { return }
    let (escapee, grandchild) = (pids[0], pids[1])
    let reported = events.reported
    XCTAssertEqual(reported.filter { $0.pid == escapee }.count, 1, "A reported \(reported)")
    XCTAssertEqual(reported.filter { $0.pid == grandchild }.count, 1, "B reported \(reported)")
    XCTAssertEqual(reported.first { $0.pid == grandchild }?.processGroupID, escapee, "B's group is A's")
    for identity in reported {
      let started = Date(timeIntervalSince1970: TimeInterval(identity.startMicroseconds) / 1_000_000)
      XCTAssertLessThan(abs(started.timeIntervalSinceNow), 60, "\(identity) has no kernel start time")
    }
    XCTAssertFalse(events.reportedAfterReap, "a descendant was reported after willReap")
    XCTAssertTrue(waitUntilGone(escapee) && waitUntilGone(grandchild), "the stop left a recorded escapee running")
  }

  /// ⟲ A run whose child starts nothing reports no descendant at all: the hook is for news only, so
  /// a run's `run.json` is not rewritten on every look at the tree.
  func testAChildWithoutDescendantsReportsNone() throws {
    let events = DescendantEvents()
    let hooks = BoundedProcessHooks(didRecordDescendants: { events.record($0) })
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["0.4"], environment: [:],
      workingDirectory: temporary, standardInput: Data(), inputEnd: .afterInput, timeout: 5, killGrace: 0.3,
      stdoutLimit: 4_096, stderrLimit: 4_096)

    let result = try XCTUnwrap(runOnThread(spec, hooks: hooks, limit: 10))

    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(events.batches, 0)
  }

  /// ⟲ Review L4: what only the last look before the reap finds is killed, not reported — the run is
  /// over, and a failed save of a record it no longer needs must not fail it. A leaves the CLI's group
  /// with its output closed and is recorded. A handshake makes the order exact under any load: the
  /// look that records A tells A to go (a file) and holds the run's thread — so no look runs — until
  /// the CLI is gone. Meanwhile A starts B, writes B's pid, and only then ends the CLI. So B exists
  /// before the final look and after every other one, and its pid is on disk before the run can end.
  /// B leads a group of its own before its pid is written (A and B both call `setpgid`, so neither
  /// waits for the other): the kill of A's group misses it, and only the last look can find it.
  func testWhatTheLastLookFindsIsKilledNotReported() throws {
    let pidFile = temporary.appendingPathComponent("commandos-last-look-\(UUID().uuidString)").path
    defer { ["", ".tmp", ".go"].forEach { try? FileManager.default.removeItem(atPath: pidFile + $0) } }
    let script = #"""
      use POSIX;
      my $x = fork;
      if ($x == 0) {
        POSIX::setsid();
        open(STDOUT, ">", "/dev/null"); open(STDERR, ">", "/dev/null");
        for (1..1000) { last if -e "$ARGV[0].go"; select(undef, undef, undef, 0.01) }
        exit 1 unless -e "$ARGV[0].go";
        my $y = fork;
        if ($y == 0) { POSIX::setpgid(0, 0); sleep 30; exit 0 }
        POSIX::setpgid($y, $y) or exit 1;
        open(my $f, ">", "$ARGV[0].tmp"); print $f $y; close $f; rename("$ARGV[0].tmp", $ARGV[0]);
        kill "TERM", getppid();
        sleep 30; exit 0;
      }
      sleep 30;
      """#
    let events = DescendantEvents()
    let hooks = BoundedProcessHooks(
      didStart: { events.noteStart($0.pid) },
      didRecordDescendants: { batch in
        events.record(batch)
        guard events.batches == 1, let cli = events.rootPid else { return }
        FileManager.default.createFile(atPath: pidFile + ".go", contents: nil)
        for _ in 0..<1_000 where !SpawnedChild.hasExited(cli) { usleep(10_000) }
      })
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script, pidFile],
      environment: ["PATH": "/usr/bin:/bin"], workingDirectory: temporary, standardInput: Data(), inputEnd: .afterInput,
      timeout: 10, killGrace: 0.3, stdoutLimit: 4_096, stderrLimit: 4_096)

    let result = try XCTUnwrap(runOnThread(spec, hooks: hooks, limit: 15))
    let lateChild = try XCTUnwrap(
      Int32((try? String(contentsOfFile: pidFile, encoding: .utf8)) ?? ""), "A never started B")
    let reported = events.reported
    defer { ([lateChild] + reported.map(\.pid)).forEach { if !isGone($0) { kill($0, SIGKILL) } } }

    XCTAssertEqual(result.termination, .signaled(SIGTERM))
    XCTAssertEqual(reported.count, 1, "only A was seen while the run went on: \(reported)")
    XCTAssertFalse(reported.contains { $0.pid == lateChild }, "B was reported after the final kill")
    XCTAssertTrue(waitUntilGone(lateChild), "the last look did not kill B")
    XCTAssertTrue(reported.allSatisfy { waitUntilGone($0.pid) }, "the last look did not kill A")
  }

  /// ⟲ A child the watch listed under its parent is recorded even when the parent exits before the
  /// child is read — a double fork does exactly that, and it is the escapee PP3 must not lose. The
  /// listing is taken while the parent runs; the read comes after it exited and the child was
  /// reparented to launchd.
  func testAListedChildIsRecordedWhenItsParentExitsBeforeTheRead() throws {
    let script = #"use POSIX; my $c = fork; if ($c == 0) { POSIX::setsid(); exec "/bin/sleep", "10" } select(undef, undef, undef, 0.3); exit 0"#
    var parent: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/perl"), strdup("-e"), strdup(script), nil]
    let envp: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
    defer { (argv + envp).forEach { free($0) } }
    XCTAssertEqual(posix_spawn(&parent, "/usr/bin/perl", nil, nil, argv, envp), 0)
    defer {
      kill(parent, SIGKILL)
      var status: Int32 = 0
      waitpid(parent, &status, 0)
    }
    let root = try XCTUnwrap(ProcessStartIdentity.read(pid: parent))
    var listed: [Int32] = []
    for _ in 0..<100 where listed.isEmpty {
      listed = ProcessTable.children(of: parent)
      if listed.isEmpty { usleep(10_000) }
    }
    let child = try XCTUnwrap(listed.first.flatMap { ProcessStartIdentity.read(pid: $0) }, "the parent forked nothing")
    defer { if child.isStillPresent { kill(child.pid, SIGKILL) } }
    var info = siginfo_t()
    for _ in 0..<100 where !(waitid(P_PID, id_t(parent), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == parent) {
      usleep(20_000)
    }
    for _ in 0..<100 where ProcessStartIdentity.read(pid: child.pid, parent: 1) == nil { usleep(20_000) }
    XCTAssertNotNil(ProcessStartIdentity.read(pid: child.pid, parent: 1), "the child must be reparented by now")
    var tracker = ProcessTreeTracker(root: root, children: { $0 == parent ? listed : [] })

    let recorded = tracker.refresh()

    XCTAssertTrue(recorded.contains { $0.isSameProcess(as: child) }, "the double-forked child was dropped: \(recorded)")
  }

  // MARK: - Helpers

  private func runOnThread(
    _ spec: BoundedProcessSpec, hooks: BoundedProcessHooks, limit: TimeInterval
  ) -> BoundedProcessResult? {
    let box = DescendantResultBox()
    let done = expectation(description: "run returned")
    Thread.detachNewThread {
      box.set(BoundedProcess().runBlocking(spec, control: BoundedProcessControl(), hooks: hooks))
      done.fulfill()
    }
    guard XCTWaiter().wait(for: [done], timeout: limit) == .completed else { return nil }
    return box.value
  }

  private func isGone(_ pid: Int32) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
  }

  /// Polls briefly: a killed orphan is reaped by launchd, not by the runner.
  private func waitUntilGone(_ pid: Int32) -> Bool {
    for _ in 0..<40 where !isGone(pid) { usleep(50_000) }
    return isGone(pid)
  }
}

/// What the hooks saw, from the run's thread.
private final class DescendantEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var identities: [ProcessStartIdentity] = []
  private var batchCount = 0
  private var firstLine: String?
  private var isReaped = false
  private var isLate = false
  private var root: Int32?

  func record(_ batch: [ProcessStartIdentity]) {
    lock.withLock {
      identities += batch
      batchCount += 1
      if isReaped { isLate = true }
    }
  }

  func note(line: String) { lock.withLock { if firstLine == nil { firstLine = line } } }
  func noteReap() { lock.withLock { isReaped = true } }
  func noteStart(_ pid: Int32) { lock.withLock { root = pid } }

  var reported: [ProcessStartIdentity] { lock.withLock { identities } }
  var batches: Int { lock.withLock { batchCount } }
  var line: String? { lock.withLock { firstLine } }
  var reportedAfterReap: Bool { lock.withLock { isLate } }
  var rootPid: Int32? { lock.withLock { root } }
}

private final class DescendantResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: BoundedProcessResult?

  func set(_ result: BoundedProcessResult) { lock.withLock { stored = result } }
  var value: BoundedProcessResult? { lock.withLock { stored } }
}
