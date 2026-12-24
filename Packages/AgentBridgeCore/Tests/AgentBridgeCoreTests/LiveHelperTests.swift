import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// The helper against real processes and a real socket (plan S5 #4, S5 #5, A12, A14, I3, I27). A
/// spawned `/bin/sh` stands in for each agent pane's root; the MCP helper runs inside it.
final class LiveHelperTests: XCTestCase {
  static let processLimit: TimeInterval = 10

  private var scratch: Scratch!
  private var layout: AgentDataLayout!
  private var server: BridgeServer?
  private let directory = MutableDirectory()
  private let handler = CannedHandler()

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try makeDataRoot(in: scratch, agents: [TestAgents.a, TestAgents.b])
  }

  override func tearDown() {
    server?.stop()
    XCTAssertEqual(ChildProcesses.killAll(), 0, "a pane stand-in was left running")
    scratch?.remove()
    super.tearDown()
  }

  private func startServer() throws {
    guard case .serving(let started) = try BridgeServer.start(layout: layout, verifier: PeerVerifier(directory: directory), handler: handler)
    else { throw CancellationError() }
    server = started
  }

  private func mcpArguments(claiming agent: AgentRef) -> [String] {
    HelperInvocation(subcommand: .mcp, dataRoot: layout.dataFolder.path, socketPath: layout.bridgeSocketPath().path, agent: agent).arguments
  }

  /// A pane stand-in: `/bin/sh` running the MCP helper as its child (`; exit` keeps the shell as the
  /// parent), registered as `pane`'s root before the helper reads its first request.
  private func runPane(_ pane: AgentRef, helperClaiming claimed: AgentRef, requests: [String]) throws -> [[String: Any]] {
    let command = ShellQuoting.command([probeURL.path, "agent"] + mcpArguments(claiming: claimed)) + "; exit $?"
    let shell = Child(URL(fileURLWithPath: "/bin/sh"), ["-c", command])
    try shell.start()
    directory.set(pane, to: try XCTUnwrap(LiveProcessTable().record(of: shell.pid)).identity)
    shell.write(Data((requests.joined(separator: "\n") + "\n").utf8))
    shell.closeStdin()
    let finished = try XCTUnwrap(shell.wait(limit: Self.processLimit), "the MCP helper did not end")
    XCTAssertTrue(finished.exitedZero, text(finished.stderr))
    return try finished.stdout.split(separator: 0x0A).map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
    }
  }

  private static let listSessions = [
    #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#,
    #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
    #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_sessions","arguments":{}}}"#,
  ]

  private func toolResult(_ replies: [[String: Any]], id: Int) throws -> (isError: Bool, text: String) {
    let reply = try XCTUnwrap(replies.first { $0["id"] as? Int == id })
    let result = try XCTUnwrap(reply["result"] as? [String: Any])
    let content = try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
    return (try XCTUnwrap(result["isError"] as? Bool), content)
  }

  /// ⟲ A12: the MCP helper inside A's pane tree speaks for A; the app's handler sees A.
  func testTheHelperInItsOwnPaneIsServed() throws {
    try startServer()
    let replies = try runPane(TestAgents.a, helperClaiming: TestAgents.a, requests: Self.listSessions)
    XCTAssertEqual(replies.count, 2)
    let result = try toolResult(replies, id: 1)
    XCTAssertFalse(result.isError, result.text)
    XCTAssertEqual(result.text, "You are claude·personal·opus 1. No other agent sessions are open in this project.")
    XCTAssertEqual(handler.calls.map(\.caller), [TestAgents.a])
  }

  /// ⟲ I3: a helper in A's pane tree claiming B — whose pane is live in this CommandOS — is refused,
  /// and the handler never hears of it.
  func testAHelperInAnotherPaneClaimingBIsRefused() throws {
    try startServer()
    let paneB = Child(probeURL, ["tree", "30"], collectsOutput: false)
    try paneB.start()
    defer { paneB.kill9() }
    directory.set(TestAgents.b, to: try XCTUnwrap(LiveProcessTable().record(of: paneB.pid)).identity)

    let replies = try runPane(TestAgents.a, helperClaiming: TestAgents.b, requests: Self.listSessions)
    let result = try toolResult(replies, id: 1)
    XCTAssertTrue(result.isError)
    XCTAssertEqual(result.text, BridgeRefusal.unknownCaller.message)
    XCTAssertEqual(handler.calls.count, 0)
  }

  /// With CommandOS down, the tool says so plainly (S5 #3).
  func testWithCommandOSDownTheToolSaysNotReachable() throws {
    let replies = try runPane(TestAgents.a, helperClaiming: TestAgents.a, requests: Self.listSessions)
    let result = try toolResult(replies, id: 1)
    XCTAssertTrue(result.isError)
    XCTAssertEqual(result.text, "Corc is not reachable.")
  }

  /// ⟲ S2's dedupe rule across helper restarts: two separate MCP helper processes — one after the
  /// other in the same pane, as after a relaunch of the server — each send once with the same JSON-RPC
  /// id, and the two sends still carry different request ids (nothing restarts with the process).
  func testTwoHelperProcessesNeverShareARequestID() throws {
    try startServer()
    let send = [#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":{"to":"b","body":"hi"}}}"#]
    for _ in 0..<2 {
      let replies = try runPane(TestAgents.a, helperClaiming: TestAgents.a, requests: send)
      XCTAssertEqual(try toolResult(replies, id: 1).isError, false)
    }
    let ids = handler.calls.map(\.requestID)
    XCTAssertEqual(ids.count, 2)
    XCTAssertEqual(Set(ids).count, 2, "two helper processes sent the same request id")
  }

  /// ⟲ F1: a deeply nested argument gets a parse error and the MCP server keeps serving — the line is
  /// never decoded (a recursive decode of it would overflow a default-size thread stack).
  func testADeeplyNestedLineGetsAParseErrorAndTheServerLivesOn() throws {
    let deep = String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
    let requests = [
      #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"send_message","arguments":{"to":\#(deep),"body":"x"}}}"#,
      #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
    ]
    let replies = try runPane(TestAgents.a, helperClaiming: TestAgents.a, requests: requests)
    XCTAssertEqual(replies.count, 2, "the server died")
    XCTAssertEqual((replies.first?["error"] as? [String: Any])?["code"] as? Int, -32700)
    XCTAssertEqual(replies.last?["id"] as? Int, 2)
    XCTAssertNotNil(replies.last?["result"])
  }

  /// ⟲ A14, I27: with a fake HOME and an isolated data root, every subcommand writes only under the
  /// data root — nothing under HOME.
  func testNothingIsWrittenUnderHome() throws {
    let home = try scratch.folder("home")
    var environment = ProcessInfo.processInfo.environment
    environment["HOME"] = home.path
    let socket = layout.bridgeSocketPath().path
    let common = ["--data-root", layout.dataFolder.path, "--socket", socket, "--agent", TestAgents.a.agentID.description, "--generation", "1"]
    let stdin = try XCTUnwrap(try hookStdinFixtures().first { $0.hook == "Stop" }).stdin

    let hook = try XCTUnwrap(try Child.run(probeURL, ["agent", "hook"] + common + ["--event", "Stop"], stdin: stdin, environment: environment))
    XCTAssertTrue(hook.exitedZero)
    let status = try XCTUnwrap(try Child.run(probeURL, ["agent", "statusline"] + common + ["--", "cat >/dev/null; echo ok"], stdin: stdin, environment: environment))
    XCTAssertEqual(text(status.stdout), "ok\n")
    let mcp = try XCTUnwrap(try Child.run(
      probeURL, ["agent", "mcp"] + common, stdin: Data((Self.listSessions.joined(separator: "\n") + "\n").utf8), environment: environment))
    XCTAssertTrue(mcp.exitedZero)

    XCTAssertEqual(lines(of: layout.signalsFile(TestAgents.a.agentID)).count, 2, "the hook and the status line spooled into the data root")
    let underHome = FileManager.default.enumerator(atPath: home.path)?.allObjects as? [String] ?? []
    XCTAssertEqual(underHome, [], "written under HOME")
  }
}

/// Pane roots the test registers as it spawns them.
final class MutableDirectory: AgentProcessDirectory, @unchecked Sendable {
  private let lock = NSLock()
  private var roots: [AgentRef: AgentProcessIdentity] = [:]

  func set(_ agent: AgentRef, to root: AgentProcessIdentity) {
    lock.withLock { roots[agent] = root }
  }

  func paneRoot(of agent: AgentRef) async -> AgentProcessIdentity? {
    lock.withLock { roots[agent] }
  }
}
