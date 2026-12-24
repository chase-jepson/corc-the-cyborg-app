import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// The `commandos` MCP server (plan §3.9, S5 #2): the handshake C0 recorded from Claude Code 2.1.293,
/// the five tools, and errors — never a crash — for anything malformed.
final class MCPServerTests: XCTestCase {
  private let bridge = RecordingBridge()
  private lazy var server = MCPServer(bridge: bridge)

  private func reply(_ line: String) async throws -> [String: Any]? {
    guard let data = await server.handle(line: Data(line.utf8)) else { return nil }
    XCTAssertEqual(data.last, 0x0A)
    XCTAssertNil(data.dropLast().firstIndex(of: 0x0A), "one line")
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  /// ⟲ Claude's own handshake, replayed from the C0 fixture: `server/discover` gets "method not found"
  /// (Claude then falls back), `initialize` gets the version Claude asked for, the notification gets
  /// nothing, and `tools/list` gets the five tools. Ids come back exactly.
  func testTheRecordedClaudeHandshake() async throws {
    let records = try fixture("claude/mcp-stdio-handshake.jsonl").split(separator: 0x0A).prefix(10).map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
    }
    let client = records.filter { $0["dir"] as? String == "<-client" }.map { $0["msg"]! }
    let lines = try client.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
    XCTAssertEqual(lines.count, 5)

    let discover = try await reply(lines[0])
    XCTAssertEqual(discover?["id"] as? String, "server-discover-probe-1")
    XCTAssertEqual((discover?["error"] as? [String: Any])?["code"] as? Int, -32601)

    let initialize = try await reply(lines[1])
    XCTAssertEqual(initialize?["id"] as? Int, 0)
    let result = try XCTUnwrap(initialize?["result"] as? [String: Any])
    XCTAssertEqual(result["protocolVersion"] as? String, "2025-11-25")
    XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
    XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "commandos")

    let initialized = try await reply(lines[2])
    XCTAssertNil(initialized, "a notification gets no answer")

    let list = try await reply(lines[3])
    XCTAssertEqual(list?["id"] as? Int, 1)
    let tools = try XCTUnwrap((list?["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    XCTAssertEqual(tools.compactMap { $0["name"] as? String }, BridgeTool.allCases.map(\.rawValue))
    for tool in tools {
      let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
      XCTAssertEqual(schema["type"] as? String, "object")
      XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
    }
    XCTAssertEqual(bridge.calls, [], "the handshake never calls CommandOS")
  }

  func testAnUnknownProtocolVersionGetsTheNewest() async throws {
    let answer = try await reply(#"{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
    XCTAssertEqual((answer?["result"] as? [String: Any])?["protocolVersion"] as? String, MCPServer.protocolVersions[0])
  }

  func testEachToolCallReachesTheBridge() async throws {
    bridge.answer = .success(.sent(MessageReceipt(id: "7f3a91c2", state: .waiting, peer: "claude·personal·opus 2")))
    let calls: [(String, BridgeOperation)] = [
      (#""name":"list_sessions""#, .listSessions),
      (#""name":"send_message","arguments":{"to":"claude·personal·opus 2","body":"run the tests"}"#,
       .sendMessage(to: "claude·personal·opus 2", body: "run the tests")),
      (#""name":"read_messages","arguments":{}"#, .readMessages),
      (#""name":"ack_message","arguments":{"id":"7f3a91c2"}"#, .ackMessage(id: "7f3a91c2")),
      (#""name":"message_status","arguments":{"id":"7f3a91c2"}"#, .messageStatus(id: "7f3a91c2")),
      (#""name":"message_status","arguments":{"id":"00000000-0000-4000-8000-0000000000f1"}"#,
       .sendStatus(requestID: UUID(uuidString: "00000000-0000-4000-8000-0000000000f1")!)),
    ]
    for (index, (params, _)) in calls.enumerated() {
      let answer = try await reply(#"{"jsonrpc":"2.0","id":\#(index + 10),"method":"tools/call","params":{\#(params)}}"#)
      XCTAssertEqual(answer?["id"] as? Int, index + 10)
      let result = try XCTUnwrap(answer?["result"] as? [String: Any])
      XCTAssertEqual(result["isError"] as? Bool, false)
      XCTAssertEqual(toolText(result), "Message 7f3a91c2 to claude·personal·opus 2: waiting. Check it with message_status.")
    }
    XCTAssertEqual(bridge.calls, calls.map(\.1))
  }

  /// A refusal and bad arguments are tool errors the agent can read; bad arguments never reach the
  /// bridge.
  func testRefusalsAndBadArgumentsAreToolErrors() async throws {
    bridge.answer = .failure(.notReachable)
    let refused = try await reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_sessions"}}"#)
    let refusedResult = try XCTUnwrap(refused?["result"] as? [String: Any])
    XCTAssertEqual(refusedResult["isError"] as? Bool, true)
    XCTAssertEqual(toolText(refusedResult), "Corc is not reachable.")
    XCTAssertEqual(bridge.calls, [.listSessions])

    let oversized = String(repeating: "b", count: BridgeWire.maximumBodyBytes + 1)
    for params in [
      #""name":"send_message","arguments":{"to":"x"}"#,
      #""name":"send_message","arguments":{"body":"x"}"#,
      #""name":"send_message","arguments":{"to":"x","body":"\#(oversized)"}"#,
      #""name":"ack_message","arguments":{"id":5}"#,
    ] {
      let answer = try await reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{\#(params)}}"#)
      let result = try XCTUnwrap(answer?["result"] as? [String: Any], params)
      XCTAssertEqual(result["isError"] as? Bool, true, params)
    }
    XCTAssertEqual(bridge.calls, [.listSessions], "bad arguments never reach CommandOS")
  }

  /// ⟲ Malformed input gets a JSON-RPC error, never a crash; notifications get no answer.
  func testMalformedInputGetsAnError() async throws {
    let cases: [(String, Int, Any?)] = [
      ("not json", -32700, nil),
      ("[1,2]", -32600, nil),
      (#"{"jsonrpc":"2.0","id":5}"#, -32600, 5),
      (#"{"jsonrpc":"1.0","id":6,"method":"ping"}"#, -32600, 6),
      (#"{"jsonrpc":"2.0","id":"x","method":"resources/list"}"#, -32601, "x"),
      (#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"ping"}}"#, -32602, 8),
      (#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"list_sessions","arguments":[1]}}"#, -32602, 9),
    ]
    for (line, code, id) in cases {
      let replied = try await reply(line)
      let answer = try XCTUnwrap(replied, line)
      XCTAssertEqual((answer["error"] as? [String: Any])?["code"] as? Int, code, line)
      if let id = id as? Int { XCTAssertEqual(answer["id"] as? Int, id, line) }
      if let id = id as? String { XCTAssertEqual(answer["id"] as? String, id, line) }
      if id == nil { XCTAssertTrue(answer["id"] is NSNull, line) }
    }
    let silent = try await reply(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
    XCTAssertNil(silent)
    let ping = try await reply(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)
    XCTAssertNotNil(ping?["result"])
    XCTAssertEqual(bridge.calls, [])
  }

  func testLinesAreSplitAndOverlongOnesSkipped() throws {
    var ends: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&ends), 0)
    let input = "one\r\n\n" + String(repeating: "x", count: 40) + "\ntwo\nthree"
    XCTAssertTrue(DescriptorIO.writeAll(Data(input.utf8), to: ends[1]))
    close(ends[1])
    defer { close(ends[0]) }
    var reader = LineReader(descriptor: ends[0], cap: 16)
    var items: [LineReader.Item] = []
    while let item = reader.next() { items.append(item) }
    XCTAssertEqual(items, [.line(Data("one".utf8)), .tooLong, .line(Data("two".utf8)), .line(Data("three".utf8))])
  }

  private func toolText(_ result: [String: Any]) -> String? {
    ((result["content"] as? [[String: Any]])?.first)?["text"] as? String
  }
}

/// Records every operation and answers with `answer`.
final class RecordingBridge: BridgeCalling, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [BridgeOperation] = []
  private var stored: Result<BridgeResult, BridgeRefusal> = .failure(.notReachable)

  var calls: [BridgeOperation] { lock.withLock { recorded } }

  var answer: Result<BridgeResult, BridgeRefusal> {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }

  func call(_ operation: BridgeOperation) async -> Result<BridgeResult, BridgeRefusal> {
    lock.withLock {
      recorded.append(operation)
      return stored
    }
  }
}
