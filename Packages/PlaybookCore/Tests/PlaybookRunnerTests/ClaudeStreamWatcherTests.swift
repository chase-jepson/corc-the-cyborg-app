import CommandOSShell
import Darwin
import Foundation
import OrchestrationCore
import PlaybookRunner
import SessionAllocation
import XCTest

/// PB2a issue 5 (plan §3.3 step 8, A2, O3): the stream watcher kills before the first turn.
final class ClaudeStreamWatcherTests: XCTestCase {
  private var scratch: URL!
  /// Each fake agent run by `watch`: tearDown ends what is left of its group (`PB2bScratch.endGroup`).
  private var ranCLIs: [ProcessStartIdentity?] = []

  private func makeWatcher() throws -> ClaudeStreamWatcher {
    ClaudeStreamWatcher(expectation: try PB0Evidence.pinnedExpectation())
  }

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/commandos-test-pb2a-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    ranCLIs.forEach { XCTAssertTrue(PB2bScratch.endGroup(of: $0), "a fake CLI's group outlived its SIGKILLs") }
    try? FileManager.default.removeItem(at: scratch)
  }

  private func line(_ object: [String: Any]) throws -> Data { try PB0Evidence.line(object) }

  private func pinnedInit(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
    var event = try PB0Evidence.pinnedInit()
    change(&event)
    return event
  }

  private func assistant(toolUse tool: String) -> [String: Any] {
    ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "toolu_1", "name": tool, "input": [:]]]]]
  }

  private let result: [String: Any] = [
    "type": "result", "subtype": "success", "is_error": false, "result": "REPORT", "num_turns": 3,
    "permission_denials": [["tool_name": "Read", "tool_use_id": "toolu_2", "tool_input": [:]]],
  ]

  // MARK: - line by line

  /// A passing init, attested tool calls, a refusal and the result: nothing is killed, and the
  /// result (report, refused tools, turns) is kept.
  func testAnAttestedRunProceedsAndKeepsTheResult() throws {
    let watcher = try makeWatcher()
    let lines = [
      try line(try pinnedInit()), try line(assistant(toolUse: "Read")), try line(assistant(toolUse: "Grep")),
      try line(["type": "system", "subtype": "permission_denied", "tool_name": "Read"]),
      try line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "toolu_1"]]]]),
      Data(), Data(" \r".utf8), try line(result),
    ]
    for line in lines {
      XCTAssertEqual(watcher.receive(line), .proceed)
    }
    XCTAssertTrue(watcher.isAttested)
    XCTAssertNil(watcher.violation)
    XCTAssertEqual(
      watcher.result, ClaudeRunResult(subtype: "success", isError: false, report: "REPORT", deniedTools: ["Read"], turns: 3))
  }

  /// ⟲ A mismatched init is killed on that very line, before any turn; every later line is a kill.
  func testAMismatchedInitIsKilledOnItsOwnLine() throws {
    let watcher = try makeWatcher()
    XCTAssertEqual(watcher.receive(try line(try pinnedInit { $0["permissionMode"] = "bypassPermissions" })), .kill)
    XCTAssertEqual(watcher.violation, .initMismatch([.permissionMode("bypassPermissions")]))
    XCTAssertEqual(watcher.violation?.isFenceBreach, true)
    XCTAssertEqual(watcher.receive(try line(assistant(toolUse: "Read"))), .kill)
    XCTAssertFalse(watcher.isAttested)
  }

  /// ⟲ The first event must be the init: a turn before it is a breach; an unreadable line or an
  /// error result first is a stopped run, not a breach.
  func testAnEventBeforeTheInitIsKilled() throws {
    let turnFirst = try makeWatcher()
    XCTAssertEqual(turnFirst.receive(try line(assistant(toolUse: "Read"))), .kill)
    XCTAssertEqual(turnFirst.violation, .eventBeforeInit("assistant"))
    XCTAssertEqual(turnFirst.violation?.isFenceBreach, true)

    let garbageFirst = try makeWatcher()
    XCTAssertEqual(garbageFirst.receive(Data("Error: something".utf8)), .kill)
    XCTAssertEqual(garbageFirst.violation, .eventBeforeInit("unreadable"))
    XCTAssertEqual(garbageFirst.violation?.isFenceBreach, false)

    let resultFirst = try makeWatcher()
    XCTAssertEqual(resultFirst.receive(try line(["type": "result", "subtype": "error_during_execution"])), .kill)
    XCTAssertEqual(resultFirst.violation?.isFenceBreach, false)
  }

  /// ⟲ Live 2026-09-30: Claude 2.1.286 sometimes pushes `system/commands_changed` (its slash-command
  /// list; no turn, no tool) BEFORE the init. That one event is let through; the init is still
  /// attested next. Any other event before the init — a hook event is a breach — is still killed.
  func testCommandsChangedBeforeTheInitIsLetThroughAndNothingElse() throws {
    let commandsChanged: [String: Any] = [
      "type": "system", "subtype": "commands_changed", "commands": [["name": "review"]], "uuid": "u", "session_id": "s",
    ]
    let watcher = try makeWatcher()
    XCTAssertEqual(watcher.receive(try line(commandsChanged)), .proceed)
    XCTAssertFalse(watcher.isAttested)
    XCTAssertEqual(watcher.receive(try line(try pinnedInit())), .proceed)
    XCTAssertTrue(watcher.isAttested)

    let stillChecked = try makeWatcher()
    XCTAssertEqual(stillChecked.receive(try line(commandsChanged)), .proceed)
    XCTAssertEqual(stillChecked.receive(try line(try pinnedInit { $0["apiKeySource"] = "ANTHROPIC_API_KEY" })), .kill)

    let hookFirst = try makeWatcher()
    XCTAssertEqual(hookFirst.receive(try line(["type": "system", "subtype": "hook_started"])), .kill)
    XCTAssertEqual(hookFirst.violation, .eventBeforeInit("system/hook_started"))
    XCTAssertEqual(hookFirst.violation?.isFenceBreach, true)

    let unknownFirst = try makeWatcher()
    XCTAssertEqual(unknownFirst.receive(try line(["type": "system", "subtype": "notification"])), .kill)
    XCTAssertEqual(unknownFirst.violation?.isFenceBreach, false)
  }

  /// ⟲ After the init, a call to a tool the init did not attest is killed.
  func testAToolCallOutsideTheAttestedSetIsKilled() throws {
    let watcher = try makeWatcher()
    XCTAssertEqual(watcher.receive(try line(try pinnedInit())), .proceed)
    XCTAssertEqual(watcher.receive(try line(assistant(toolUse: "Bash"))), .kill)
    XCTAssertEqual(watcher.violation, .unattestedToolUse("Bash"))
    XCTAssertEqual(watcher.violation?.isFenceBreach, true)
  }

  /// A second init mid-run is attested again.
  func testALaterInitIsCheckedAgain() throws {
    let watcher = try makeWatcher()
    XCTAssertEqual(watcher.receive(try line(try pinnedInit())), .proceed)
    let widened = try pinnedInit { $0["mcp_servers"] = [["name": "late", "status": "connected"]] }
    XCTAssertEqual(watcher.receive(try line(widened)), .kill)
    XCTAssertEqual(watcher.violation, .initMismatch([.mcpServers(["late"])]))
  }

  // MARK: - fails closed after the init (review LOW-3)

  /// ⟲ An assistant event is checked whatever its subtype.
  func testAnAssistantEventWithASubtypeIsStillChecked() throws {
    let watcher = try makeWatcher()
    XCTAssertEqual(watcher.receive(try line(try pinnedInit())), .proceed)
    var partial = assistant(toolUse: "Bash")
    partial["subtype"] = "partial"
    XCTAssertEqual(watcher.receive(try line(partial)), .kill)
    XCTAssertEqual(watcher.violation, .unattestedToolUse("Bash"))
  }

  /// ⟲ Every block whose type ends in `tool_use` is a tool call: a server tool (web search), an MCP
  /// tool, or a tool call in any event, not only `assistant`.
  func testServerAndMCPToolCallsAndToolCallsInAnyEventAreChecked() throws {
    for (type, name, eventType) in [
      ("server_tool_use", "web_search", "assistant"), ("mcp_tool_use", "mcp__node_repl__js", "assistant"),
      ("tool_use", "Write", "user"),
    ] {
      let watcher = try makeWatcher()
      XCTAssertEqual(watcher.receive(try line(try pinnedInit())), .proceed)
      let event: [String: Any] = [
        "type": eventType, "message": ["content": [["type": type, "id": "t", "name": name, "input": [:]]]],
      ]
      XCTAssertEqual(watcher.receive(try line(event)), .kill, type)
      XCTAssertEqual(watcher.violation, .unattestedToolUse(name), type)
    }
  }

  /// ⟲ After the init, a line that is not a JSON object cannot be checked, so it is killed — a failed
  /// run, not a breach. Blank lines carry nothing and pass.
  func testAnUnreadableLineAfterTheInitIsKilled() throws {
    for unreadable in ["not json", #"["array"]"#, #"{"type":"assistant","message":{"content":[{"type":"tool_u"#] {
      let watcher = try makeWatcher()
      XCTAssertEqual(watcher.receive(try line(try pinnedInit())), .proceed)
      XCTAssertEqual(watcher.receive(Data()), .proceed)
      XCTAssertEqual(watcher.receive(Data(unreadable.utf8)), .kill, unreadable)
      XCTAssertEqual(watcher.violation, .unreadableEvent)
      XCTAssertEqual(watcher.violation?.isFenceBreach, false)
    }
  }

  // MARK: - with a fake agent (a /bin/sh script, never claude)

  /// Writes a fake `claude` that reads the prompt to EOF (as the real CLI does), records what it was
  /// given, prints `first`, waits 1 s, touches the turn marker, then prints `rest`.
  private func fakeAgent(first: Data, rest: [Data], thenHang: Bool = false) throws -> URL {
    let firstFile = scratch.appendingPathComponent("first.jsonl")
    let restFile = scratch.appendingPathComponent("rest.jsonl")
    try (first + Data([0x0A])).write(to: firstFile)
    try rest.reduce(Data()) { $0 + $1 + Data([0x0A]) }.write(to: restFile)
    let dir = scratch.path
    let script = """
      #!/bin/sh
      cat > '\(dir)/prompt.txt'
      printf '%s\\n' "$@" > '\(dir)/args.txt'
      env > '\(dir)/env.txt'
      pwd -P > '\(dir)/cwd.txt'
      cat '\(firstFile.path)'
      sleep 1
      touch '\(dir)/turn-marker'
      cat '\(restFile.path)'
      \(thenHang ? "sleep 30" : "")
      """
    let url = scratch.appendingPathComponent("claude")
    try Data(script.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
  }

  private func command(executable: URL, launchDirectory: URL) throws -> AuditCommand {
    try AuditCommandBuilder.make(
      AuditCommandRequest(
        account: AgentAccount(
          subscription: .claudePersonal, executablePath: executable.path, configHome: scratch.path),
        defaultClaudeConfigHome: scratch.path, reportedVersion: "2.1.286 (Claude Code)", model: "haiku",
        launchDirectory: launchDirectory, prompt: Data("PROMPT-8c1e: audit this copy".utf8), timeLimit: 4,
        baseEnvironment: [
          "HOME": scratch.path, "PATH": "/usr/bin:/bin", "ANTHROPIC_API_KEY": "dummy-key", "CLAUDECODE": "1",
        ], environmentTag: UUID().uuidString))
  }

  private func watch(_ command: AuditCommand) async -> (ClaudeStreamWatcher, BoundedProcessResult) {
    guard case .claudeInit(let expectation) = command.attestation else { fatalError("claude only") }
    let watcher = ClaudeStreamWatcher(expectation: expectation)
    let result = await BoundedProcess().run(command.processSpec, hooks: watcher.hooks())
    ranCLIs.append(result.identity)
    return (watcher, result)
  }

  /// End to end with a fake agent: the pinned argv, the stripped environment, the copy as working
  /// folder and the prompt on stdin all reach it; its good init passes, its turn runs, and its
  /// result is kept.
  func testAFakeAgentWithAGoodInitRunsAndGetsWhatTheCommandSays() async throws {
    let launch = scratch.appendingPathComponent("copy", isDirectory: true)
    try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
    let agent = try fakeAgent(
      first: try line(try pinnedInit { $0["cwd"] = launch.path }),
      rest: [try line(assistant(toolUse: "Read")), try line(result)])
    let command = try command(executable: agent, launchDirectory: launch)

    let (watcher, run) = await watch(command)

    XCTAssertNil(run.stop)
    XCTAssertEqual(run.termination, .exited(0))
    XCTAssertNil(watcher.violation)
    XCTAssertEqual(watcher.result?.report, "REPORT")
    let text = { (name: String) in (try? String(contentsOf: self.scratch.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    XCTAssertEqual(text("prompt.txt"), "PROMPT-8c1e: audit this copy")
    XCTAssertEqual(text("args.txt").split(separator: "\n").map(String.init), command.arguments)
    // `launch` is already a real path (/private/tmp, not the /tmp link), so `pwd -P` must match it.
    XCTAssertEqual(text("cwd.txt").trimmingCharacters(in: .newlines), launch.path)
    let environment = text("env.txt")
    XCTAssertFalse(environment.contains("ANTHROPIC_API_KEY"))
    XCTAssertFalse(environment.contains("CLAUDECODE"))
    XCTAssertTrue(environment.contains("CLAUDE_CODE_DISABLE_AUTO_MEMORY=1"))
    XCTAssertTrue(environment.contains("COMMANDOS_AGENT_SESSION=1"))
  }

  /// ⟲ A fake agent whose init loads Bash is killed on its init line — before its "turn" (the
  /// marker it would touch 1 s later) and long before the 4 s time limit.
  func testAFakeAgentWithABadInitIsKilledBeforeItsFirstTurn() async throws {
    let launch = scratch.appendingPathComponent("copy", isDirectory: true)
    try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
    let badInit = try pinnedInit { event in
      event["tools"] = ["Bash", "Glob", "Grep", "Read"]
      event["cwd"] = launch.path
    }
    let agent = try fakeAgent(first: try line(badInit), rest: [try line(result)], thenHang: true)
    let command = try command(executable: agent, launchDirectory: launch)
    let start = Date()

    let (watcher, run) = await watch(command)
    try await Task.sleep(nanoseconds: 1_500_000_000)

    XCTAssertEqual(watcher.violation, .initMismatch([.tools(["Bash"])]))
    XCTAssertEqual(run.stop, .hookKilled)
    XCTAssertEqual(run.termination, .signaled(SIGKILL))
    XCTAssertLessThan(Date().timeIntervalSince(start), 3.5, "the kill waited")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: scratch.appendingPathComponent("turn-marker").path),
      "the fake agent reached its turn")
    XCTAssertNil(watcher.result)
  }

  /// ⟲ End to end: a 17 MB event is cut at BoundedProcess's 16 MB line cap, so it reaches the watcher
  /// as broken JSON and the run is killed instead of letting an unchecked line through.
  func testALineCutAtTheCapIsKilled() async throws {
    let launch = scratch.appendingPathComponent("copy", isDirectory: true)
    try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
    let huge = scratch.appendingPathComponent("huge.jsonl")
    let text = String(repeating: "a", count: BoundedProcess.maximumLineLength + 1_000_000)
    try Data(#"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}]}}"#.utf8).write(to: huge)
    let agent = try fakeAgent(
      first: try line(try pinnedInit { $0["cwd"] = launch.path }), rest: [try Data(contentsOf: huge)], thenHang: true)
    let command = try command(executable: agent, launchDirectory: launch)

    let (watcher, run) = await watch(command)

    XCTAssertEqual(watcher.violation, .unreadableEvent)
    XCTAssertEqual(run.stop, .hookKilled)
  }

  // MARK: - leftover messaging socket (review LOW-5)

  /// ⟲ A killed fake agent's own socket (`<dir>/<pid>.sock`, bound by the child itself, as Claude
  /// does) is removed once it is dead; a bystander's socket in the same folder stays.
  func testAKilledAgentsSocketIsRemovedAndNoOtherOne() async throws {
    let launch = scratch.appendingPathComponent("copy", isDirectory: true)
    let sockets = scratch.appendingPathComponent("socks", isDirectory: true)
    try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)
    let bystander = try spawnSleeper()
    defer { reap(bystander, killing: true) }
    try bindSocket(at: sockets.appendingPathComponent("\(bystander).sock").path)
    let badInit = try line(try pinnedInit { event in
      event["permissionMode"] = "bypassPermissions"
      event["cwd"] = launch.path
    })
    let initFile = scratch.appendingPathComponent("init.jsonl")
    try (badInit + Data([0x0A])).write(to: initFile)
    let perl = #"use IO::Socket::UNIX; $|=1; my $s = IO::Socket::UNIX->new(Type => SOCK_STREAM(), Local => "$ARGV[0]/$$.sock", Listen => 1) or die "bind: $!"; open(my $f, "<", $ARGV[1]) or die; print <$f>; sleep 30;"#
    let script = "#!/bin/sh\ncat > /dev/null\nexec /usr/bin/perl -e '\(perl)' '\(sockets.path)' '\(initFile.path)'\n"
    let agent = scratch.appendingPathComponent("claude")
    try Data(script.utf8).write(to: agent)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agent.path)
    let command = try command(executable: agent, launchDirectory: launch)
    guard case .claudeInit(let expectation) = command.attestation else { return XCTFail("claude only") }
    let watcher = ClaudeStreamWatcher(expectation: expectation, socketCleanup: ClaudeSocketCleanup(directory: sockets.path))

    let run = await BoundedProcess().run(command.processSpec, hooks: watcher.hooks())

    XCTAssertEqual(run.stop, .hookKilled)
    XCTAssertEqual(watcher.violation, .initMismatch([.permissionMode("bypassPermissions")]))
    let left = try FileManager.default.contentsOfDirectory(atPath: sockets.path)
    XCTAssertEqual(left, ["\(bystander).sock"], "the killed agent's socket stayed, or another one went")
  }

  /// ⟲ Only a dead (unreaped) child's own socket goes: never a live process's, never one whose pid
  /// now has another start time, never a file that is not a socket.
  func testTheCleanupRemovesOnlyADeadChildsOwnSocket() throws {
    let cleanup = ClaudeSocketCleanup(directory: scratch.path)
    let live = try spawnSleeper()
    defer { reap(live, killing: true) }
    let liveSocket = scratch.appendingPathComponent("\(live).sock").path
    try bindSocket(at: liveSocket)
    XCTAssertFalse(cleanup.removeSocket(of: try XCTUnwrap(ProcessStartIdentity.read(pid: live))))
    XCTAssertTrue(FileManager.default.fileExists(atPath: liveSocket), "a live process's socket was removed")

    let dead = try spawn(["/bin/sleep", "0"])
    defer { reap(dead, killing: false) }
    var info = siginfo_t()
    while waitid(P_PID, id_t(dead), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
    let identity = try XCTUnwrap(ProcessStartIdentity.read(pid: dead))
    let deadSocket = scratch.appendingPathComponent("\(dead).sock").path
    try Data("not a socket".utf8).write(to: URL(fileURLWithPath: deadSocket))
    XCTAssertFalse(cleanup.removeSocket(of: identity), "a plain file was removed")
    try FileManager.default.removeItem(atPath: deadSocket)
    try bindSocket(at: deadSocket)
    let stale = ProcessStartIdentity(
      pid: dead, processGroupID: identity.processGroupID, startMicroseconds: identity.startMicroseconds + 1)
    XCTAssertFalse(cleanup.removeSocket(of: stale), "a socket was removed for another start time")
    XCTAssertTrue(cleanup.removeSocket(of: identity))
    XCTAssertFalse(FileManager.default.fileExists(atPath: deadSocket))
  }

  private func spawn(_ arguments: [String]) throws -> pid_t {
    var pid: pid_t = 0
    let argv = arguments.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    XCTAssertEqual(posix_spawn(&pid, arguments[0], nil, nil, argv, nil), 0)
    return pid
  }

  private func spawnSleeper() throws -> pid_t { try spawn(["/bin/sleep", "10"]) }

  private func reap(_ pid: pid_t, killing: Bool) {
    if killing { kill(pid, SIGKILL) }
    var status: Int32 = 0
    waitpid(pid, &status, 0)
  }

  /// Binds a unix socket at `path`, then closes it: the socket file stays, as a killed Claude's does.
  private func bindSocket(at path: String) throws {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    defer { close(descriptor) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    XCTAssertLessThan(bytes.count, MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutableBytes(of: &address.sun_path) { raw in raw.copyBytes(from: bytes) }
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    XCTAssertEqual(result, 0, "bind \(path): \(errno)")
  }
}
