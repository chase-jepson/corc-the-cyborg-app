import AgentStateCore
import Foundation
import XCTest

@testable import AgentBridgeCore

/// The bridge socket's request and response lines (plan §3.9, S5 #1): versioned, size-capped.
final class BridgeWireTests: XCTestCase {
  static let operations: [BridgeOperation] = [
    .listSessions,
    .sendMessage(to: "claude·personal·opus 2", body: "line 1\nline \"2\" — ü 🚀"),
    .readMessages,
    .ackMessage(id: "7f3a91c2"),
    .messageStatus(id: "7f3a91c2"),
    .sendStatus(requestID: UUID(uuidString: "00000000-0000-4000-8000-0000000000f1")!),
  ]

  static let results: [BridgeResult] = [
    .sessions(caller: "claude·personal·opus 1", others: [
      SessionEntry(name: "codex·personal·sol 1", agentID: "00000000-0000-4000-8000-0000000000b2", provider: "codex",
                   status: "waiting for its first turn", formerNames: ["claude·personal·opus 3"]),
    ]),
    .sessions(caller: "x", others: []),
    .sent(MessageReceipt(id: "7f3a91c2", state: .waiting, peer: "claude·personal·opus 2", detail: "agent is working")),
    .messages([InboxMessage(id: "7f3a91c2", from: "a", sentAt: Date(timeIntervalSince1970: 1_791_416_668), state: .delivered, body: "hi")]),
    .acknowledged(MessageReceipt(id: "7f3a91c2", state: .confirmed)),
    .status(MessageReceipt(id: "7f3a91c2", state: .notConfirmed, peer: "b", detail: nil)),
  ]

  func testRequestsRoundTripAsOneLine() throws {
    for operation in Self.operations {
      let requestID = UUID()
      let line = BridgeWire.encodeRequest(BridgeRequest(claimed: TestAgents.aNext, operation: operation, requestID: requestID))
      XCTAssertEqual(line.last, 0x0A)
      XCTAssertNil(line.dropLast().firstIndex(of: 0x0A), "one line")
      let decoded = try BridgeWire.decodeRequest(line.dropLast())
      XCTAssertEqual(decoded.claimed, TestAgents.aNext)
      XCTAssertEqual(decoded.requestID, requestID)
      XCTAssertEqual(decoded.operation, operation)
    }
  }

  func testResponsesRoundTrip() throws {
    for result in Self.results {
      let line = BridgeWire.encodeResponse(.success(result))
      XCTAssertNil(line.dropLast().firstIndex(of: 0x0A), "one line")
      XCTAssertEqual(try BridgeWire.decodeResponse(line.dropLast()), .success(result))
    }
    let refusal = BridgeRefusal(.refused, "Reply chain too long — ask your owner")
    XCTAssertEqual(try BridgeWire.decodeResponse(BridgeWire.encodeResponse(.failure(refusal)).dropLast()), .failure(refusal))
  }

  /// ⟲ Another version is refused on both sides, never guessed at.
  func testAnotherVersionIsRefused() {
    let request = #"{"v":2,"agent":"00000000-0000-4000-8000-0000000000a1","gen":1,"op":"list_sessions"}"#
    XCTAssertThrowsError(try BridgeWire.decodeRequest(Data(request.utf8))) {
      XCTAssertEqual($0 as? BridgeWire.DecodeError, .otherVersion(2))
    }
    let oddShape = #"{"v":3,"something":"else"}"#
    XCTAssertThrowsError(try BridgeWire.decodeRequest(Data(oddShape.utf8))) {
      XCTAssertEqual($0 as? BridgeWire.DecodeError, .otherVersion(3))
    }
    XCTAssertThrowsError(try BridgeWire.decodeResponse(Data(#"{"v":2,"ok":true}"#.utf8))) {
      XCTAssertEqual($0 as? BridgeWire.DecodeError, .otherVersion(2))
    }
  }

  /// ⟲ Size caps: a body over 16 KB, an address over 256 bytes, an id over 64 bytes, a line over its
  /// cap — each refused.
  func testSizeCapsAreEnforced() throws {
    let body = String(repeating: "b", count: BridgeWire.maximumBodyBytes)
    XCTAssertNoThrow(try BridgeWire.decodeRequest(request(.sendMessage(to: "x", body: body))))
    let cases: [(BridgeOperation, String)] = [
      (.sendMessage(to: "x", body: body + "b"), "body"),
      (.sendMessage(to: String(repeating: "t", count: BridgeWire.maximumAddressBytes + 1), body: "b"), "to"),
      (.sendMessage(to: "x", body: ""), "body"),
      (.ackMessage(id: String(repeating: "1", count: BridgeWire.maximumMessageIDBytes + 1)), "id"),
      (.messageStatus(id: ""), "id"),
    ]
    for (operation, field) in cases {
      XCTAssertThrowsError(try BridgeWire.decodeRequest(request(operation)), field) {
        XCTAssertEqual($0 as? BridgeWire.DecodeError, .badField(field))
      }
    }
    let huge = Data(repeating: 0x20, count: BridgeWire.maximumRequestBytes + 1)
    XCTAssertThrowsError(try BridgeWire.decodeRequest(huge)) { XCTAssertEqual($0 as? BridgeWire.DecodeError, .tooLarge) }
    let hugeReply = Data(repeating: 0x20, count: BridgeWire.maximumResponseBytes + 1)
    XCTAssertThrowsError(try BridgeWire.decodeResponse(hugeReply)) { XCTAssertEqual($0 as? BridgeWire.DecodeError, .tooLarge) }
  }

  func testMalformedRequestsAreRefused() {
    let agent = #""agent":"00000000-0000-4000-8000-0000000000a1","gen":1"#
    let id = #""request_id":"00000000-0000-4000-8000-00000000c0de""#
    let cases: [(String, BridgeWire.DecodeError)] = [
      ("not json", .notJSON),
      (#"{"v":1,"agent":"nope","gen":1,\#(id),"op":"list_sessions"}"#, .badField("agent")),
      (#"{"v":1,"agent":"00000000-0000-4000-8000-0000000000a1","gen":0,\#(id),"op":"list_sessions"}"#, .badField("agent")),
      (#"{"v":1,\#(agent),"op":"list_sessions"}"#, .notJSON),
      (#"{"v":1,\#(agent),"request_id":"7","op":"list_sessions"}"#, .badField("request_id")),
      (#"{"v":1,\#(agent),\#(id),"op":"spawn_agent"}"#, .unknownOperation("spawn_agent")),
      (#"{"v":1,\#(agent),\#(id),"op":"send_message"}"#, .badField("to")),
      (#"{"v":1,\#(agent),\#(id),"op":"message_status","args":{"send_request_id":"7"}}"#, .badField("send_request_id")),
    ]
    for (line, expected) in cases {
      XCTAssertThrowsError(try BridgeWire.decodeRequest(Data(line.utf8)), line) {
        XCTAssertEqual($0 as? BridgeWire.DecodeError, expected, line)
      }
    }
  }

  /// ⟲ JSON nested past the cap is refused before any decode, on both sides.
  func testDeeplyNestedLinesAreRefusedUndecoded() {
    let deep = String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
    let request = #"{"v":1,"agent":"00000000-0000-4000-8000-0000000000a1","gen":1,"request_id":"00000000-0000-4000-8000-00000000c0de","op":"send_message","args":{"to":\#(deep),"body":"x"}}"#
    XCTAssertThrowsError(try BridgeWire.decodeRequest(Data(request.utf8))) {
      XCTAssertEqual($0 as? BridgeWire.DecodeError, .tooDeep)
    }
    XCTAssertThrowsError(try BridgeWire.decodeResponse(Data(#"{"v":1,"ok":true,"result":\#(deep)}"#.utf8))) {
      XCTAssertEqual($0 as? BridgeWire.DecodeError, .tooDeep)
    }
  }

  /// The five exact names the app pre-approves (A21): `mcp__commandos__<tool>`, no wildcard.
  func testTheFiveQualifiedToolNames() {
    XCTAssertEqual(BridgeTool.allCases.map(\.qualifiedName), [
      "mcp__commandos__list_sessions", "mcp__commandos__send_message", "mcp__commandos__read_messages",
      "mcp__commandos__ack_message", "mcp__commandos__message_status",
    ])
  }

  private func request(_ operation: BridgeOperation) -> Data {
    BridgeWire.encodeRequest(BridgeRequest(claimed: TestAgents.a, operation: operation, requestID: UUID())).dropLast()
  }
}
