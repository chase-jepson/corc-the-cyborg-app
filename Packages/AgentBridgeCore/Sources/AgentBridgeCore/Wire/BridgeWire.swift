import AgentStateCore
import Foundation

/// The bridge socket protocol (plan §3.9, S5 #1): one connection per call, one JSON request line from
/// the helper, one JSON response line from the app. Both carry a version; each side refuses another
/// version and anything over its size cap rather than guess.
///
/// ```text
/// → {"v":1,"agent":"<agent id>","gen":<n>,"request_id":"<uuid>","op":"send_message","args":{"to":"…","body":"…"}}
/// ← {"v":1,"ok":true,"result":{"kind":"sent","receipt":{…}}}
/// ← {"v":1,"ok":false,"error":{"code":"refused","message":"…"}}
/// ```
///
/// The `agent` and `gen` a request names are a claim; the server checks it against the socket peer's
/// process tree before anything else (A12). `request_id` is new per tool call; a transport retry of
/// the same call reuses it. JSON nested past `JSONDepth.maximum` is refused before any decode.
public enum BridgeWire {
  public static let version = 1
  /// A message body's cap (plan §5: 16 KB per message), in UTF-8 bytes.
  public static let maximumBodyBytes = 16 * 1024
  /// A recipient name or id, in UTF-8 bytes.
  public static let maximumAddressBytes = 256
  /// A message id, in UTF-8 bytes.
  public static let maximumMessageIDBytes = 64
  /// One request line, newline excluded. A 16 KB body escaped as JSON fits with room.
  public static let maximumRequestBytes = 128 * 1024
  /// One response line, newline excluded.
  public static let maximumResponseBytes = 2 * 1024 * 1024

  public enum DecodeError: Error, Equatable, Sendable {
    case tooLarge
    case notJSON
    case otherVersion(Int)
    /// Nested past `JSONDepth.maximum`: never decoded.
    case tooDeep
    case unknownOperation(String)
    /// A field is missing, of the wrong type, or over its cap.
    case badField(String)
  }

  // MARK: Requests

  /// The request line, newline included.
  public static func encodeRequest(_ request: BridgeRequest) -> Data {
    let line = RequestLine(
      v: version, agent: request.claimed.agentID.description, gen: request.claimed.generation.rawValue,
      requestID: request.requestID.uuidString.lowercased(), op: request.operation.name,
      args: RequestArguments(request.operation))
    return Self.line(line)
  }

  public static func decodeRequest(_ data: Data) throws(DecodeError) -> BridgeRequest {
    guard data.count <= maximumRequestBytes else { throw .tooLarge }
    guard !JSONDepth.exceeds(data) else { throw .tooDeep }
    guard let request = try? JSONDecoder().decode(RequestLine.self, from: data) else {
      if let other = try? JSONDecoder().decode(VersionOnly.self, from: data), other.v != version {
        throw .otherVersion(other.v)
      }
      throw .notJSON
    }
    guard request.v == version else { throw .otherVersion(request.v) }
    guard let id = AgentID(request.agent), let generation = Generation(rawValue: request.gen) else {
      throw .badField("agent")
    }
    guard let requestID = UUID(uuidString: request.requestID) else { throw .badField("request_id") }
    return BridgeRequest(
      claimed: AgentRef(agentID: id, generation: generation), operation: try operation(request.op, request.args),
      requestID: requestID)
  }

  private static func operation(_ name: String, _ args: RequestArguments?) throws(DecodeError) -> BridgeOperation {
    switch BridgeTool(rawValue: name) {
    case .listSessions: return .listSessions
    case .readMessages: return .readMessages
    case .sendMessage:
      let to = try field(args?.to, "to", cap: maximumAddressBytes)
      return .sendMessage(to: to, body: try field(args?.body, "body", cap: maximumBodyBytes))
    case .ackMessage: return .ackMessage(id: try field(args?.id, "id", cap: maximumMessageIDBytes))
    case .messageStatus:
      if let sendRequest = args?.sendRequestID {
        guard let requestID = UUID(uuidString: sendRequest) else { throw .badField("send_request_id") }
        return .sendStatus(requestID: requestID)
      }
      return .messageStatus(id: try field(args?.id, "id", cap: maximumMessageIDBytes))
    case nil: throw .unknownOperation(String(name.prefix(64)))
    }
  }

  /// A present, non-empty value within `cap` UTF-8 bytes.
  static func field(_ value: String?, _ name: String, cap: Int) throws(DecodeError) -> String {
    guard let value, !value.isEmpty, value.utf8.count <= cap else { throw .badField(name) }
    return value
  }

  // MARK: Responses

  /// The response line, newline included.
  public static func encodeResponse(_ response: Result<BridgeResult, BridgeRefusal>) -> Data {
    switch response {
    case .success(let result): line(ResponseLine(v: version, ok: true, result: ResultBody(result), error: nil))
    case .failure(let refusal): line(ResponseLine(v: version, ok: false, result: nil, error: refusal))
    }
  }

  public static func decodeResponse(_ data: Data) throws(DecodeError) -> Result<BridgeResult, BridgeRefusal> {
    guard data.count <= maximumResponseBytes else { throw .tooLarge }
    guard !JSONDepth.exceeds(data) else { throw .tooDeep }
    guard let response = try? decoder.decode(ResponseLine.self, from: data) else {
      if let other = try? JSONDecoder().decode(VersionOnly.self, from: data), other.v != version {
        throw .otherVersion(other.v)
      }
      throw .notJSON
    }
    guard response.v == version else { throw .otherVersion(response.v) }
    if response.ok, let body = response.result, let result = body.result { return .success(result) }
    if !response.ok, let refusal = response.error { return .failure(refusal) }
    throw .badField("result")
  }

  // MARK: Coding

  private static let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return decoder
  }()

  private static func line<T: Encodable>(_ value: T) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .secondsSince1970
    // Every value here is plain strings, numbers and dates: encoding can't fail.
    return ((try? encoder.encode(value)) ?? Data("{}".utf8)) + Data("\n".utf8)
  }
}

private struct VersionOnly: Decodable {
  let v: Int
}

private struct RequestLine: Codable {
  let v: Int
  let agent: String
  let gen: UInt64
  let requestID: String
  let op: String
  let args: RequestArguments?

  enum CodingKeys: String, CodingKey {
    case v, agent, gen, op, args
    case requestID = "request_id"
  }
}

private struct RequestArguments: Codable {
  var to: String?
  var body: String?
  var id: String?
  /// `message_status` by the request id of the caller's own send.
  var sendRequestID: String?

  enum CodingKeys: String, CodingKey {
    case to, body, id
    case sendRequestID = "send_request_id"
  }

  init?(_ operation: BridgeOperation) {
    switch operation {
    case .listSessions, .readMessages: return nil
    case .sendMessage(let to, let body): (self.to, self.body) = (to, body)
    case .ackMessage(let id), .messageStatus(let id): self.id = id
    case .sendStatus(let requestID): sendRequestID = requestID.uuidString.lowercased()
    }
  }
}

private struct ResponseLine: Codable {
  let v: Int
  let ok: Bool
  let result: ResultBody?
  let error: BridgeRefusal?
}

/// A `BridgeResult` as JSON: `kind` names the case.
private struct ResultBody: Codable {
  let kind: String
  var caller: String?
  var sessions: [SessionEntry]?
  var receipt: MessageReceipt?
  var messages: [InboxMessage]?

  init(_ result: BridgeResult) {
    switch result {
    case .sessions(let caller, let others): (kind, self.caller, sessions) = ("sessions", caller, others)
    case .sent(let receipt): (kind, self.receipt) = ("sent", receipt)
    case .messages(let messages): (kind, self.messages) = ("messages", messages)
    case .acknowledged(let receipt): (kind, self.receipt) = ("acknowledged", receipt)
    case .status(let receipt): (kind, self.receipt) = ("status", receipt)
    }
  }

  var result: BridgeResult? {
    switch kind {
    case "sessions": caller.map { .sessions(caller: $0, others: sessions ?? []) }
    case "sent": receipt.map { .sent($0) }
    case "messages": messages.map { .messages($0) }
    case "acknowledged": receipt.map { .acknowledged($0) }
    case "status": receipt.map { .status($0) }
    default: nil
    }
  }
}
