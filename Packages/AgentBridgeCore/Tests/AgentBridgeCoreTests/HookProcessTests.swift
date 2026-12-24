import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// `commandos-agent hook` as a process (plan §3.3 #1, A4 addendum, S5 #5, I24): our hook is in the
/// path of every permission prompt, so its stdout is empty and it exits 0 on every path, it never takes
/// longer than its 200 ms deadline (plus process start), and it never waits on a lock. Run through
/// `bridge-probe agent`, the helper with a stand-in line builder.
final class HookProcessTests: XCTestCase {
  /// Generous for a loaded Mac; the hook's own deadline is 0.2 s.
  static let processLimit: TimeInterval = 3

  private var scratch: Scratch!
  private var layout: AgentDataLayout!

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try makeDataRoot(in: scratch)
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: probeURL.path), probeURL.path)
  }

  override func tearDown() {
    XCTAssertEqual(ChildProcesses.killAll(), 0, "a hook was left running")
    scratch?.remove()
    super.tearDown()
  }

  private var spool: URL { layout.signalsFile(TestAgents.a.agentID) }

  private func arguments(event: String = "Stop", dataRoot: String? = nil, agent: AgentRef = TestAgents.a) -> [String] {
    ["agent"] + HelperInvocation(
      subcommand: .hook, dataRoot: dataRoot ?? layout.dataFolder.path, socketPath: layout.dataFolder.path + "/run/agent.sock",
      agent: agent, event: event
    ).arguments
  }

  private func runHook(_ arguments: [String], stdin: Data, file: StaticString = #filePath, line: UInt = #line) throws -> Finished {
    let finished = try XCTUnwrap(
      try Child.run(probeURL, arguments, stdin: stdin, limit: Self.processLimit), "the hook did not end", file: file, line: line)
    XCTAssertTrue(finished.exitedZero, "status \(finished.status) \(finished.reason)", file: file, line: line)
    XCTAssertEqual(finished.stdout, Data(), "the hook printed on stdout", file: file, line: line)
    XCTAssertEqual(finished.stderr, Data(), file: file, line: line)
    return finished
  }

  /// ⟲ Every hook event C0 recorded: one line each, nothing on stdout, exit 0.
  func testEveryRecordedEventAppendsOneLineAndPrintsNothing() throws {
    let fixtures = try hookStdinFixtures()
    XCTAssertEqual(Set(fixtures.map(\.hook)).count, 11, "C0 recorded 11 distinct hook events")
    for (hook, stdin) in fixtures {
      _ = try runHook(arguments(event: hook), stdin: stdin)
    }
    let spooled = try lines(of: spool).map { try JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
    XCTAssertEqual(spooled.map { $0["event"] }, fixtures.map(\.hook))
    XCTAssertEqual(spooled.map { $0["stdin_bytes"] }, fixtures.map { "\($0.stdin.count)" })
    XCTAssertTrue(spooled.allSatisfy { $0["agent"] == TestAgents.a.agentID.description && $0["gen"] == "1" })
  }

  /// ⟲ Errors too: bad arguments, a missing data root or agent folder, unreadable or oversized stdin, a
  /// folder where the spool goes — each ends with exit 0 and an empty stdout.
  func testEveryErrorPathExitsZeroAndPrintsNothing() throws {
    let stop = try XCTUnwrap(try hookStdinFixtures().first { $0.hook == "Stop" }).stdin
    var badEvent = arguments()
    badEvent.removeLast(2)
    try FileManager.default.createDirectory(at: layout.signalsFile(TestAgents.b.agentID), withIntermediateDirectories: true)
    let cases: [(String, [String], Data)] = [
      ("no options", ["agent", "hook"], stop),
      ("no event", badEvent, stop),
      ("relative data root", arguments(dataRoot: "data"), stop),
      ("missing data root", arguments(dataRoot: scratch.path + "/nowhere"), stop),
      ("no agent folder", arguments(agent: TestAgents.c), stop),
      ("not JSON", arguments(), Data("{not json".utf8)),
      ("over 1 MB", arguments(), Data(repeating: 0x20, count: HookRun.maximumStdinBytes + 4096)),
      ("folder at the spool", arguments(agent: TestAgents.b), stop),
    ]
    for (name, words, stdin) in cases {
      let finished = try XCTUnwrap(try Child.run(probeURL, words, stdin: stdin, limit: Self.processLimit), name)
      XCTAssertTrue(finished.exitedZero, "\(name): status \(finished.status) \(finished.reason)")
      XCTAssertEqual(finished.stdout, Data(), "\(name): stdout")
    }
  }

  /// The deadline is I24's 200 ms at most (a looser constant fails here).
  static let absoluteBound: TimeInterval = 0.5

  /// ⟲ A stdin that never closes is dropped at the deadline: exit 0 with nothing appended, never a wait —
  /// and within an absolute bound, process start included.
  func testAStalledStdinEndsAtTheDeadline() throws {
    XCTAssertLessThanOrEqual(HookProcess.deadline, 0.2)
    let child = Child(probeURL, arguments())
    try child.start()
    child.write(Data("{\"hook_event_name\":".utf8))
    let finished = try XCTUnwrap(child.wait(limit: Self.processLimit), "the hook waited for its stdin")
    child.closeStdin()
    XCTAssertTrue(finished.exitedZero)
    XCTAssertEqual(finished.stdout, Data())
    XCTAssertGreaterThanOrEqual(finished.seconds, HookProcess.deadline * 0.9, "it ended before reading stdin")
    XCTAssertLessThan(finished.seconds, Self.absoluteBound, "the deadline is longer than 200 ms")
    XCTAssertEqual(lines(of: spool), [])
  }

  /// ⟲ A pipe at the spool path (nobody reading) fails the open at once — it never blocks — and the
  /// hook exits 0.
  func testAPipeAtTheSpoolFailsFast() throws {
    XCTAssertEqual(mkfifo(spool.path, 0o600), 0)
    let finished = try runHook(arguments(), stdin: Data("{}".utf8))
    XCTAssertLessThan(finished.seconds, HookProcess.deadline * 0.9, "the open waited on the pipe")
  }

  /// ⟲ A crash still ends with status 0: a SIGSEGV delivered while the hook runs.
  func testACrashSignalStillExitsZero() throws {
    let child = Child(probeURL, arguments())
    try child.start()
    let started = Date()
    // The hook's worker thread exists once its signal handlers are in place.
    while threadCount(of: child.pid) < 2, Date().timeIntervalSince(started) < 1 { usleep(500) }
    XCTAssertEqual(kill(child.pid, SIGSEGV), 0, "the hook ended before the signal")
    let finished = try XCTUnwrap(child.wait(limit: Self.processLimit))
    child.closeStdin()
    XCTAssertEqual(finished.reason, .exit, "the crash signal killed the hook")
    XCTAssertEqual(finished.status, 0)
    XCTAssertEqual(finished.stdout, Data())
  }

  /// ⟲ A Swift trap inside the line builder (SIGTRAP) still ends with status 0 and an empty stdout.
  func testATrapInTheBuilderStillExitsZero() throws {
    _ = try runHook(arguments(), stdin: Data("COMMANDOS-TEST-TRAP".utf8))
    XCTAssertEqual(lines(of: spool), [])
  }

  /// ⟲ Input nested past `JSONDepth.maximum` never reaches a decoder: the builder gets nothing (the
  /// line reads as unreadable), and the hook exits 0.
  func testDeeplyNestedInputIsSpooledUnread() throws {
    let deep = Data((#"{"hook_event_name":"PreToolUse","tool_input":"# + String(repeating: "[", count: 300)
      + String(repeating: "]", count: 300) + "}").utf8)
    _ = try runHook(arguments(event: "PreToolUse"), stdin: deep)
    let line = try JSONDecoder().decode([String: String].self, from: Data(try XCTUnwrap(lines(of: spool).first).utf8))
    XCTAssertEqual(line["stdin_bytes"], "0")
    XCTAssertEqual(line["parsed"], "no")
    XCTAssertEqual(line["event"], "PreToolUse")
  }

  /// ⟲ The worker has a large stack: a builder that needs about 2 MB (four times a default thread's)
  /// still spools its line.
  func testTheWorkerHasALargeStack() throws {
    _ = try runHook(arguments(), stdin: Data("COMMANDOS-TEST-RECURSE 2000".utf8))
    let line = try JSONDecoder().decode([String: String].self, from: Data(try XCTUnwrap(lines(of: spool).first).utf8))
    XCTAssertNotNil(line["recursed"])
  }

  /// ⟲ Even a stack overflow on the worker ends with status 0: the crash handler runs on an alternate
  /// signal stack.
  func testAStackOverflowStillExitsZero() throws {
    _ = try runHook(arguments(), stdin: Data("COMMANDOS-TEST-RECURSE 100000".utf8))
    XCTAssertEqual(lines(of: spool), [])
  }
}
