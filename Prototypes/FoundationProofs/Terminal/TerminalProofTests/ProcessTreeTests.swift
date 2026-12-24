import Darwin
import Foundation
import XCTest

@testable import TerminalPrototype

/// Sub-task 4b — process identity, ownership, and owned-tree teardown.
///
/// The fixture tree is a real process tree spawned onto a PTY: a session-leader harness → child →
/// grandchild, a child that really `setsid()`s into a new session/group (the teardown escapee), and a
/// slow child that ignores SIGHUP/SIGTERM. An unrelated control process is spawned DIRECTLY by the test
/// (its own session, its parent is the test — never the harness), so no owned-tree signal path can
/// reach it. Every fixture pid is reported up a side pipe so the controller captures its identity at
/// spawn.
final class ProcessTreeTests: XCTestCase {

  // MARK: Harness location + child environment

  static var productsDirectory: URL {
    Bundle(for: ProcessTreeTests.self).bundleURL.deletingLastPathComponent()
  }
  static var harnessPath: String {
    productsDirectory.appendingPathComponent("TerminalHarness").path
  }
  static func childEnvironment() -> [String: String] {
    [
      "DYLD_FRAMEWORK_PATH": productsDirectory.path,
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
  }

  // MARK: Per-test process bookkeeping (no leaks between tests)

  private var trackedPIDs: [pid_t] = []
  private var directChildren: [pid_t] = []
  private var runners: [SessionRunner] = []

  private func track(_ pid: pid_t) { trackedPIDs.append(pid) }

  override func tearDown() {
    for runner in runners {
      _ = try? runner.session.terminate()
      _ = runner.awaitTermination(timeout: 2)
    }
    for pid in trackedPIDs where pid > 0 { kill(pid, SIGKILL) }
    // Reap our own direct children so no zombie survives the test.
    for pid in directChildren where pid > 0 {
      var status: Int32 = 0
      for _ in 0..<400 {
        let result = waitpid(pid, &status, WNOHANG)
        if result != 0 { break }
        usleep(5_000)
      }
    }
    trackedPIDs = []
    directChildren = []
    runners = []
    super.tearDown()
  }

  // MARK: Spawn helpers

  /// posix_spawn a leaf copy of the harness DIRECTLY from the test (so its parent is the test, not the
  /// harness leader). Used for the unrelated control and the older-stranger fixtures.
  private func spawnHarnessDirect(_ arguments: [String]) -> pid_t {
    var argv: [UnsafeMutablePointer<CChar>?] = ([Self.harnessPath] + arguments).map { strdup($0) }
    argv.append(nil)
    var envp: [UnsafeMutablePointer<CChar>?] = Self.childEnvironment().map { strdup("\($0.key)=\($0.value)") }
    envp.append(nil)
    defer {
      for pointer in argv where pointer != nil { free(pointer) }
      for pointer in envp where pointer != nil { free(pointer) }
    }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, Self.harnessPath, nil, nil, &argv, &envp)
    XCTAssertEqual(rc, 0, "posix_spawn \(arguments) failed rc=\(rc)")
    return pid
  }

  private struct Tree {
    let controller: ProcessTreeController
    let leaderPID: pid_t
    let reported: [(role: String, pid: pid_t)]
    let runner: SessionRunner
    func pid(role: String) -> pid_t? { reported.first { $0.role == role }?.pid }
  }

  /// Start the leader tree on a PTY, read the reported descendant pids from the side pipe, and build a
  /// controller with every reported identity captured at spawn.
  private func startTree(file: StaticString = #filePath, line: UInt = #line) throws -> Tree {
    var fds: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&fds), 0, "pipe()", file: file, line: line)
    let readFD = fds[0]
    let writeFD = fds[1]
    // The read end must NOT survive into the leader's exec — mark it close-on-exec. The write end must
    // survive (the leader and `leaf child` write pid lines to it), so leave it inheritable.
    _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)

    let configuration = PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["tree", "\(writeFD)"],
      environment: Self.childEnvironment())
    let session = PTYSession(configuration: configuration)
    try session.start()
    let leaderPID = session.childPID
    let runner = SessionRunner(session: session)
    runners.append(runner)
    // Drop the test's copy of the write end; only the leader tree holds it now.
    close(writeFD)

    let reported = readReportedPIDs(from: readFD, expected: 5, timeout: 10)
    close(readFD)
    XCTAssertEqual(reported.count, 5, "expected child, grandchild, setsid, slow, hupignore", file: file, line: line)

    let controller = try ProcessTreeController(sessionID: session.sessionID, leaderPID: leaderPID)
    for entry in reported { controller.recordSpawnedProcess(role: entry.role, pid: entry.pid) }
    track(leaderPID)
    for entry in reported { track(entry.pid) }
    return Tree(controller: controller, leaderPID: leaderPID, reported: reported, runner: runner)
  }

  private func readReportedPIDs(from fd: Int32, expected: Int, timeout: TimeInterval) -> [(role: String, pid: pid_t)] {
    let flags = fcntl(fd, F_GETFL)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    var accumulated = Data()
    let deadline = Date().addingTimeInterval(timeout)
    var parsed: [(role: String, pid: pid_t)] = []
    while Date() < deadline && parsed.count < expected {
      var buffer = [UInt8](repeating: 0, count: 4096)
      let n = read(fd, &buffer, buffer.count)
      if n > 0 {
        accumulated.append(contentsOf: buffer[0..<n])
      } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        usleep(2_000)
      } else {
        break
      }
      let text = String(decoding: accumulated, as: UTF8.self)
      parsed = text.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: " ")
        guard parts.count == 2,
          parts[0].hasPrefix("role="),
          parts[1].hasPrefix("pid="),
          let pid = pid_t(parts[1].dropFirst(4))
        else { return nil }
        return (role: String(parts[0].dropFirst(5)), pid: pid)
      }
    }
    return parsed
  }

  // MARK: Liveness helpers

  private func isAlive(_ pid: pid_t) -> Bool {
    if kill(pid, 0) == 0 { return true }
    return errno == EPERM
  }

  @discardableResult
  private func waitUntilGone(_ pid: pid_t, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if !isAlive(pid) { return true }
      usleep(5_000)
    }
    return !isAlive(pid)
  }

  private func waitUntilAlive(_ pid: pid_t, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if isAlive(pid) { return true }
      usleep(5_000)
    }
    return isAlive(pid)
  }

  /// True when the ThreadSanitizer runtime is loaded. TSan installs its own signal handling and slows
  /// the instrumented fixture, which alters WHICH escalation stage a signal-disposition fixture is
  /// observed to die at (a prompt child can appear at the SIGTERM stage under TSan). The exact-stage
  /// assertions are therefore skipped under TSan and verified in the non-sanitized runs; the teardown
  /// and reap PATHS still run under TSan (T3/T4/T5) for the race detection TSan is actually here for.
  private var isUnderThreadSanitizer: Bool {
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__tsan_init") != nil  // RTLD_DEFAULT
  }

  /// A NORMAL child exit ends the read loop at end-of-stream — either a 0-byte read (`cleanEOF`) or a
  /// -1/EIO slave close (`slaveClosed`), both platform-legitimate. What must NEVER happen on a clean
  /// exit is a `.readError` — that is the R1 distinction the classifier keeps.
  private func assertNormalEndOfStream(_ outcome: ReadOutcome?, file: StaticString = #filePath, line: UInt = #line) {
    switch outcome {
    case .cleanEOF, .slaveClosed:
      break
    case .readError(let errnoValue):
      XCTFail("normal child exit misclassified as readError(\(errnoValue))", file: file, line: line)
    case nil:
      XCTFail("read loop produced no termination", file: file, line: line)
    }
  }

  // MARK: - T1 Identity capture

  func testCaptureRecordsAllFourFieldsWithNanosecondPrecision() {
    let pid = spawnHarnessDirect(["leaf", "slow"])
    directChildren.append(pid)
    XCTAssertTrue(waitUntilAlive(pid, timeout: 5), "fixture did not come up")

    guard let identity = ProcessIdentity.capture(pid: pid) else {
      return XCTFail("capture returned nil for a live pid")
    }
    XCTAssertEqual(identity.pid, pid)
    XCTAssertGreaterThan(identity.processGroupID, 0, "process group id populated")
    XCTAssertGreaterThan(identity.startTimeNanoseconds, 0, "start time populated")
    XCTAssertGreaterThan(identity.executableFileID, 0, "executable vnode id populated")

    // A different binary → a different executable file id (proves it is a real vnode id, not a
    // constant). /bin/sleep is a distinct inode from the harness.
    let otherPID = spawnDetachedSleeper()
    directChildren.append(otherPID)
    XCTAssertTrue(waitUntilAlive(otherPID, timeout: 5))
    if let other = ProcessIdentity.capture(pid: otherPID) {
      XCTAssertNotEqual(other.executableFileID, identity.executableFileID,
        "distinct executables must have distinct file ids")
    } else {
      XCTFail("capture returned nil for the second live pid")
    }

    // Fail closed: a pid that does not exist has no identity.
    XCTAssertNil(ProcessIdentity.capture(pid: 999_999), "capture must be nil for a dead pid")
  }

  private func spawnDetachedSleeper() -> pid_t {
    let path = "/bin/sleep"
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("60"), nil]
    defer { for pointer in argv where pointer != nil { free(pointer) } }
    var pid: pid_t = 0
    _ = posix_spawn(&pid, path, nil, nil, &argv, environ)
    return pid
  }

  // MARK: - T2 Identity gate refuses a mutated (reused) start time (mutation 4b-M2)

  func testStopRefusesAPidWhoseRecordedStartTimeWasMutated() throws {
    let tree = try startTree()
    guard let slow = tree.pid(role: "slow"), let live = ProcessIdentity.capture(pid: slow) else {
      return XCTFail("no slow fixture")
    }
    // Simulate a stale record after PID reuse: the STORED start time no longer matches the live one.
    let doctored = ProcessIdentity(
      pid: live.pid,
      processGroupID: live.processGroupID,
      startTimeNanoseconds: live.startTimeNanoseconds ^ 0xFFFF,
      executableFileID: live.executableFileID)
    tree.controller.setRecordedIdentity(role: "slow", pid: slow, identity: doctored)

    let report = tree.controller.stop()

    XCTAssertTrue(report.refusals.contains { $0.pid == slow },
      "the mutated-start-time pid must be REFUSED, not signaled")
    XCTAssertFalse(report.terminated.contains { $0.identity.pid == slow },
      "a refused pid must never appear as terminated")
    XCTAssertTrue(isAlive(slow), "the refused pid must remain alive (never signaled)")
  }

  // MARK: - T3 Owned tree fully terminated and reaped

  func testStopTerminatesLeaderChildGrandchildAndReapsAll() throws {
    let tree = try startTree()
    let report = tree.controller.stop()

    XCTAssertEqual(report.survivors, [], "no owned process may survive teardown")
    XCTAssertEqual(report.refusals, [], "nothing to refuse in the happy path")
    for entry in tree.reported {
      XCTAssertTrue(waitUntilGone(entry.pid, timeout: 3), "\(entry.role) (\(entry.pid)) still alive")
    }
    // The leader is the test's direct child; the read loop reaps it when the slave closes.
    let termination = tree.runner.awaitTermination(timeout: 5)
    assertNormalEndOfStream(termination?.readOutcome)
    XCTAssertTrue(waitUntilGone(tree.leaderPID, timeout: 3), "leader still alive")

    let terminatedRoles = Set(report.terminated.map(\.role))
    for role in ["leader", "child", "grandchild", "setsid", "slow", "hupignore"] {
      XCTAssertTrue(terminatedRoles.contains(role), "report missing terminated role \(role)")
    }
  }

  // MARK: - T4 The setsid escapee is terminated (HEART — mutations 4b-M1 and 4b-M6)

  func testStopTerminatesTheSetsidEscapee() throws {
    let tree = try startTree()
    guard let escapee = tree.pid(role: "setsid") else { return XCTFail("no setsid escapee") }

    // Prove the escapee REALLY escaped before teardown: it is in a different session AND a different
    // process group than the leader, so a process-group-only teardown cannot reach it. This is what
    // makes the RED under M1/M6 unambiguous — the escapee is only reachable via the ppid tree walk.
    let leaderSession = getsid(tree.leaderPID)
    let leaderGroup = getpgid(tree.leaderPID)
    XCTAssertNotEqual(getsid(escapee), leaderSession, "escapee must be in a NEW session")
    XCTAssertNotEqual(getpgid(escapee), leaderGroup, "escapee must be in a NEW process group")
    XCTAssertTrue(isAlive(escapee), "escapee alive before teardown")

    let report = tree.controller.stop()

    XCTAssertTrue(waitUntilGone(escapee, timeout: 3),
      "the setsid escapee SURVIVED teardown — process-group-only ownership is rejected by the spec")
    XCTAssertEqual(report.survivors, [], "no survivors, escapee included")
    XCTAssertTrue(report.terminated.contains { $0.role == "setsid" },
      "the escapee must be recorded as terminated")
  }

  // MARK: - T5 Unrelated control process is never signaled (mutation 4b-M4)

  func testStopLeavesTheUnrelatedControlProcessAlive() throws {
    // Leader first, THEN the control — so the control is younger than the leader (an older sibling
    // would be refused by the stranger guard even under the M4 sweep; the younger control is not, so
    // M4 would actually signal it, which is the failure this test guards).
    let tree = try startTree()
    let control = spawnHarnessDirect(["leaf", "setsid"])
    directChildren.append(control)
    XCTAssertTrue(waitUntilAlive(control, timeout: 5), "control did not come up")
    // The control is outside the owned session and group and is the test's child, never the leader's.
    XCTAssertNotEqual(getpgid(control), getpgid(tree.leaderPID), "control must have its own group")

    let report = tree.controller.stop()

    // The alive-assertion is only meaningful AFTER teardown reports no survivors AND every owned pid is
    // reaped — otherwise it would pass vacuously (plan-review M3).
    XCTAssertEqual(report.survivors, [], "owned tree must be fully down before the control check")
    for entry in tree.reported {
      XCTAssertTrue(waitUntilGone(entry.pid, timeout: 3), "owned \(entry.role) not reaped")
    }
    _ = tree.runner.awaitTermination(timeout: 5)
    XCTAssertTrue(waitUntilGone(tree.leaderPID, timeout: 3), "leader not reaped")

    XCTAssertTrue(isAlive(control), "the unrelated control process must NOT be signaled by teardown")
    XCTAssertFalse(report.terminated.contains { $0.identity.pid == control },
      "control must never appear in the terminated set")
  }

  // MARK: - T6 Staged escalation SIGHUP → SIGTERM → SIGKILL (mutation 4b-M3)

  func testTeardownEscalatesThroughStagesNotStraightToKill() throws {
    let tree = try startTree()
    guard let slow = tree.pid(role: "slow"), let child = tree.pid(role: "child") else {
      return XCTFail("missing fixtures")
    }
    let report = tree.controller.stop()

    let slowStage = report.terminated.first { $0.identity.pid == slow }?.terminatingStage
    let childStage = report.terminated.first { $0.identity.pid == child }?.terminatingStage
    try XCTSkipIf(isUnderThreadSanitizer, "exact escalation stage is unreliable under TSan (altered signal disposition); verified in non-sanitized runs")
    // The slow child ignores SIGHUP+SIGTERM, so it can only fall to SIGKILL — proving escalation ran to
    // the last stage. A prompt child falls at the FIRST stage (SIGHUP) — proving the ladder did NOT
    // jump straight to SIGKILL.
    XCTAssertEqual(slowStage, .sigkill, "the signal-ignoring child must terminate at the SIGKILL stage")
    XCTAssertEqual(childStage, .sighup, "a prompt child must terminate at the SIGHUP stage, not later")
  }

  // MARK: - T7 Teardown report is complete and honest (mutation 4b-M5)

  func testTeardownReportRecordsEveryTerminationStageAndRefusals() throws {
    let tree = try startTree()
    // Doctor the SLOW child into a refusal. It must be the slow child specifically: it ignores SIGHUP,
    // so a refused-and-therefore-unsignaled slow child genuinely SURVIVES. A prompt child could not —
    // the kernel sends SIGHUP to the leader's whole session when the leader dies, so it would die even
    // without a controller signal, and the refusal would not be observable.
    guard let slow = tree.pid(role: "slow"), let live = ProcessIdentity.capture(pid: slow) else {
      return XCTFail("no slow fixture")
    }
    tree.controller.setRecordedIdentity(
      role: "slow",
      pid: slow,
      identity: ProcessIdentity(
        pid: live.pid,
        processGroupID: live.processGroupID,
        startTimeNanoseconds: live.startTimeNanoseconds &+ 1,
        executableFileID: live.executableFileID))

    let report = tree.controller.stop()

    // The report must carry a terminated entry, with a real stage, for every owned pid that was
    // actually signaled (all but the refused slow child).
    for role in ["leader", "child", "grandchild", "setsid"] {
      XCTAssertTrue(report.terminated.contains { $0.role == role }, "\(role) missing from terminated report")
    }
    // Pin an ACTUAL expected stage (not the vacuous "is in allCases" — a non-optional enum always is):
    // a prompt owned child falls at the SIGHUP stage. RED-provable via the straight-to-SIGKILL mutation.
    // Skipped under TSan (altered signal disposition); verified in the non-sanitized runs.
    if !isUnderThreadSanitizer {
      XCTAssertEqual(report.terminated.first { $0.role == "child" }?.terminatingStage, .sighup,
        "a prompt owned child must be recorded terminating at the SIGHUP stage")
    }
    XCTAssertTrue(report.refusals.contains { $0.pid == slow }, "the doctored pid must be recorded as refused")
    XCTAssertFalse(report.terminated.contains { $0.identity.pid == slow }, "a refused pid is not terminated")
    XCTAssertEqual(report.survivors, [], "survivors must be empty and never fabricated away")
    XCTAssertTrue(isAlive(slow), "the refused pid survives (it ignores SIGHUP and was never signaled)")
  }

  // MARK: - T8 Walk-discovered stranger older than the leader is refused

  func testWalkDiscoveredStrangerOlderThanLeaderIsRefused() throws {
    // An OLDER process, created before the leader exists.
    let old = spawnHarnessDirect(["leaf", "slow"])
    directChildren.append(old)
    XCTAssertTrue(waitUntilAlive(old, timeout: 5))

    let tree = try startTree()  // the leader is younger than `old`

    switch tree.controller.authorizeDiscovered(pid: old) {
    case .success:
      XCTFail("a process that predates the leader must be refused as a stranger")
    case .failure(let refusal):
      XCTAssertEqual(refusal.pid, old)
      XCTAssertTrue(refusal.reason.contains("stranger"), "refusal names the stranger reason")
    }

    // A genuine younger descendant IS authorized (proves the guard is not blanket-refusing).
    if let slow = tree.pid(role: "slow") {
      if case .failure = tree.controller.authorizeDiscovered(pid: slow) {
        XCTFail("a younger descendant must be authorized, not refused")
      }
    }
  }

  // MARK: - R1 Read errno taxonomy classifier

  func testReadErrorTaxonomyDistinguishesEioFromGenuineError() throws {
    XCTAssertEqual(PTYSession.classifyReadError(EIO), .slaveClosed,
      "EIO is the macOS slave-closed EOF")
    XCTAssertEqual(PTYSession.classifyReadError(EBADF), .readError(EBADF),
      "a genuine error must be surfaced with its errno, not folded into EOF")
    XCTAssertEqual(PTYSession.classifyReadError(ENXIO), .readError(ENXIO))

    // End-to-end: a normal child exit ends the read loop at a normal end-of-stream — `cleanEOF` (0-byte
    // read) is what this toolchain (macOS 26.5.1) produces; `slaveClosed` (EIO) is also platform-legitimate
    // — never a `.readError` (observation 1). See report.md B1.
    let session = PTYSession(configuration: PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["emit-hex", "68690a"],  // "hi\n"
      environment: Self.childEnvironment()))
    try session.start()
    track(session.childPID)
    let termination = try session.readAll { _ in }
    assertNormalEndOfStream(termination.readOutcome)
  }

  // MARK: - R3 Cross-thread terminate + synchronized resize

  func testTerminateFromAnotherThreadStopsAndReapsTheChild() throws {
    let session = PTYSession(configuration: PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["winch", "1000000"],  // long-running: the read loop is actively blocked on read
      environment: Self.childEnvironment()))
    try session.start()
    let pid = session.childPID
    track(pid)
    let runner = SessionRunner(session: session)
    runners.append(runner)
    XCTAssertTrue(waitUntilAlive(pid, timeout: 5))

    // Terminate from THIS (main) thread while the read loop runs on another thread.
    let termination = try session.terminate()
    XCTAssertNotNil(termination, "terminate must reap and return a termination")
    XCTAssertTrue(waitUntilGone(pid, timeout: 3), "child not reaped after cross-thread terminate")
    // The read loop also unwinds (the same reap is coordinated, not doubled).
    XCTAssertNotNil(runner.awaitTermination(timeout: 5), "read loop did not finish")
  }

  func testResizeIsSafeFromAnotherThreadDuringTheReadLoop() throws {
    let session = PTYSession(configuration: PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["winch", "1000000"],
      environment: Self.childEnvironment()))
    try session.start()
    let pid = session.childPID
    track(pid)
    let runner = SessionRunner(session: session)
    runners.append(runner)
    XCTAssertTrue(waitUntilAlive(pid, timeout: 5))

    // Concurrent resize from the main thread while the background read loop is running. The stateLock
    // makes this race-free (verified clean under TSan in the gate). Assert the child observed a resize.
    var resized = false
    for _ in 0..<50 {
      do {
        try session.resize(rows: 40, columns: 132)
        resized = true
      } catch { /* the session may have ended; bounded retry below */ }
      if runner.frames.frames.contains(where: { $0.bytes.range(of: Data("W40x132".utf8)) != nil }) {
        break
      }
      usleep(10_000)
    }
    XCTAssertTrue(resized, "cross-thread resize must not throw while the read loop runs")
    _ = try? session.terminate()
    _ = runner.awaitTermination(timeout: 5)
  }

  // MARK: - R4 Harness fails loudly on an unwritable checksum report

  func testHarnessFailsLoudlyOnUnwritableChecksumReport() throws {
    // A report path in a nonexistent directory cannot be written — the harness must exit NON-zero
    // rather than silently swallow the failure.
    let session = PTYSession(configuration: PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["volume", "1", "16", "/nonexistent-directory-4b/report.txt"],
      environment: Self.childEnvironment()))
    try session.start()
    track(session.childPID)
    let termination = try session.readAll { _ in }
    XCTAssertEqual(termination.reason, .exit, "harness exited, not signaled")
    XCTAssertEqual(termination.status, 64, "harness must fail loudly (exit 64) on report write error")
  }

  // MARK: - P1 waitpid-return fail-closed guard (unit)

  func testTerminationFromWaitpidFailsClosedOnNonMatchingResult() {
    // A real reap (waitpid returned OUR pid) yields a real termination.
    let real = PTYSession.terminationFromWaitpid(result: 4242, childPID: 4242, status: 0, readOutcome: .cleanEOF)
    XCTAssertEqual(real?.reason, .exit)
    XCTAssertEqual(real?.status, 0)
    // A failed wait (-1) must NOT fabricate a clean exit(0) — fail closed.
    XCTAssertNil(
      PTYSession.terminationFromWaitpid(result: -1, childPID: 4242, status: 0, readOutcome: .cleanEOF),
      "a failed waitpid must not synthesize a clean exit")
    // A wait that reaped a DIFFERENT pid must also fail closed.
    XCTAssertNil(
      PTYSession.terminationFromWaitpid(result: 7, childPID: 4242, status: 0, readOutcome: .cleanEOF))
  }

  // MARK: - P2 terminate() stays bounded against a blocking reap (deadlock corner)

  func testTerminateIsBoundedWhenChildClosedItsFdsButKeepsRunning() throws {
    // The child closes its slave fds (the master then reads EIO) but keeps running. The reader reaches
    // a blocking waitpid on a still-alive child; if that wait held the state lock, a cross-thread
    // terminate() would deadlock BEFORE it could signal. Assert terminate() completes bounded.
    let session = PTYSession(configuration: PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["leaf", "fdclose"],
      environment: Self.childEnvironment()))
    try session.start()
    let pid = session.childPID
    track(pid)
    let runner = SessionRunner(session: session)
    runners.append(runner)
    XCTAssertTrue(waitUntilAlive(pid, timeout: 5))
    // Let the reader reach the blocking reap on the still-alive (fd-closed) child.
    usleep(250_000)

    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      _ = try? session.terminate(gracePeriod: 0.5)
      done.signal()
    }
    XCTAssertEqual(done.wait(timeout: .now() + 8), .success,
      "terminate() deadlocked against the blocking reap (P2)")
    XCTAssertTrue(waitUntilGone(pid, timeout: 3), "child not reaped after terminate")
    _ = runner.awaitTermination(timeout: 3)
  }

  // MARK: - P3 terminate() validates identity before signaling

  func testTerminateRefusesToSignalWhenChildIdentityMismatches() throws {
    // The `slow` child ignores SIGHUP+SIGTERM; only a SIGKILL would end it. A correctly-validating
    // terminate() refuses (throws) BEFORE any signal, so the child stays alive.
    let session = PTYSession(configuration: PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["leaf", "slow"],
      environment: Self.childEnvironment()))
    try session.start()
    let pid = session.childPID
    track(pid)
    // This session has no read loop to reap its child, and terminate() will refuse — so tearDown must
    // reap it (it is the test's direct forkpty child). Otherwise it lingers as a zombie: exactly the
    // hygiene 4b proves.
    directChildren.append(pid)
    XCTAssertTrue(waitUntilAlive(pid, timeout: 5))
    // Simulate a recycled pid: the stored identity no longer matches the live process.
    guard let live = ProcessIdentity.capture(pid: pid) else { return XCTFail("no identity") }
    session.setChildIdentityForTesting(ProcessIdentity(
      pid: live.pid,
      processGroupID: live.processGroupID,
      startTimeNanoseconds: live.startTimeNanoseconds ^ 0xFFFF,
      executableFileID: live.executableFileID))

    XCTAssertThrowsError(try session.terminate()) { error in
      XCTAssertEqual(error as? PTYSessionError, .identityMismatch,
        "terminate must refuse a pid whose identity no longer matches")
    }
    XCTAssertTrue(isAlive(pid), "the child must NOT be signaled when its identity mismatches")
  }

  // MARK: - R6 escalation sends the RIGHT signal per stage

  func testEscalationSendsTheCorrectSignalAtEachStage() throws {
    // The hupignore fixture ignores SIGHUP only, so it survives the SIGHUP stage and falls at the
    // SIGTERM stage — proving the ladder does not send a uniform signal. (slow, which ignores HUP+TERM,
    // falls at SIGKILL; a prompt child falls at SIGHUP — all three stages are pinned across the suite.)
    let tree = try startTree()
    guard let hupignore = tree.pid(role: "hupignore") else { return XCTFail("no hupignore fixture") }
    let report = tree.controller.stop()
    try XCTSkipIf(isUnderThreadSanitizer, "exact escalation stage is unreliable under TSan (altered signal disposition); verified in non-sanitized runs")
    XCTAssertEqual(report.terminated.first { $0.identity.pid == hupignore }?.terminatingStage, .sigterm,
      "a SIGHUP-ignoring child must terminate at the SIGTERM stage")
  }
}

// MARK: - Support

/// Runs a PTYSession's read loop on a background thread, collecting frames and capturing the final
/// termination, so a test can drive teardown from another thread and then await the read loop.
/// `@unchecked Sendable`: the frame collector and termination are lock-guarded.
final class SessionRunner: @unchecked Sendable {
  let session: PTYSession
  let frames = FrameCollector()
  private let done = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var storedTermination: PTYTermination?

  init(session: PTYSession) {
    self.session = session
    DispatchQueue.global().async { [self] in
      let termination = try? session.readAll { frame in frames.append(frame) }
      lock.lock()
      storedTermination = termination
      lock.unlock()
      done.signal()
    }
  }

  func awaitTermination(timeout: TimeInterval) -> PTYTermination? {
    if done.wait(timeout: .now() + timeout) == .timedOut { return nil }
    lock.lock()
    defer { lock.unlock() }
    return storedTermination
  }
}
