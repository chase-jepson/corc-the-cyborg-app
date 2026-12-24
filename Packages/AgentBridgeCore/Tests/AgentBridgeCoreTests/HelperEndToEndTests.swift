import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionAllocation
import XCTest

@testable import AgentBridgeCore

/// The real `commandos-agent` against a temp layout (plan S5 #6): what it spools is what the app's
/// reader (AgentSignalsCore) reads, its status line is the user's own, and its MCP server reaches a
/// real bridge socket from inside a pane tree.
final class HelperEndToEndTests: XCTestCase {
  static let processLimit: TimeInterval = 10

  private var scratch: Scratch!
  private var layout: AgentDataLayout!
  private var server: BridgeServer?

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try makeDataRoot(in: scratch)
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helperURL.path), helperURL.path)
  }

  override func tearDown() {
    server?.stop()
    XCTAssertEqual(ChildProcesses.killAll(), 0, "a helper was left running")
    scratch?.remove()
    super.tearDown()
  }

  private var helperURL: URL {
    Bundle(for: Scratch.self).bundleURL.deletingLastPathComponent().appendingPathComponent("commandos-agent")
  }

  private func arguments(_ subcommand: HelperSubcommand, event: String? = nil, command: String? = nil) -> [String] {
    HelperInvocation(
      subcommand: subcommand, dataRoot: layout.dataFolder.path, socketPath: layout.bridgeSocketPath().path,
      agent: TestAgents.a, event: event, command: command
    ).arguments
  }

  private func spooled() -> [SpoolEntry] {
    let reader = SignalSpoolReader(agent: TestAgents.a.agentID.description, generation: 1, subscription: .claudePersonal)
    return lines(of: layout.signalsFile(TestAgents.a.agentID)).map { reader.read(line: Data($0.utf8)) }
  }

  /// ⟲ Every recorded hook event, then a status-line update: each line the real helper appends reads
  /// back in the app's reader as this agent generation's hook event or status-line sample — never
  /// another generation, never unreadable. The hook prints nothing, exits 0, and copies no
  /// `tool_input`.
  func testWhatTheHelperSpoolsTheAppReads() throws {
    let fixtures = try hookStdinFixtures()
    var slowest: TimeInterval = 0
    for (hook, stdin) in fixtures {
      let finished = try XCTUnwrap(try Child.run(helperURL, arguments(.hook, event: hook), stdin: stdin, limit: Self.processLimit))
      XCTAssertTrue(finished.exitedZero, hook)
      XCTAssertEqual(finished.stdout, Data(), hook)
      slowest = max(slowest, finished.seconds)
    }
    let status = try fixture("claude/statusline-stdin.jsonl").split(separator: 0x0A)[1]
    let relayed = try XCTUnwrap(try Child.run(helperURL, arguments(.statusline, command: "cat"), stdin: Data(status), limit: Self.processLimit))
    XCTAssertEqual(relayed.stdout, Data(status), "the status line is the user's own")

    let entries = spooled()
    XCTAssertEqual(entries.count, fixtures.count + 1)
    let hookNames = entries.compactMap { entry -> String? in
      if case .hook(let event) = entry { return event.name }
      return nil
    }
    XCTAssertEqual(hookNames, fixtures.map(\.hook))
    guard case .statusLine(let sample) = entries.last else { return XCTFail("no status-line sample: \(entries.last!)") }
    XCTAssertEqual(sample.windowTokens, 1_000_000)
    XCTAssertEqual(sample.usedPercentage, 6)
    XCTAssertFalse(sample.isUnreadable)

    let raw = text((try? Data(contentsOf: layout.signalsFile(TestAgents.a.agentID))) ?? Data())
    XCTAssertFalse(raw.contains("touch c0-perm-probe.txt"), "tool_input was copied into the spool")
    print("slowest real hook run: \(String(format: "%.3f", slowest)) s")
  }

  private func permissions(of url: URL) -> mode_t? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    return info.st_mode & 0o777
  }

  private func stopStdin(_ reply: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "hook_event_name": "Stop", "session_id": "s1", "transcript_path": "/private/tmp/no-such-transcript.jsonl",
      "prompt_id": "req", "last_assistant_message": reply, "background_tasks": [],
    ])
  }

  /// ⟲ MUST-2 (R-C1b): a `Stop` whose reply holds a rotation marker and runs past the line's 1 KB. The real
  /// helper keeps the whole reply in the agent's `replies/` folder — one 0600 file in the 0700 folder, nothing
  /// else left there — before it appends the line that names it; the bytes the app takes from that file are the
  /// reply the line describes. A long reply with no marker leaves no file. Both runs print nothing and exit 0.
  func testTheHelperKeepsARotationRepliesWholeTextForTheApp() throws {
    let nonce = "0123456789abcdef"
    let handoff = (["CORC-HANDOFF-BEGIN \(nonce)"]
      + Array(repeating: "Next: a line of the handoff that is long enough to matter.", count: 40)
      + ["STATUS: working", "CORC-HANDOFF-END \(nonce)"]).joined(separator: "\n")
    let folder = layout.repliesFolder(TestAgents.a.agentID)
    let store = ReplyCaptureStore(layout: layout, agent: TestAgents.a.agentID)

    let kept = try XCTUnwrap(try Child.run(helperURL, arguments(.hook, event: "Stop"), stdin: try stopStdin(handoff), limit: Self.processLimit))

    XCTAssertTrue(kept.exitedZero)
    XCTAssertEqual(kept.stdout, Data())
    guard case .hook(let event)? = spooled().last, case .stop(let end) = event.kind else {
      return XCTFail("no Stop line: \(spooled())")
    }
    let capture = try XCTUnwrap(end.capture, "the Stop line names no kept reply")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["1-\(capture.file).reply"])
    XCTAssertEqual(permissions(of: folder.appendingPathComponent("1-\(capture.file).reply")), 0o600)
    XCTAssertEqual(permissions(of: folder), 0o700)
    let bytes = try XCTUnwrap(store.take(capture.file, generation: TestAgents.a.generation))
    XCTAssertEqual(end.capturedReply(from: bytes), handoff, "the app reads the whole reply")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "taken once")

    let plain = String(repeating: "Fixed the parser, commit 0123456789abcdef.\n", count: 80)
    let unkept = try XCTUnwrap(try Child.run(helperURL, arguments(.hook, event: "Stop"), stdin: try stopStdin(plain), limit: Self.processLimit))

    XCTAssertTrue(unkept.exitedZero)
    guard case .hook(let second)? = spooled().last, case .stop(let plainEnd) = second.kind else {
      return XCTFail("no second Stop line")
    }
    XCTAssertNil(plainEnd.capture)
    XCTAssertEqual(plainEnd.replyLength, plain.utf8.count)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "no marker, no file")
    print("real hook run that keeps a reply: \(String(format: "%.3f", kept.seconds)) s")
  }

  /// ⟲ review-rot4 SHOULD-1: the hook has 200 ms and every Claude `Stop` goes through it, rotating or not. The
  /// largest reply it keeps (256 KB, holding a marker) is kept and its line appended; a reply over that — with a
  /// marker or without, close to the 1 MB of stdin the hook reads — is never scanned or kept, and its `Stop` line
  /// is appended all the same. The cap is the store's own.
  func testTheLargestRepliesStillGetTheirStopLine() throws {
    XCTAssertEqual(ReplyCapture.maximumBytes, ReplyCaptureStore.maximumBytes, "the scan's cap is the store's")
    let marker = "\nCORC-HANDOFF-END 0123456789abcdef\n"
    let line = "Next: a line of the handoff that is long enough to matter.\n"
    func reply(bytes: Int, marker: String) -> String {
      let body = String(repeating: line, count: (bytes - marker.utf8.count) / line.utf8.count)
      return body + String(repeating: "x", count: bytes - marker.utf8.count - body.utf8.count) + marker
    }
    let folder = layout.repliesFolder(TestAgents.a.agentID)
    let cases: [(name: String, reply: String, isKept: Bool)] = [
      ("the cap, with a marker", reply(bytes: ReplyCaptureStore.maximumBytes, marker: marker), true),
      ("over the cap, with a marker", reply(bytes: ReplyCaptureStore.maximumBytes + 1, marker: marker), false),
      // 0.9 MB of text: its line breaks are two bytes each in JSON, and the stdin must stay under the hook's 1 MB.
      ("0.9 MB, with a marker", reply(bytes: HookRun.maximumStdinBytes * 9 / 10, marker: marker), false),
      ("0.9 MB, plain", reply(bytes: HookRun.maximumStdinBytes * 9 / 10, marker: ""), false),
    ]
    for (index, entry) in cases.enumerated() {
      let stdin = try stopStdin(entry.reply)
      XCTAssertLessThanOrEqual(stdin.count, HookRun.maximumStdinBytes, entry.name)
      let finished = try XCTUnwrap(try Child.run(helperURL, arguments(.hook, event: "Stop"), stdin: stdin, limit: Self.processLimit), entry.name)
      XCTAssertTrue(finished.exitedZero, entry.name)
      XCTAssertEqual(finished.stdout, Data(), entry.name)
      let entries = spooled()
      XCTAssertEqual(entries.count, index + 1, "\(entry.name): its Stop line was not appended")
      guard case .hook(let event)? = entries.last, case .stop(let end) = event.kind else {
        XCTFail("\(entry.name): no Stop line")
        continue
      }
      XCTAssertEqual(end.replyLength, entry.reply.utf8.count, entry.name)
      XCTAssertEqual(end.capture != nil, entry.isKept, entry.name)
      let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      XCTAssertEqual(kept.count, entry.isKept ? 1 : 0, entry.name)
      if let capture = end.capture {
        let store = ReplyCaptureStore(layout: layout, agent: TestAgents.a.agentID)
        let bytes = try XCTUnwrap(store.take(capture.file, generation: TestAgents.a.generation))
        XCTAssertEqual(end.capturedReply(from: bytes), entry.reply, entry.name)
      }
      print("real hook run, \(entry.name): \(String(format: "%.3f", finished.seconds)) s")
    }
  }

  /// A pipe's read end that holds `data` and then ends, as the hook's stdin.
  private func stdinDescriptor(_ data: Data) throws -> (descriptor: Int32, pipe: Pipe) {
    let pipe = Pipe()
    try pipe.fileHandleForWriting.write(contentsOf: data)
    try pipe.fileHandleForWriting.close()
    return (pipe.fileHandleForReading.fileDescriptor, pipe)
  }

  /// What the line's builder saw on disk at the moment it asked for a reply to be kept.
  private final class SeenAtKeep: @unchecked Sendable {
    var token: String?
    var isReplyOnDisk = false
    var isLineInSpool = true
  }

  /// ⟲ review-rot4 LOW-5: the reply's file is whole on disk BEFORE its `Stop` line is appended — the app reads the
  /// file when it reads the line, so the other order would send it to a file that is not there yet. At the
  /// moment the line's builder is handed the token, the file is there and the spool holds no line.
  func testAKeptReplyIsOnDiskBeforeItsStopLineIsAppended() throws {
    let spool = layout.signalsFile(TestAgents.a.agentID)
    let folder = layout.repliesFolder(TestAgents.a.agentID)
    let seen = SeenAtKeep()
    let projector = SpoolLineProjector(
      hookLine: { _, _, _, _, _, keepReply in
        seen.token = keepReply(Data("the whole reply".utf8))
        seen.isReplyOnDisk = seen.token.map { FileManager.default.fileExists(atPath: folder.appendingPathComponent("1-\($0).reply").path) } ?? false
        seen.isLineInSpool = !lines(of: spool).isEmpty
        return Data("{\"the\":\"line\"}\n".utf8)
      },
      statusLine: { _, _, _ in Data() })
    let stdin = try stdinDescriptor(try stopStdin("anything"))

    let outcome = HookRun.perform(arguments: arguments(.hook, event: "Stop"), stdin: stdin.descriptor, projector: projector)

    XCTAssertEqual(outcome, .appended)
    XCTAssertNotNil(seen.token, "the hook run keeps what the builder asks it to")
    XCTAssertTrue(seen.isReplyOnDisk, "the reply was not on disk when its line was built")
    XCTAssertFalse(seen.isLineInSpool, "the line was appended before its reply was kept")
    XCTAssertEqual(lines(of: spool), ["{\"the\":\"line\"}"])
  }

  /// ⟲ An agent folder an older CommandOS made has no `replies/` yet: the helper makes no folder of its own. It
  /// keeps nothing, and the `Stop` line is appended as before, naming no file.
  func testWithNoRepliesFolderTheStopLineIsStillAppended() throws {
    let nonce = "0123456789abcdef"
    let reply = "CORC-READY \(nonce)\n" + String(repeating: "More than the one line asked for.\n", count: 60)
    try FileManager.default.removeItem(at: layout.repliesFolder(TestAgents.a.agentID))

    let finished = try XCTUnwrap(try Child.run(helperURL, arguments(.hook, event: "Stop"), stdin: try stopStdin(reply), limit: Self.processLimit))

    XCTAssertTrue(finished.exitedZero)
    XCTAssertEqual(finished.stdout, Data())
    guard case .hook(let event)? = spooled().last, case .stop(let end) = event.kind else {
      return XCTFail("no Stop line: \(spooled())")
    }
    XCTAssertNil(end.capture)
    XCTAssertEqual(end.replyLength, reply.utf8.count)
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.repliesFolder(TestAgents.a.agentID).path))
  }

  /// ⟲ cl5a, review-cl5d L4: the two events CommandOS registers for a team — `TeammateIdle` and `SubagentStop`, in
  /// Claude 2.1.302's key shapes (V1o; an interrupted teammate's `SubagentStop` has no reply) — and a teammate's
  /// `SendMessage`. On stdout a decision could keep a teammate from going idle or a sub-agent working: the real helper
  /// prints nothing for any of them and exits 0, and the app reads each back as that agent's line. Only the message's
  /// recipient reaches the spool, never its text.
  func testTheTeamEventsPrintNothingAndReadBackAsTheAgents() throws {
    let base: [String: Any] = [
      "session_id": "s1", "transcript_path": "/private/tmp/no-such-transcript.jsonl", "cwd": "/private/tmp",
      "prompt_id": "p2", "agent_id": "av1o-mate-FAKE000000000001", "agent_type": "v1o-mate",
    ]
    let stdins: [(String, [String: Any])] = [
      ("SubagentStop", [
        "stop_hook_active": false, "last_assistant_message": "finished", "background_tasks": [], "session_crons": [],
        "agent_transcript_path": "/private/tmp/no-such-agent.jsonl", "permission_mode": "acceptEdits",
      ]),
      ("SubagentStop", ["stop_hook_active": false, "background_tasks": [], "session_crons": []]),
      ("TeammateIdle", ["teammate_name": "v1o-mate", "team_name": "<team>", "permission_mode": "acceptEdits"]),
      ("PostToolUse", [
        "tool_name": "SendMessage", "tool_input": ["to": "team-lead", "summary": "mate done", "message": "mate-done"],
        "tool_response": ["success": true, "message": "Message sent to team-lead's inbox"], "tool_use_id": "toolu_FAKE",
      ]),
    ]
    for (event, fields) in stdins {
      let stdin = try JSONSerialization.data(
        withJSONObject: base.merging(fields) { $1 }.merging(["hook_event_name": event]) { $1 })
      let finished = try XCTUnwrap(try Child.run(helperURL, arguments(.hook, event: event), stdin: stdin, limit: Self.processLimit))
      XCTAssertTrue(finished.exitedZero, "\(event): status \(finished.status) \(finished.reason)")
      XCTAssertEqual(finished.stdout, Data(), "\(event) printed on stdout")
      XCTAssertEqual(finished.stderr, Data(), event)
    }
    let kinds = spooled().map { entry -> AgentSignal.Kind? in
      guard case .hook(let hook) = entry else { return nil }
      return hook.signal.kind
    }
    let mate = "av1o-mate-FAKE000000000001"
    let name = "v1o-mate"
    XCTAssertEqual(kinds, [
      .subAgent(SubAgentSignal(agentID: mate, event: .stopped, agentType: name)),
      .subAgent(SubAgentSignal(agentID: mate, event: .stopped, agentType: name)),
      .subAgent(SubAgentSignal(agentID: mate, event: .wentIdle, agentType: name)),
      .subAgent(SubAgentSignal(agentID: mate, event: .messageSent(to: "team-lead"), agentType: name)),
    ])
    let raw = text((try? Data(contentsOf: layout.signalsFile(TestAgents.a.agentID))) ?? Data())
    XCTAssertFalse(raw.contains("mate-done") || raw.contains("mate done") || raw.contains("inbox"), "a message's text reached the spool")
  }

  /// review-s5 F1 end to end with the real builders: a hook and a status line given input nested 300
  /// deep still end well — the hook exits 0 with its line spooled, the status line prints the user's own
  /// output. Not a revert check of this package's guards: since S1's own review, AgentSignalsCore reads
  /// hook stdin by top-level key and caps its JSON depth, so the real builders are safe on their own
  /// (measured: pre-scan off with 512 KB stacks stays green). The pre-scan, the 16 MB stacks and the
  /// alternate signal stack are revert-checked against a recursive stand-in builder in
  /// HookProcessTests and StatusLineRelayTests.
  func testDeeplyNestedInputNeverReachesTheRealBuilders() throws {
    let deep = Data((#"{"hook_event_name":"PreToolUse","tool_input":"# + String(repeating: "[", count: 300)
      + String(repeating: "]", count: 300) + "}").utf8)
    let hook = try XCTUnwrap(try Child.run(helperURL, arguments(.hook, event: "PreToolUse"), stdin: deep, limit: Self.processLimit))
    XCTAssertTrue(hook.exitedZero, "status \(hook.status) \(hook.reason)")
    XCTAssertEqual(hook.stdout, Data())
    let status = try XCTUnwrap(try Child.run(helperURL, arguments(.statusline, command: "cat"), stdin: deep, limit: Self.processLimit))
    XCTAssertEqual(status.stdout, deep)
    XCTAssertTrue(status.exitedZero)
    let entries = spooled()
    XCTAssertEqual(entries.count, 2)
    if case .hook(let event) = entries.first { XCTAssertEqual(event.name, "PreToolUse") } else { XCTFail("\(entries)") }
  }

  /// The real MCP server, inside a pane stand-in, reaches the bridge and is served as its agent.
  func testTheRealMCPServerIsServedFromItsPane() throws {
    let directory = MutableDirectory()
    let handler = CannedHandler()
    guard case .serving(let started) = try BridgeServer.start(layout: layout, verifier: PeerVerifier(directory: directory), handler: handler)
    else { return XCTFail("another CommandOS serves") }
    server = started

    let command = ShellQuoting.command([helperURL.path] + arguments(.mcp)) + "; exit $?"
    let pane = Child(URL(fileURLWithPath: "/bin/sh"), ["-c", command])
    try pane.start()
    directory.set(TestAgents.a, to: try XCTUnwrap(LiveProcessTable().record(of: pane.pid)).identity)
    let requests = [
      #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#,
      #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
      #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_messages","arguments":{}}}"#,
    ]
    pane.write(Data((requests.joined(separator: "\n") + "\n").utf8))
    pane.closeStdin()
    let finished = try XCTUnwrap(pane.wait(limit: Self.processLimit))
    XCTAssertTrue(finished.exitedZero, text(finished.stderr))
    let replies = try finished.stdout.split(separator: 0x0A).map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
    }
    XCTAssertEqual(replies.compactMap { $0["id"] as? Int }, [0, 1, 2])
    let result = try XCTUnwrap(replies[2]["result"] as? [String: Any])
    XCTAssertEqual(result["isError"] as? Bool, false)
    XCTAssertEqual(handler.calls.map(\.operation), [.readMessages])
    XCTAssertEqual(handler.calls.map(\.caller), [TestAgents.a])
  }
}
