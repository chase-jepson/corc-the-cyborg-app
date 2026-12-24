import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// App-quit teardown against REAL process trees: zsh leaders with children that ignore SIGTERM (a
/// Codex session did, and outlived the app), children that ignore SIGHUP too, and a child that left
/// the group with `setsid`. Every wait has a hard deadline, and every test kills its own leftovers.
final class ProcessTreeShutdownTests: XCTestCase {
  private var spawned: [LiveTree] = []

  override func tearDown() {
    spawned.forEach { $0.killLeftovers() }
    spawned = []
    super.tearDown()
  }

  func testShutdownEndsATermIgnoringTreeOnHangUp() throws {
    let live = try spawn(Self.ignoring("TERM"))
    XCTAssertEqual(Set(groupMembers(live.processGroup)), [live.leader, live.reportedPID])
    // The fixture reproduces the leak: SIGTERM does not stop it.
    kill(live.leader, SIGTERM)
    kill(live.reportedPID, SIGTERM)
    usleep(100_000)
    XCTAssertTrue(exists(live.leader) && exists(live.reportedPID), "the fixture ignores SIGTERM")

    // A 5 s grace: an implementation that waits it out takes at least 5 s, far above the bound.
    let started = Date()
    let report = try XCTUnwrap(ProcessTreeController.shutDown([live.tree], graceMilliseconds: 5_000).first)
    let elapsed = Date().timeIntervalSince(started)

    XCTAssertEqual(report.survivors, [])
    XCTAssertEqual(Set(report.terminated.map(\.identity.pid)), [live.leader, live.reportedPID])
    XCTAssertEqual(Set(report.terminated.map(\.terminatingStage)), [.sighup])
    XCTAssertLessThan(elapsed, 2.5, "a tree that exits on SIGHUP must not wait out the grace")
    XCTAssertTrue(waitUntil { self.groupMembers(live.processGroup).isEmpty }, "the process group is gone")
  }

  func testShutdownKillsATreeThatIgnoresHangUpAndTerm() throws {
    let live = try spawn(Self.ignoring("HUP", "TERM"))

    // A 2 s grace: SIGKILL comes after exactly one grace (~2.05 s). A second graceful stage — even a
    // SIGTERM stage with its own 1 s grace — takes at least 3 s and fails the upper bound, which still
    // leaves ~0.95 s of load margin (the grace is a wall-clock wait; under 54 burners it stays put).
    let started = Date()
    let report = try XCTUnwrap(ProcessTreeController.shutDown([live.tree], graceMilliseconds: 2_000).first)
    let elapsed = Date().timeIntervalSince(started)

    XCTAssertEqual(report.survivors, [])
    XCTAssertEqual(Set(report.terminated.map(\.identity.pid)), [live.leader, live.reportedPID])
    XCTAssertEqual(Set(report.terminated.map(\.terminatingStage)), [.sigkill])
    XCTAssertGreaterThanOrEqual(elapsed, 1.9, "SIGKILL waits for the grace")
    XCTAssertLessThan(elapsed, 3.0, "one grace, then SIGKILL — quit must never hang")
    XCTAssertTrue(waitUntil { self.groupMembers(live.processGroup).isEmpty }, "the process group is gone")
  }

  /// The grace is shared: five trees that ignore SIGHUP cost one grace (1 s), not five (5 s).
  func testShutdownSharesOneGraceAcrossEveryTree() throws {
    let trees = try (0..<5).map { _ in try spawn(Self.ignoring("HUP", "TERM")) }

    let started = Date()
    let reports = ProcessTreeController.shutDown(trees.map(\.tree))
    let elapsed = Date().timeIntervalSince(started)

    XCTAssertEqual(reports.map(\.survivors), Array(repeating: [], count: 5))
    XCTAssertEqual(reports.map(\.sessionID), trees.map(\.tree.sessionID))
    XCTAssertLessThan(elapsed, 3.0, "one shared grace, not one per session")
    for live in trees {
      XCTAssertTrue(waitUntil { self.groupMembers(live.processGroup).isEmpty }, "group \(live.processGroup) is gone")
    }
  }

  /// A child that left the group (`setsid`) and ignores SIGHUP is re-parented to launchd once its leader
  /// dies — it is then in neither the group nor the leader's ppid walk. Only the read taken before the
  /// first signal still knows it.
  func testShutdownKillsASetsidChildWhoseLeaderDiedOnHangUp() throws {
    let live = try spawn(
      #"perl -MPOSIX -e 'setsid(); $SIG{HUP}=$SIG{TERM}="IGNORE"; print "ready $$\n"; sleep 30' & wait"#)
    XCTAssertNotEqual(getpgid(live.reportedPID), live.processGroup, "the child left the group")

    let report = try XCTUnwrap(ProcessTreeController.shutDown([live.tree]).first)

    XCTAssertEqual(report.survivors, [])
    XCTAssertTrue(
      report.terminated.contains { $0.identity.pid == live.reportedPID && $0.terminatingStage == .sigkill },
      "the setsid child is killed: \(report.terminated)")
    XCTAssertTrue(waitUntil { !self.exists(live.reportedPID) }, "the setsid child is gone")
  }

  /// An exited pane stays registered, and by quit its leader pid may belong to another process. That
  /// pid's group and children are strangers: nothing in them may be signaled.
  func testShutdownLeavesATreeAloneOnceItsLeaderPidIsNotOurs() throws {
    let live = try spawn(Self.ignoring("TERM"))
    // Simulate reuse: the leader's recorded identity no longer matches the process at that pid.
    live.tree.setRecordedIdentity(
      role: "leader", pid: live.leader,
      identity: ProcessIdentity(
        pid: live.leader, processGroupID: live.leader, startTimeNanoseconds: 1, executableFileID: 0))

    let report = try XCTUnwrap(ProcessTreeController.shutDown([live.tree], graceMilliseconds: 200).first)

    XCTAssertEqual(report.terminated, [])
    XCTAssertTrue(exists(live.leader) && exists(live.reportedPID), "a stranger's processes are never signaled")
  }

  /// An update can delete a running agent's binary (an auto-update, `npm i -g`). Its executable is then
  /// unreadable; pid + start time still bind it, so quit still ends it — it used to read as "gone".
  func testShutdownEndsALeaderWhoseBinaryWasDeletedWhileRunning() throws {
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("sleep-\(UUID().uuidString)")
    try buildSleeper(at: copy)
    let live = try spawn(harness: copy.path, arguments: [], awaitingReady: false)
    // The leader must run the copy before it is deleted (bounded).
    var copyStatus = stat()
    XCTAssertEqual(stat(copy.path, &copyStatus), 0)
    XCTAssertTrue(
      waitUntil(timeout: 5) { ProcessIdentity.capture(pid: live.leader)?.executableFileID == UInt64(copyStatus.st_ino) },
      "the leader runs the copied binary")
    try FileManager.default.removeItem(at: copy)
    XCTAssertEqual(
      ProcessIdentity.capture(pid: live.leader)?.executableFileID, ProcessIdentity.unreadableExecutableFileID)

    let report = try XCTUnwrap(ProcessTreeController.shutDown([live.tree]).first)

    XCTAssertEqual(report.refusals, [])
    XCTAssertEqual(report.terminated.map(\.identity.pid), [live.leader])
    XCTAssertTrue(waitUntil { !self.exists(live.leader) }, "the leader is gone")
  }

  /// A leader that `exec`s another program after spawn (a wrapper's `exec node …`) is the same
  /// process: same pid and start time, a different executable.
  func testShutdownEndsALeaderThatExecdAnotherProgram() throws {
    let live = try spawn("trap '' HUP TERM; echo ready $$; sleep 0.2; exec /bin/sleep 30")
    let recordedFile = try XCTUnwrap(live.tree.recordedIdentity(for: live.leader)).executableFileID
    XCTAssertTrue(
      waitUntil { ProcessIdentity.capture(pid: live.leader).map { $0.executableFileID != recordedFile } ?? false },
      "the leader exec'd")

    let report = try XCTUnwrap(ProcessTreeController.shutDown([live.tree]).first)

    XCTAssertEqual(report.refusals, [])
    XCTAssertEqual(report.survivors, [])
    XCTAssertTrue(report.terminated.contains { $0.identity.pid == live.leader }, "\(report.terminated)")
    XCTAssertTrue(waitUntil { !self.exists(live.leader) }, "the leader is gone")
  }

  /// A child read at the start of teardown that `exec`s before SIGKILL (the fork-to-exec race) is the
  /// same process. Its leader died on SIGHUP, so only the first read still knows it.
  func testShutdownEndsAChildThatExecdAfterItWasRead() throws {
    let live = try spawn(
      #"perl -e '$SIG{HUP}=$SIG{TERM}="IGNORE"; print "ready $$\n"; select(undef, undef, undef, 0.3); "#
        + #"exec "/bin/sleep", "30"' & wait"#)

    let report = try XCTUnwrap(ProcessTreeController.shutDown([live.tree]).first)

    XCTAssertEqual(report.refusals, [])
    XCTAssertTrue(
      report.terminated.contains { $0.identity.pid == live.reportedPID && $0.terminatingStage == .sigkill },
      "\(report.terminated)")
    XCTAssertTrue(waitUntil { !self.exists(live.reportedPID) }, "the exec'd child is gone")
  }

  /// Closing a pane (`stop()`) must never signal a stranger either: once the leader pid is not ours,
  /// its group and children may belong to another program.
  func testStopLeavesATreeAloneOnceItsLeaderPidIsNotOurs() throws {
    let live = try spawn(Self.ignoring("TERM"))
    live.tree.setRecordedIdentity(
      role: "leader", pid: live.leader,
      identity: ProcessIdentity(
        pid: live.leader, processGroupID: live.leader, startTimeNanoseconds: 1, executableFileID: 0))

    let report = live.tree.stop()

    XCTAssertEqual(report.terminated, [])
    XCTAssertTrue(exists(live.leader) && exists(live.reportedPID), "a stranger's processes are never signaled")
  }

  func testShutdownOfNoTreesReturnsAtOnce() {
    let started = Date()
    XCTAssertEqual(ProcessTreeController.shutDown([]), [])
    XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
  }

  // MARK: - Fixture

  /// A zsh leader and one perl child in its process group, both ignoring `signals` (e.g. "TERM"). The
  /// child ignores them itself: zsh's `trap ''` does not reach a background child's SIGHUP.
  private static func ignoring(_ signals: String...) -> String {
    let perlIgnores = signals.map { "$SIG{\($0)}=" }.joined() + #""IGNORE";"#
    return "trap '' \(signals.joined(separator: " ")); "
      + #"perl -e '\#(perlIgnores) print "ready $$\n"; sleep 30' & wait"#
  }

  /// Spawn `/bin/zsh -f -c script` on a PTY with a drain thread (so the leader is reaped), and wait —
  /// bounded — for the script to print `ready <pid>`.
  private func spawn(_ script: String) throws -> LiveTree {
    try spawn(harness: "/bin/zsh", arguments: ["-f", "-c", script], awaitingReady: true)
  }

  /// Spawn `harness` on a PTY with a drain thread. `awaitingReady`: wait (bounded) for `ready <pid>`;
  /// otherwise the reported pid is the leader's own. A fixture that fails here, before tearDown knows of
  /// it, is ended here.
  private func spawn(harness: String, arguments: [String], awaitingReady: Bool) throws -> LiveTree {
    let session = PTYSession(configuration: .init(harnessPath: harness, arguments: arguments))
    try session.start()
    var isTracked = false
    defer { if !isTracked { Self.end(session) } }
    let output = OutputBox()
    Thread.detachNewThread { _ = try? session.readAll(sink: { output.append($0.bytes) }) }
    let leaderIdentity = try XCTUnwrap(session.execIdentity(waitingUpTo: 10), "the leader exec'd")
    let tree = ProcessTreeController(sessionID: session.sessionID, leaderIdentity: leaderIdentity)
    var reported: pid_t? = awaitingReady ? nil : session.childPID
    _ = waitUntil(timeout: 5) {
      if reported == nil { reported = output.readyPID }
      return reported != nil
    }
    let child = try XCTUnwrap(reported, "the fixture never reported ready: \(output.text)")
    let live = LiveTree(
      session: session, tree: tree, leader: session.childPID, reportedPID: child,
      identities: [session.childPID, child].compactMap(ProcessIdentity.capture(pid:)))
    spawned.append(live)
    isTracked = true
    return live
  }

  /// Ends a fixture that failed in `spawn`: its whole tree, a child that left the group included, once
  /// the leader exec'd; and the leader and its group by pid, safe while the leader is unreaped.
  private static func end(_ session: PTYSession) {
    if let identity = session.execIdentity(waitingUpTo: 0) {
      _ = ProcessTreeController.shutDown(
        [ProcessTreeController(sessionID: session.sessionID, leaderIdentity: identity)], graceMilliseconds: 0)
    }
    session.killUnreapedChild()
  }

  /// Every pid whose process group is `processGroup` (zombies included).
  private func groupMembers(_ processGroup: pid_t) -> [pid_t] {
    let groupSelector = UInt32(2)  // PROC_PGRP_ONLY
    var pids = [pid_t](repeating: 0, count: 256)
    let bytes = pids.withUnsafeMutableBytes { raw in
      proc_listpids(groupSelector, UInt32(processGroup), raw.baseAddress, Int32(raw.count))
    }
    guard bytes > 0 else { return [] }
    return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
  }

  private func exists(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
  }

  /// Builds a program of this test's own that sleeps 30 s, then runs it once to completion. A copy of
  /// `/bin/sleep` is an Apple platform binary away from its system path: macOS kills it at launch
  /// (CODESIGNING, "Launch Constraint Violation") unless the app that started the test run is exempt
  /// (Developer Tools), so the test passed in earlier sessions and failed every time in one started
  /// from Terminal.app.
  ///
  /// The warm-up run: under some launching apps (seen 2026-11-01 from VS Code), syspolicyd checks a new
  /// unnotarized binary after it starts, by reading its file. When the test deletes the file first, the
  /// check fails and syspolicyd kills the leader ("Terminating process due to Gatekeeper rejection"),
  /// so shutdown finds it already gone. One run to completion before the real launch lets that check
  /// finish while the file exists (5 of 5 runs survived the delete after it; 0 of 5 without it).
  private func buildSleeper(at binary: URL) throws {
    let source = binary.appendingPathExtension("c")
    try "#include <unistd.h>\nint main(int argc, char **argv) { if (argc > 1) return 0; sleep(30); return 0; }\n"
      .write(to: source, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: source) }
    let clang = Process()
    clang.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    clang.arguments = ["clang", source.path, "-o", binary.path]
    try clang.run()
    let isDone = waitUntil(timeout: 60) { !clang.isRunning }
    if !isDone {
      clang.terminate()
      clang.waitUntilExit()
    }
    XCTAssertTrue(isDone, "clang finished within 60 s")
    XCTAssertEqual(clang.terminationStatus, 0, "the sleeper builds")
    try warmUp(binary)
  }

  /// Runs the sleeper once with an argument (it exits at once), bounded, so the system's check of a new
  /// binary is done before the test deletes the file (see `buildSleeper`).
  private func warmUp(_ binary: URL) throws {
    let run = Process()
    run.executableURL = binary
    run.arguments = ["warm-up"]
    try run.run()
    let isDone = waitUntil(timeout: 30) { !run.isRunning }
    if !isDone {
      run.terminate()
      run.waitUntilExit()
    }
    XCTAssertTrue(isDone, "the warm-up run ended within 30 s")
    XCTAssertEqual(run.terminationStatus, 0, "the warm-up run exits 0")
  }

  /// 5 s by default: reaping (the drain thread's waitpid, launchd for orphans) can lag under load.
  @discardableResult
  private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      usleep(5_000)
    }
    return condition()
  }
}

/// One spawned fixture tree and what it reported.
private struct LiveTree {
  let session: PTYSession
  let tree: ProcessTreeController
  let leader: pid_t
  /// The pid the script printed after `ready`.
  let reportedPID: pid_t
  /// Identities captured at spawn — cleanup only ever kills a pid that still matches.
  let identities: [ProcessIdentity]

  var processGroup: pid_t { leader }

  /// Test hygiene: SIGKILL anything of this fixture still alive, so a failing test leaves nothing.
  func killLeftovers() {
    for recorded in identities {
      guard let live = ProcessIdentity.capture(pid: recorded.pid), recorded.isSameProcess(as: live)
      else { continue }
      kill(recorded.pid, SIGKILL)
    }
  }
}

/// The drain thread's output, readable from the test thread.
private final class OutputBox: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()

  func append(_ bytes: Data) {
    lock.lock()
    data.append(bytes)
    lock.unlock()
  }

  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return String(decoding: data, as: UTF8.self)
  }

  /// The pid from a `ready <pid>` line, once it has arrived in full.
  var readyPID: pid_t? {
    guard let range = text.range(of: #"ready (\d+)\r?\n"#, options: .regularExpression) else { return nil }
    let digits = text[range].filter(\.isNumber)
    return pid_t(digits)
  }
}
