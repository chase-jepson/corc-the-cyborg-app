import Darwin
import XCTest
@testable import CommandOSShell

/// PB2a issue 1 (plan §3.4, A5, A6): the bounded spawn core, with tiny local commands only (never
/// claude or codex). Every test has its own deadline; a run that could hang under a mutant runs on
/// its own thread and is waited for with a timeout.
final class BoundedProcessTests: XCTestCase {
  private let temporary = URL(fileURLWithPath: NSTemporaryDirectory())

  private func spec(
    _ path: String, _ arguments: [String], stdin: Data = Data(), inputEnd: BoundedProcessSpec.InputEnd = .afterInput,
    timeout: TimeInterval = 5, killGrace: TimeInterval = 1, stdoutLimit: Int = 1_024 * 1_024
  ) -> BoundedProcessSpec {
    BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: path), arguments: arguments, environment: ["PATH": "/usr/bin:/bin"],
      workingDirectory: temporary, standardInput: stdin, inputEnd: inputEnd, timeout: timeout, killGrace: killGrace,
      stdoutLimit: stdoutLimit, stderrLimit: 4_096)
  }

  /// Runs on a thread of its own and waits at most `limit` seconds, so a blocking mutant fails the
  /// test instead of hanging the suite.
  private func runOnThread(
    _ spec: BoundedProcessSpec, control: BoundedProcessControl = BoundedProcessControl(),
    hooks: BoundedProcessHooks = BoundedProcessHooks(), process: BoundedProcess = BoundedProcess(), limit: TimeInterval,
    prepare: @escaping @Sendable () -> Void = {}
  ) -> BoundedProcessResult? {
    let box = ResultBox()
    let done = expectation(description: "run returned")
    Thread.detachNewThread {
      prepare()
      box.set(process.runBlocking(spec, control: control, hooks: hooks))
      done.fulfill()
    }
    guard XCTWaiter().wait(for: [done], timeout: limit) == .completed else { return nil }
    return box.value
  }

  private func isGone(_ pid: Int32) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
  }

  /// Polls briefly: an orphan killed by a signal is reaped by launchd, not by the runner.
  private func becomesGone(_ pid: Int32) async -> Bool {
    for _ in 0..<40 {
      if isGone(pid) { return true }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return isGone(pid)
  }

  private func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self)
  }

  // MARK: - stdin (A6)

  /// ⟲ A 1 MB prompt arrives whole, then EOF: `wc -c` reads to EOF, prints the count and exits on
  /// its own. Without the EOF after the last byte it would wait for more input until the deadline.
  func testLargeInputArrivesWholeThenEndOfFile() throws {
    let prompt = Data(repeating: UInt8(ascii: "x"), count: 1_024 * 1_024)
    let result = try XCTUnwrap(runOnThread(spec("/usr/bin/wc", ["-c"], stdin: prompt, timeout: 5), limit: 15))
    XCTAssertNil(result.stop, "the child was stopped instead of exiting on EOF")
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines), "1048576")
    XCTAssertEqual(result.standardInputBytesWritten, prompt.count)
  }

  /// A 1 MB prompt to a child that never reads stdin never blocks past the deadline: writes happen
  /// only when poll(2) says the pipe has room, inside the deadline loop (a pipe holds 64 KB).
  func testLargeInputToANonReaderNeverBlocksPastTheDeadline() throws {
    let prompt = Data(repeating: UInt8(ascii: "x"), count: 1_024 * 1_024)
    let start = Date()
    let result = try XCTUnwrap(
      runOnThread(spec("/bin/sleep", ["30"], stdin: prompt, timeout: 0.5, killGrace: 0.3), limit: 8),
      "the run blocked past its deadline")
    XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    XCTAssertEqual(result.stop, .deadline)
    XCTAssertLessThan(result.standardInputBytesWritten, prompt.count)
    XCTAssertTrue(isGone(result.processID))
  }

  /// ⟲ A child that reads part of a 1 MB prompt, then stops reading with stdin still open, never
  /// holds the run past its deadline. poll(2) reports room once the reader drains a little, and a
  /// BLOCKING 64 KB write would then wait for room that never comes; the write end is non-blocking.
  func testLargeInputToAChildThatStopsReadingNeverBlocksPastTheDeadline() throws {
    let prompt = Data(repeating: UInt8(ascii: "x"), count: 1_024 * 1_024)
    let partReader = "dd bs=1000 count=100 of=/dev/null 2>/dev/null; exec sleep 30"
    let start = Date()
    let result = try XCTUnwrap(
      runOnThread(spec("/bin/sh", ["-c", partReader], stdin: prompt, timeout: 1, killGrace: 0.3), limit: 8),
      "the run blocked past its deadline")
    XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    XCTAssertEqual(result.stop, .deadline)
    XCTAssertGreaterThan(result.standardInputBytesWritten, 64 * 1_024, "the child read nothing — the test is void")
    XCTAssertLessThan(result.standardInputBytesWritten, prompt.count)
    XCTAssertTrue(isGone(result.processID))
  }

  /// Held-open input (a probe): stdin stays open after the last byte until a hook says finish.
  func testHeldOpenInputClosesWhenAHookFinishes() throws {
    let hooks = BoundedProcessHooks(didReadStdout: { stdout in
      String(decoding: stdout, as: UTF8.self).contains("ping") ? .finish(within: 3) : .proceed
    })
    let result = try XCTUnwrap(
      runOnThread(spec("/bin/cat", [], stdin: Data("ping\n".utf8), inputEnd: .onFinish), hooks: hooks, limit: 10))
    XCTAssertNil(result.stop)
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(text(result.stdout), "ping\n")
  }

  // MARK: - streaming stdout

  /// Lines reach the hook in order, and an unterminated last line still arrives at the end.
  func testLinesArriveInOrderAndTheUnterminatedLastLineToo() throws {
    let lines = LineRecorder()
    let hooks = BoundedProcessHooks(didReadLine: { lines.append($0) })
    let result = try XCTUnwrap(
      runOnThread(spec("/bin/sh", ["-c", "printf 'one\\ntwo\\nthree'"]), hooks: hooks, limit: 10))
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(lines.texts, ["one", "two", "three"])
  }

  /// ⟲ The retained stdout is capped, but the line stream still gets every line — including a final
  /// 200 KB event far past the cap (Claude's `result` event carries the whole report).
  func testTheLineStreamKeepsAFinalLinePastTheRetentionCap() throws {
    let lines = LineRecorder()
    let hooks = BoundedProcessHooks(didReadLine: { lines.append($0) })
    let script = "i=0; while [ $i -lt 3000 ]; do echo line-$i; i=$((i+1)); done; head -c 200000 /dev/zero | tr '\\\\0' r"
    let result = try XCTUnwrap(
      runOnThread(spec("/bin/sh", ["-c", script], stdoutLimit: 1_024), hooks: hooks, limit: 15))
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(result.stdout.count, 1_024, "the retained stdout ignored its cap")
    XCTAssertEqual(lines.count, 3_001)
    XCTAssertEqual(lines.last?.count, 200_000, "the final line was cut or lost")
  }

  // MARK: - kill semantics (A5)

  /// ⟲ A hook's `.kill` (an attestation mismatch) SIGKILLs at once — no SIGTERM grace. The child
  /// ignores SIGTERM, so a TERM-then-wait stop would take the whole 10 s grace.
  func testAHookKillEndsTheChildAtOnceWithoutTheTermGrace() throws {
    let hooks = BoundedProcessHooks(didReadLine: { line in
      String(decoding: line, as: UTF8.self) == "init" ? .kill : .proceed
    })
    let start = Date()
    let result = try XCTUnwrap(
      runOnThread(
        spec("/bin/sh", ["-c", "trap '' TERM; echo init; while :; do sleep 1; done"], timeout: 20, killGrace: 10),
        hooks: hooks, limit: 25))
    XCTAssertLessThan(Date().timeIntervalSince(start), 3, "the kill waited out the TERM grace")
    XCTAssertEqual(result.stop, .hookKilled)
    XCTAssertEqual(result.termination, .signaled(SIGKILL))
    XCTAssertTrue(isGone(result.processID))
  }

  /// A stop request sends SIGTERM first: a child with default handling ends by SIGTERM.
  func testAStopRequestEndsTheChildBySigterm() async {
    let control = BoundedProcessControl()
    let sleeper = spec("/bin/sleep", ["30"], timeout: 20, killGrace: 10)
    let run = Task { await BoundedProcess().run(sleeper, control: control) }
    try? await Task.sleep(nanoseconds: 300_000_000)
    let start = Date()
    control.stop()
    let result = await run.value
    XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    XCTAssertEqual(result.stop, .stopRequested)
    XCTAssertEqual(result.termination, .signaled(SIGTERM))
  }

  /// ⟲ A kill request during the SIGTERM grace (quit's second step) sends SIGKILL at once.
  func testAKillRequestDuringTheTermGraceKillsAtOnce() async {
    let control = BoundedProcessControl()
    // The script marks itself ready after `trap`; stop() goes out only then (not after a fixed sleep).
    let ready = "/private/tmp/commandos-bp-ready-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: ready) }
    let stubborn = spec(
      "/bin/sh", ["-c", "trap '' TERM; : > '\(ready)'; while :; do sleep 1; done"], timeout: 20, killGrace: 10)
    let run = Task { await BoundedProcess().run(stubborn, control: control) }
    let readyDeadline = Date().addingTimeInterval(10)
    while !FileManager.default.fileExists(atPath: ready), Date() < readyDeadline {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "timed out waiting for the child to ignore SIGTERM")
    let start = Date()
    control.stop()
    try? await Task.sleep(nanoseconds: 300_000_000)
    control.kill()
    let result = await run.value
    XCTAssertLessThan(Date().timeIntervalSince(start), 3, "the kill request waited out the TERM grace")
    XCTAssertEqual(result.termination, .signaled(SIGKILL))
  }

  /// Cancelling the calling task stops the child the same way as a stop request.
  func testCancellingTheTaskStopsTheChild() async {
    let sleeper = spec("/bin/sleep", ["30"], timeout: 20, killGrace: 0.5)
    let run = Task { await BoundedProcess().run(sleeper) }
    try? await Task.sleep(nanoseconds: 300_000_000)
    let start = Date()
    run.cancel()
    let result = await run.value
    XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    XCTAssertEqual(result.stop, .stopRequested)
    XCTAssertTrue(isGone(result.processID))
  }

  /// A stop requested before the start spawns nothing.
  func testAStopBeforeTheStartSpawnsNothing() {
    let control = BoundedProcessControl()
    control.stop()
    let result = BoundedProcess().runBlocking(spec("/bin/sleep", ["30"]), control: control, hooks: BoundedProcessHooks())
    XCTAssertNil(result.identity)
    XCTAssertTrue(result.launchFailed)
  }

  func testAMissingExecutableIsALaunchFailureWithItsError() {
    let result = BoundedProcess().runBlocking(
      spec("/private/tmp/commandos-no-such-binary", []), control: BoundedProcessControl(), hooks: BoundedProcessHooks())
    XCTAssertTrue(result.launchFailed)
    XCTAssertEqual(result.spawnError, ENOENT)
  }

  /// ⟲ The child's grandchildren in its process group die with it at the deadline.
  func testTheDeadlineKillsTheWholeGroup() async throws {
    let result = await BoundedProcess().run(
      spec("/bin/sh", ["-c", "/bin/sleep 30 & echo $!; wait"], timeout: 0.7, killGrace: 0.3))
    XCTAssertEqual(result.stop, .deadline)
    let grandchild = try XCTUnwrap(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
    let isGrandchildGone = await becomesGone(grandchild)
    XCTAssertTrue(isGrandchildGone, "grandchild \(grandchild) survived")
    if !isGrandchildGone { kill(grandchild, SIGKILL) }
  }

  /// ⟲ A descendant that makes itself a new session and group leader (as Codex's MCP server does)
  /// and whose parent has already exited — so it is reparented and outside the group — is still
  /// killed: it was recorded with its start time while the run went on.
  func testADescendantThatLeftTheGroupAndWasOrphanedIsKilled() async throws {
    // perl forks an escapee that calls setsid, prints its pid, and sleeps; perl itself exits after
    // 0.4 s, so the escapee is reparented to launchd. The shell waits long enough to hit the deadline.
    let escape = #"use POSIX; $|=1; my $p = fork; if ($p == 0) { POSIX::setsid(); print "$$\n"; sleep 30; exit 0 } select(undef,undef,undef,0.4); exit 0"#
    let script = "/usr/bin/perl -e '\(escape)'; sleep 30"
    let result = await BoundedProcess().run(spec("/bin/sh", ["-c", script], timeout: 1.5, killGrace: 0.3))
    XCTAssertEqual(result.stop, .deadline)
    let escapee = try XCTUnwrap(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
    let isEscapeeGone = await becomesGone(escapee)
    XCTAssertTrue(isEscapeeGone, "escapee \(escapee) survived the stop")
    if !isEscapeeGone { kill(escapee, SIGKILL) }
  }

  /// ⟲ A recorded descendant whose pid now names another process (a different start time) is never
  /// signalled — here a bystander this test started itself. The same bystander recorded with its
  /// real start time IS killed, so the check can see a kill.
  func testARecordedPIDWithAnotherStartTimeIsNeverSignalled() throws {
    let bystander = try spawnBystander()
    defer { reap(bystander, killing: true) }
    let live = try XCTUnwrap(ProcessStartIdentity.read(pid: bystander))
    let stale = ProcessStartIdentity(
      pid: bystander, processGroupID: live.processGroupID, startMicroseconds: live.startMicroseconds - 1)
    let root = try XCTUnwrap(ProcessStartIdentity.read(pid: getpid()))

    ProcessTreeTracker(root: root, recorded: [stale]).signalDescendants(SIGKILL)
    usleep(100_000)
    XCTAssertFalse(hasEnded(bystander), "a stranger with a reused pid was signalled")

    ProcessTreeTracker(root: root, recorded: [live]).signalDescendants(SIGKILL)
    usleep(100_000)
    XCTAssertTrue(hasEnded(bystander), "control: the matching identity was not signalled")
  }

  /// ⟲ A grandchild that stays in the group but is orphaned before the 100 ms tree watch ever sees
  /// it (the subshell that started it exits at once) is still killed: the group kill reaches it.
  func testAnOrphanStillInTheGroupDiesByTheGroupKill() async throws {
    let result = await BoundedProcess().run(
      spec("/bin/sh", ["-c", "( /bin/sleep 30 & echo $! ); sleep 30"], timeout: 0.7, killGrace: 0.3))
    XCTAssertEqual(result.stop, .deadline)
    let orphan = try XCTUnwrap(Int32(text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)))
    let isOrphanGone = await becomesGone(orphan)
    XCTAssertTrue(isOrphanGone, "orphan \(orphan) survived")
    if !isOrphanGone { kill(orphan, SIGKILL) }
  }

  private func spawnBystander() throws -> pid_t {
    var bystander: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("5"), nil]
    defer { argv.forEach { free($0) } }
    XCTAssertEqual(posix_spawn(&bystander, "/bin/sleep", nil, nil, argv, nil), 0)
    return bystander
  }

  /// Ended = a zombie waiting for this test to reap it (`kill(pid, 0)` still succeeds on a zombie).
  private func hasEnded(_ pid: pid_t) -> Bool {
    var info = siginfo_t()
    return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
  }

  private func reap(_ pid: pid_t, killing: Bool) {
    if killing { kill(pid, SIGKILL) }
    var status: Int32 = 0
    waitpid(pid, &status, 0)
  }

  /// The start hook gets the child's pid, its own process group and its kernel start time before
  /// any output (A5: run.json records pgid + start time at spawn).
  func testTheStartHookGetsThePGIDAndStartTimeFirst() throws {
    let events = LineRecorder()
    let hooks = BoundedProcessHooks(
      didStart: { identity in
        let live = ProcessStartIdentity.read(pid: identity.pid)
        _ = events.append(Data("start pgid=\(identity.processGroupID == identity.pid) same=\(live == identity)".utf8))
      },
      didReadLine: { events.append($0) })
    let result = try XCTUnwrap(runOnThread(spec("/bin/echo", ["out"]), hooks: hooks, limit: 10))
    XCTAssertEqual(events.texts, ["start pgid=true same=true", "out"])
    let identity = try XCTUnwrap(result.identity)
    let started = Date(timeIntervalSince1970: TimeInterval(identity.startMicroseconds) / 1_000_000)
    XCTAssertLessThan(abs(started.timeIntervalSinceNow), 60)
  }

  /// ⟲ `willReap` runs once, after the output, while the dead child is still unreaped: its pid still
  /// reads as the same process, so cleanup keyed by that pid can only touch the child's own things.
  func testWillReapSeesTheDeadChildBeforeItIsReaped() throws {
    let events = LineRecorder()
    let hooks = BoundedProcessHooks(
      didReadLine: { events.append($0) },
      willReap: { identity in
        let present = ProcessStartIdentity.read(pid: identity.pid)
        _ = events.append(Data("reap same=\(present.map(identity.isSameProcess) ?? false)".utf8))
      })
    let result = try XCTUnwrap(runOnThread(spec("/bin/echo", ["out"]), hooks: hooks, limit: 10))
    XCTAssertEqual(events.texts, ["out", "reap same=true"])
    XCTAssertTrue(isGone(result.processID), "the child was not reaped after the hook")
  }

  // MARK: - suspended start (review L4)

  private func markerURL() -> URL {
    temporary.appendingPathComponent("commandos-bounded-marker-\(UUID().uuidString)")
  }

  /// A runner that records each resume of a suspended child.
  private func resumeRecording(_ resumes: LineRecorder) -> BoundedProcess {
    BoundedProcess(uptime: BoundedProcess.awakeUptime, didResume: { _ in _ = resumes.append(Data("resume".utf8)) })
  }

  /// ⟲ The child runs no instruction until the start hook (which records it in run.json) returns:
  /// its only action is to create a marker, and the marker never appears during the 1.5 s hook, then
  /// does after the resume. A child that ran at once could outlive an app crash inside the hook with
  /// no record naming it. The deadline starts at the resume: a hook longer than the timeout does not
  /// time the child out.
  func testTheChildRunsNothingUntilTheStartHookReturns() throws {
    let marker = markerURL()
    defer { try? FileManager.default.removeItem(at: marker) }
    let duringHook = LineRecorder()
    let hooks = BoundedProcessHooks(didStart: { _ in
      let end = Date().addingTimeInterval(1.5)
      while Date() < end, !markerExists(marker) { usleep(10_000) }
      _ = duringHook.append(Data("marker=\(markerExists(marker))".utf8))
    })
    let resumes = LineRecorder()
    let result = try XCTUnwrap(
      runOnThread(
        spec("/usr/bin/touch", [marker.path], timeout: 1), hooks: hooks, process: resumeRecording(resumes), limit: 15))
    XCTAssertEqual(duringHook.texts, ["marker=false"], "the child ran before the start hook returned")
    XCTAssertEqual(resumes.count, 1)
    XCTAssertNil(result.stop, "the hook's time counted against the deadline")
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertTrue(markerExists(marker), "the child never ran after the hook")
  }

  /// ⟲ A stop asked for while the start hook runs ends the still-suspended child by SIGKILL at once,
  /// with no SIGTERM grace. Resumed first, the child would end by the stop's SIGTERM instead.
  func testAStopDuringTheStartHookKillsTheChildBeforeItRuns() throws {
    let marker = markerURL()
    defer { try? FileManager.default.removeItem(at: marker) }
    let control = BoundedProcessControl()
    let reaped = LineRecorder()
    let hooks = BoundedProcessHooks(
      didStart: { _ in control.stop() },
      willReap: { _ in _ = reaped.append(Data("reap".utf8)) })
    let start = Date()
    let result = try XCTUnwrap(
      runOnThread(
        spec("/usr/bin/touch", [marker.path], timeout: 20, killGrace: 10), control: control, hooks: hooks, limit: 25))
    XCTAssertLessThan(Date().timeIntervalSince(start), 5, "the stop waited out the TERM grace")
    XCTAssertEqual(result.stop, .stopRequested)
    XCTAssertEqual(result.termination, .signaled(SIGKILL), "the child was resumed before the stop")
    XCTAssertEqual(reaped.texts, ["reap"])
    XCTAssertTrue(isGone(result.processID))
    XCTAssertFalse(markerExists(marker), "the stopped child ran")
  }

  /// ⟲ A kill asked for from the start hook — what the Playbooks runner does when run.json cannot
  /// name the child (A5) — ends it before it runs, with the kill as the reason, however slow the
  /// failing save was (the hook gives the child up to 1 s to show it ran). It is never resumed: a
  /// resume that the kill follows within microseconds would leave no marker, so the runner reports
  /// each resume.
  func testAKillFromTheStartHookEndsTheChildBeforeItRuns() throws {
    let marker = markerURL()
    defer { try? FileManager.default.removeItem(at: marker) }
    let control = BoundedProcessControl()
    let hooks = BoundedProcessHooks(didStart: { _ in
      let end = Date().addingTimeInterval(1)
      while Date() < end, !markerExists(marker) { usleep(10_000) }
      control.kill()
    })
    let resumes = LineRecorder()
    let result = try XCTUnwrap(
      runOnThread(
        spec("/usr/bin/touch", [marker.path], timeout: 20, killGrace: 10), control: control, hooks: hooks,
        process: resumeRecording(resumes), limit: 25))
    XCTAssertEqual(resumes.count, 0, "the killed child was resumed")
    XCTAssertEqual(result.stop, .killRequested)
    XCTAssertEqual(result.termination, .signaled(SIGKILL))
    XCTAssertTrue(isGone(result.processID))
    XCTAssertFalse(markerExists(marker), "the killed child ran")
  }

  /// ⟲ A stopped child has not exited. Darwin's waitid reports a stopped child even without WSTOPPED;
  /// read as an exit, the run would end it 0.5 s later with no stop reason, as if it had ended on its
  /// own. It runs to its deadline instead, and the stop's SIGTERM ends it (macOS ends a stopped
  /// process on a signal whose default action is to end it).
  func testAStoppedChildIsNotReadAsExited() throws {
    let result = try XCTUnwrap(
      runOnThread(spec("/bin/sh", ["-c", "kill -STOP $$; echo resumed"], timeout: 1.5, killGrace: 0.3), limit: 10))
    XCTAssertEqual(result.stop, .deadline, "the stopped child was read as exited")
    XCTAssertEqual(result.termination, .signaled(SIGTERM))
    XCTAssertEqual(text(result.stdout), "")
  }

  /// ⟲ A stop reaches a child that is stopped and handles SIGTERM: a SIGCONT follows the SIGTERM, so
  /// the handler runs at once and the child exits on its own terms. Without the SIGCONT the SIGTERM
  /// stays pending, and only the SIGKILL after the 10 s grace ends the child.
  func testAStoppedChildWithATermHandlerGetsToRunIt() throws {
    let script = #"$|=1; $SIG{TERM} = sub { print "term\n"; exit 0 }; kill "STOP", $$; sleep 30"#
    let start = Date()
    let result = try XCTUnwrap(
      runOnThread(spec("/usr/bin/perl", ["-e", script], timeout: 1, killGrace: 10), limit: 20))
    XCTAssertLessThan(Date().timeIntervalSince(start), 5, "the stop waited out the TERM grace")
    XCTAssertEqual(result.stop, .deadline)
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(text(result.stdout), "term\n")
  }

  /// ⟲ A child that moves itself into another process group (here this test's own) is out of the
  /// group a stop signals. It still gets the stop, by its pid, and is reaped within the bound.
  /// Signalled only through its first group, it would outlive every stop, and the reap would wait
  /// for it forever.
  func testAChildThatJoinsAnotherGroupIsStillStoppedAndReaped() throws {
    let started = PIDBox()
    let join = #"use POSIX; POSIX::setpgid(0, getpgrp(getppid())) or exit 3; $|=1; print getpgrp(0), "\n"; sleep 30"#
    let hooks = BoundedProcessHooks(didStart: { started.set($0.pid) })
    let finished = runOnThread(spec("/usr/bin/perl", ["-e", join], timeout: 1, killGrace: 0.3), hooks: hooks, limit: 10)
    // A run that hangs in its reap still holds the child unreaped, so this pid is still the child's.
    if finished == nil, let pid = started.value { kill(pid, SIGKILL) }
    let result = try XCTUnwrap(finished, "the run never reaped the child")
    XCTAssertEqual(
      text(result.stdout).trimmingCharacters(in: .whitespacesAndNewlines), String(getpgrp()),
      "the child did not join this test's group — the test is void")
    XCTAssertEqual(result.stop, .deadline)
    XCTAssertEqual(result.termination, .signaled(SIGTERM))
    XCTAssertTrue(isGone(result.processID))
  }

  // MARK: - signal mask (binding lesson, 2026-09-30)

  /// ⟲ A child spawned from a thread that blocks every signal, in a process that ignores SIGINT and
  /// SIGHUP, starts with an empty mask and default handling — and a stop's SIGTERM ends it. Without
  /// POSIX_SPAWN_SETSIGMASK the child inherits the blocked mask (exec keeps it) and only the SIGKILL
  /// after the 10 s grace would end it; without POSIX_SPAWN_SETSIGDEF it keeps the ignored ones.
  func testAChildFromASignalBlockingThreadStartsCleanAndSigtermEndsIt() throws {
    let report = #"""
      use POSIX qw(:signal_h); $|=1;
      my $old = POSIX::SigSet->new; sigprocmask(SIG_BLOCK, POSIX::SigSet->new, $old);
      my @out;
      for my $name (qw(TERM INT HUP PIPE QUIT WINCH)) {
        my $num = eval "SIG$name"; my $act = POSIX::SigAction->new; sigaction($num, undef, $act);
        push @out, "$name:" . ($old->ismember($num) ? "blocked" : "open") . "/" . ($act->handler eq "IGNORE" ? "ignored" : "default");
      }
      print join(" ", @out), "\n"; sleep 30;
      """#
    let control = BoundedProcessControl()
    let firstLine = LineRecorder()
    let hooks = BoundedProcessHooks(didReadLine: { line in
      _ = firstLine.append(line)
      control.stop()
      return .proceed
    })
    let start = Date()
    let result = try XCTUnwrap(
      runOnThread(
        spec("/usr/bin/perl", ["-e", report], timeout: 20, killGrace: 10), control: control, hooks: hooks, limit: 25,
        prepare: {
          var all = sigset_t()
          sigfillset(&all)
          pthread_sigmask(SIG_BLOCK, &all, nil)
          signal(SIGINT, SIG_IGN)
          signal(SIGHUP, SIG_IGN)
        }))
    signal(SIGINT, SIG_DFL)
    signal(SIGHUP, SIG_DFL)

    XCTAssertEqual(
      firstLine.texts.first,
      "TERM:open/default INT:open/default HUP:open/default PIPE:open/default QUIT:open/default WINCH:open/default")
    XCTAssertEqual(result.termination, .signaled(SIGTERM), "SIGTERM did not end the child")
    XCTAssertLessThan(Date().timeIntervalSince(start), 5, "the stop waited for the SIGKILL grace")
  }
}

private func markerExists(_ url: URL) -> Bool {
  FileManager.default.fileExists(atPath: url.path)
}

/// Collects what hooks see, from the run's thread.
private final class LineRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [Data] = []

  func append(_ line: Data) -> BoundedProcessDecision {
    lock.withLock { lines.append(line) }
    return .proceed
  }

  var count: Int { lock.withLock { lines.count } }
  var last: Data? { lock.withLock { lines.last } }
  var texts: [String] { lock.withLock { lines.map { String(decoding: $0, as: UTF8.self) } } }
}

private final class PIDBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Int32?

  func set(_ pid: Int32) { lock.withLock { stored = pid } }
  var value: Int32? { lock.withLock { stored } }
}

private final class ResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: BoundedProcessResult?

  func set(_ result: BoundedProcessResult) { lock.withLock { stored = result } }
  var value: BoundedProcessResult? { lock.withLock { stored } }
}
