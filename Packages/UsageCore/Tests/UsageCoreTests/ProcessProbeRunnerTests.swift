import Darwin
import XCTest
@testable import UsageCore

/// S1.8 — the bounded runner, with tiny local commands only (never claude or codex).
final class ProcessProbeRunnerTests: XCTestCase {
  private func command(
    _ path: String, _ arguments: [String], stdin: String = "", timeout: TimeInterval = 5,
    isAnswered: @escaping @Sendable (Data) -> Bool = { _ in false }
  ) -> ProbeCommand {
    ProbeCommand(
      executableURL: URL(fileURLWithPath: path), arguments: arguments, environment: ["PATH": "/usr/bin:/bin"],
      workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()), standardInput: Data(stdin.utf8),
      timeout: timeout, isAnswered: isAnswered)
  }

  private func isGone(_ pid: Int32) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
  }

  /// ⟲ A hung child is killed at the timeout and reaped — no zombie (kill(pid, 0) → ESRCH).
  func testTimeoutKillsAndReapsTheChild() async {
    let start = Date()
    let result = await ProcessProbeRunner(killGrace: 0.5).run(command("/bin/sleep", ["30"], timeout: 0.5))
    let elapsed = Date().timeIntervalSince(start)
    XCTAssertTrue(result.timedOut)
    XCTAssertLessThan(elapsed, 5, "the runner waited for sleep instead of stopping it")
    XCTAssertGreaterThan(result.processID, 0)
    XCTAssertTrue(isGone(result.processID), "child still exists (running or zombie)")
  }

  /// ⟲ Cancelling the probe's task ("Turn usage off") stops a hung child at once — long before its
  /// 20 s timeout — and reaps it.
  func testCancellingTheProbeStopsTheChildAtOnce() async {
    let runner = ProcessProbeRunner(killGrace: 0.3)
    let hung = command("/bin/sleep", ["30"], timeout: 20)
    let probe = Task { await runner.run(hung) }
    try? await Task.sleep(for: .milliseconds(300))
    let start = Date()
    probe.cancel()
    let result = await probe.value
    XCTAssertLessThan(Date().timeIntervalSince(start), 5, "the cancelled probe ran on to its timeout")
    XCTAssertGreaterThan(result.processID, 0)
    XCTAssertTrue(isGone(result.processID), "child still exists (running or zombie)")
  }

  /// ⟲ Re-review #2: the deadline runs on the runner's own clock, which stops while the Mac sleeps —
  /// wall time alone (a Mac asleep mid-probe) is not a timeout. Here that clock never moves, so a
  /// child that answers after 1 s is not stopped at its 0.3 s timeout.
  func testWallTimeTheProbeClockDoesNotCountIsNotATimeout() async {
    let runner = ProcessProbeRunner(uptime: { 0 })
    let result = await runner.run(
      command("/bin/sh", ["-c", "sleep 1; echo answered"], timeout: 0.3) {
        String(decoding: $0, as: UTF8.self).contains("answered")
      })
    XCTAssertFalse(result.timedOut, "a probe timed out on wall time its own clock did not count")
    XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "answered\n")
  }

  /// ⟲ A probe cancelled before it starts never spawns a process.
  func testProbeCancelledBeforeItStartsSpawnsNothing() async {
    let runner = ProcessProbeRunner()
    let hung = command("/bin/sleep", ["30"], timeout: 20)
    let probe = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await runner.run(hung)
    }
    let result = await probe.value
    XCTAssertEqual(result.processID, 0)
    XCTAssertTrue(result.launchFailed)
  }

  /// ⟲ A child that ignores SIGTERM still dies (SIGKILL) and is reaped.
  func testChildIgnoringTermIsKilled() async {
    let result = await ProcessProbeRunner(killGrace: 0.3).run(
      command("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 1; done"], timeout: 0.5))
    XCTAssertTrue(result.timedOut)
    XCTAssertTrue(isGone(result.processID))
  }

  /// ⟲ Stdin is closed once the answer arrives, so a CLI that reads to EOF exits on its own.
  func testStdinIsClosedAfterTheAnswer() async {
    let result = await ProcessProbeRunner().run(
      command("/bin/cat", [], stdin: "answer\n", timeout: 10) { String(decoding: $0, as: UTF8.self).contains("answer") })
    XCTAssertFalse(result.timedOut)
    XCTAssertEqual(result.exitStatus, 0)
    XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "answer\n")
    XCTAssertTrue(isGone(result.processID))
  }

  /// ⟲ Stdin is also closed at the timeout: `cat` never answers here, and must still be gone.
  func testStdinIsClosedAtTheTimeout() async {
    let result = await ProcessProbeRunner().run(command("/bin/cat", [], stdin: "no match\n", timeout: 0.5))
    XCTAssertTrue(result.timedOut)
    XCTAssertTrue(isGone(result.processID))
  }

  /// ⟲ Stderr is captured but truncated.
  func testStderrIsTruncated() async {
    let result = await ProcessProbeRunner().run(
      command("/bin/sh", ["-c", "echo first >&2; head -c 100000 /dev/zero | tr '\\\\0' x >&2"], timeout: 10))
    XCTAssertFalse(result.timedOut)
    XCTAssertEqual(result.exitStatus, 0)
    XCTAssertTrue(result.stderr.hasPrefix("first\n"))
    XCTAssertEqual(result.stderr.utf8.count, ProcessProbeRunner.stderrLimit)
  }

  /// Polls briefly: an orphan killed by the group signal is reaped by launchd, not by us.
  private func becomesGone(_ pid: Int32) async -> Bool {
    for _ in 0..<40 {
      if isGone(pid) { return true }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return isGone(pid)
  }

  private func grandchildPID(_ result: ProbeRunResult) throws -> Int32 {
    let text = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return try XCTUnwrap(Int32(text), "no grandchild pid in stdout: \(text)")
  }

  /// ⟲ Review LOW-5: a hung probe's own children die with it (the whole process group is stopped).
  func testTimeoutKillsGrandchildren() async throws {
    let result = await ProcessProbeRunner(killGrace: 0.3).run(
      command("/bin/sh", ["-c", "/bin/sleep 30 & echo $!; wait"], timeout: 0.7))
    XCTAssertTrue(result.timedOut)
    let grandchild = try grandchildPID(result)
    let isGrandchildGone = await becomesGone(grandchild)
    XCTAssertTrue(isGrandchildGone, "grandchild \(grandchild) survived the probe")
    if !isGrandchildGone { kill(grandchild, SIGKILL) }
  }

  /// ⟲ Review LOW-5: a child left behind by a probe that exited on its own is swept too.
  func testExitedProbeLeavesNoChildBehind() async throws {
    let result = await ProcessProbeRunner().run(
      command("/bin/sh", ["-c", "/bin/sleep 30 >/dev/null 2>&1 & echo $!"], timeout: 5))
    XCTAssertFalse(result.timedOut)
    XCTAssertEqual(result.exitStatus, 0)
    let grandchild = try grandchildPID(result)
    let isGrandchildGone = await becomesGone(grandchild)
    XCTAssertTrue(isGrandchildGone, "grandchild \(grandchild) survived the probe")
    if !isGrandchildGone { kill(grandchild, SIGKILL) }
  }

  /// ⟲ Re-review MEDIUM-1: the probe's pipes are close-on-exec. Another process the app spawns
  /// during a probe (e.g. an agent PTY via fork+exec) must not inherit the probe's stdin write end —
  /// or the probe never sees EOF, waits out exitGrace and is killed (3.6 s instead of 0.6 s).
  func testPipesDoNotLeakIntoOtherSpawnedProcesses() async throws {
    let runner = ProcessProbeRunner(exitGrace: 3)
    let catAfterDelay = command("/bin/sh", ["-c", "sleep 0.4; exec /bin/cat"], stdin: "answer\n", timeout: 10) {
      String(decoding: $0, as: UTF8.self).contains("answer")
    }
    let probe = Task { await runner.run(catAfterDelay) }
    try await Task.sleep(nanoseconds: 150_000_000)
    // A plain spawn with no flags and no file actions inherits every descriptor not marked
    // close-on-exec — the same as fork+exec.
    var bystander: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("5"), nil]
    defer { argv.forEach { free($0) } }
    XCTAssertEqual(posix_spawn(&bystander, "/bin/sleep", nil, nil, argv, nil), 0)
    defer {
      kill(bystander, SIGKILL)
      var status: Int32 = 0
      waitpid(bystander, &status, 0)
    }
    let start = Date()
    let result = await probe.value
    let elapsed = Date().timeIntervalSince(start)
    XCTAssertEqual(result.exitStatus, 0, "cat was killed instead of exiting on EOF")
    XCTAssertLessThan(elapsed, 2, "the probe waited out exitGrace: its stdin leaked into the bystander")
  }

  func testMissingExecutableIsALaunchFailure() async {
    let result = await ProcessProbeRunner().run(command("/private/tmp/usage-core-no-such-binary", []))
    XCTAssertTrue(result.launchFailed)
    XCTAssertFalse(result.timedOut)
  }

  func testEnvironmentAndExitStatusPassThrough() async {
    let result = await ProcessProbeRunner().run(command("/bin/sh", ["-c", "printf %s \"$PATH\"; exit 3"]))
    XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "/usr/bin:/bin")
    XCTAssertEqual(result.exitStatus, 3)
    XCTAssertFalse(result.timedOut)
  }
}
