import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionAllocation
import XCTest

@testable import AgentBridgeCore

/// lane-mark8 item 1: every hook line carries when Corc's helper was born, by the kernel, beside when it was written. Claude starts the helper in one batch with the owner's own
/// hooks of the same event; on a loaded Mac the helper can write its line a second or more later, and only its birth says when the event happened.
final class HelperBirthStampTests: XCTestCase {
  static let processLimit: TimeInterval = 15

  private var scratch: Scratch!
  private var layout: AgentDataLayout!

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try makeDataRoot(in: scratch)
  }

  override func tearDown() {
    XCTAssertEqual(ChildProcesses.killAll(), 0, "a helper was left running")
    scratch?.remove()
    super.tearDown()
  }

  private var helperURL: URL {
    Bundle(for: Scratch.self).bundleURL.deletingLastPathComponent().appendingPathComponent("commandos-agent")
  }

  private func invocation(_ event: String) -> HelperInvocation {
    HelperInvocation(
      subcommand: .hook, dataRoot: layout.dataFolder.path, socketPath: layout.bridgeSocketPath().path, agent: TestAgents.a, event: event)
  }

  private func spooledHooks() -> [ClaudeHookEvent] {
    let reader = SignalSpoolReader(agent: TestAgents.a.agentID.description, generation: 1, subscription: .claudePersonal)
    return lines(of: layout.signalsFile(TestAgents.a.agentID)).compactMap { line in
      if case .hook(let event) = reader.read(line: Data(line.utf8)) { return event }
      return nil
    }
  }

  /// A pipe's read end that holds `data` and then ends, as the hook's stdin.
  private func stdinDescriptor(_ data: Data) throws -> (descriptor: Int32, pipe: Pipe) {
    let pipe = Pipe()
    try pipe.fileHandleForWriting.write(contentsOf: data)
    try pipe.fileHandleForWriting.close()
    return (pipe.fileHandleForReading.fileDescriptor, pipe)
  }

  private func stopStdin() throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "hook_event_name": "Stop", "session_id": "s1", "transcript_path": "/private/tmp/no-such-transcript.jsonl", "prompt_id": "p1",
      "last_assistant_message": "Done.", "background_tasks": [],
    ])
  }

  /// ⟲ Mutant "the line is stamped when it is written": the real helper, run as Claude runs a hook (`/bin/sh -c '<helper> hook …'`), with the shell held 2 s before it execs the
  /// helper, as a loaded Mac holds a helper's start. The line says the helper was born when the shell was, before the hold, and was written after it. An `exec` keeps the kernel's
  /// start time, so this is when Claude started the hook.
  func testAHelperThatRunsLateStampsItsLineByItsOwnBirth() throws {
    let command = "/bin/sleep 2; exec " + invocation("Stop").shellCommand(helperPath: helperURL.path)
    let spawned = Date()

    let finished = try XCTUnwrap(try Child.run(URL(fileURLWithPath: "/bin/sh"), ["-c", command], stdin: try stopStdin(), limit: Self.processLimit))

    XCTAssertTrue(finished.exitedZero)
    let stop = try XCTUnwrap(spooledHooks().last, "no hook line")
    let born = try XCTUnwrap(stop.bornAt, "the line carries no birth")
    XCTAssertLessThan(abs(born.timeIntervalSince(spawned)), 0.5, "born when the shell was started")
    XCTAssertGreaterThanOrEqual(stop.at.timeIntervalSince(born), 1.8, "written after the hold")
    XCTAssertEqual(stop.signal.bornAt, born)
    XCTAssertEqual(stop.signal.windowAt, born, "the turn windows place it at its birth")
    XCTAssertEqual(stop.signal.at, stop.at, "every other rule keeps the time it was written")
  }

  /// ⟲ The hook run hands its line builder both times, and the line keeps both: a helper born 3 s before it writes says so. A birth it can't read leaves the line as before.
  func testTheHookRunCarriesItsBirthBesideItsWriteTime() throws {
    // An hour ago: the reader refuses a line from the future.
    let written = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 3_600).rounded())
    let born = written.addingTimeInterval(-3)
    let projector = SpoolLineProjector(
      hookLine: { stdin, event, agent, at, born, keepReply in
        ClaudeHookProjection.line(
          stdin: stdin, event: event, agent: agent.agentID.description, generation: agent.generation.rawValue, at: at, born: born,
          keepReply: keepReply)
      },
      statusLine: { _, _, _ in Data() })
    for birth in [born, nil] {
      let stdin = try stdinDescriptor(try stopStdin())
      let outcome = HookRun.perform(
        arguments: invocation("Stop").arguments, stdin: stdin.descriptor, projector: projector, now: { written }, born: { birth })
      XCTAssertEqual(outcome, .appended)
      let stop = try XCTUnwrap(spooledHooks().last)
      XCTAssertEqual(stop.at, written)
      XCTAssertEqual(stop.bornAt, birth)
    }
  }

  /// ⟲ This process's own birth, as the helper reads it: the kernel's start time of the test process, so before now.
  func testOwnBirthIsThisProcesssKernelStartTime() throws {
    let born = try XCTUnwrap(HookRun.ownBirth())
    XCTAssertLessThan(born, Date())
    XCTAssertEqual(born, LiveProcessTable().record(of: getpid()).map { Date(timeIntervalSince1970: Double($0.identity.startMicroseconds) / 1_000_000) })
  }
}
