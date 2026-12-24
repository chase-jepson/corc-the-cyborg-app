import Foundation

/// The `commandos` MCP server's protocol core (plan §3.9, S5 #2): newline-delimited JSON-RPC 2.0 over
/// stdio, the handshake C0 recorded from Claude Code 2.1.293 — `server/discover` (answered "method
/// not found"; Claude falls back), `initialize`, `notifications/initialized`, `tools/list`,
/// `tools/call` — plus `ping`. Malformed or too deeply nested input gets a JSON-RPC error, never a
/// crash; a notification gets no answer. Tool calls go to Corc through `bridge`.
public struct MCPServer: Sendable {
  /// Newest first; an `initialize` asking for one of these gets it back, any other gets the newest.
  public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
  public static let jsonRPCVersion = "2.0"

  /// JSON-RPC error codes.
  enum ErrorCode {
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
  }

  public let bridge: any BridgeCalling
  public let serverVersion: String

  public init(bridge: any BridgeCalling, serverVersion: String = "1") {
    self.bridge = bridge
    self.serverVersion = serverVersion
  }

  /// The answer to one input line (newline excluded), newline included; nil when none is due.
  public func handle(line: Data) async -> Data? {
    // Nested past `JSONDepth.maximum`: never decoded (the decode recurses once per level).
    guard !JSONDepth.exceeds(line), let message = try? JSONDecoder().decode(JSONValue.self, from: line) else {
      return error(id: .null, ErrorCode.parseError, "Parse error")
    }
    guard let fields = message.objectValue else { return error(id: .null, ErrorCode.invalidRequest, "Invalid request") }
    let id = fields["id"]
    guard fields["jsonrpc"] == nil || fields["jsonrpc"] == .string(Self.jsonRPCVersion),
      let method = fields["method"]?.stringValue
    else {
      // A response from the client (it has no method) or a malformed request.
      return id.map { error(id: $0, ErrorCode.invalidRequest, "Invalid request") } ?? nil
    }
    guard let id else { return nil }
    let params = fields["params"]
    switch method {
    case "initialize": return result(id: id, initializeResult(params))
    case "ping": return result(id: id, .object([:]))
    case "tools/list": return result(id: id, .object(["tools": MCPTools.definitions]))
    case "tools/call": return await callTool(id: id, params: params)
    default: return error(id: id, ErrorCode.methodNotFound, "method not found")
    }
  }

  private func initializeResult(_ params: JSONValue?) -> JSONValue {
    let asked = params?["protocolVersion"]?.stringValue
    let version = asked.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
    return .object([
      "protocolVersion": .string(version),
      "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
      "serverInfo": .object(["name": .string(BridgeTool.serverName), "version": .string(serverVersion)]),
    ])
  }

  private func callTool(id: JSONValue, params: JSONValue?) async -> Data? {
    guard let name = params?["name"]?.stringValue, let tool = BridgeTool(rawValue: name) else {
      return error(id: id, ErrorCode.invalidParams, "Unknown tool")
    }
    let arguments: [String: JSONValue]
    switch params?["arguments"] {
    case nil, .null?: arguments = [:]
    case .object(let fields)?: arguments = fields
    default: return error(id: id, ErrorCode.invalidParams, "Tool arguments must be an object")
    }
    switch MCPTools.operation(tool, arguments: arguments) {
    case .failure(let problem): return result(id: id, toolResult(problem.sentence, isError: true))
    case .success(let operation):
      switch await bridge.call(operation) {
      case .success(let answer): return result(id: id, toolResult(MCPTools.text(for: answer), isError: false))
      case .failure(let refusal): return result(id: id, toolResult(refusal.message, isError: true))
      }
    }
  }

  private func toolResult(_ text: String, isError: Bool) -> JSONValue {
    .object([
      "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
      "isError": .bool(isError),
    ])
  }

  private func result(id: JSONValue, _ value: JSONValue) -> Data {
    encode(.object(["jsonrpc": .string(Self.jsonRPCVersion), "id": id, "result": value]))
  }

  private func error(id: JSONValue, _ code: Int, _ message: String) -> Data {
    encode(.object([
      "jsonrpc": .string(Self.jsonRPCVersion), "id": id,
      "error": .object(["code": .integer(Int64(code)), "message": .string(message)]),
    ]))
  }

  private func encode(_ value: JSONValue) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return ((try? encoder.encode(value)) ?? Data("{}".utf8)) + Data("\n".utf8)
  }
}
