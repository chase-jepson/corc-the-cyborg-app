import Foundation

/// The five `commandos` tools as MCP describes them (plan §5): name, description, input schema — and
/// how a call's arguments become a `BridgeOperation` and its answer becomes the text the agent reads.
enum MCPTools {
  /// `tools/list` → `tools`.
  static var definitions: JSONValue {
    .array(BridgeTool.allCases.map(definition))
  }

  static func definition(_ tool: BridgeTool) -> JSONValue {
    .object([
      "name": .string(tool.rawValue),
      "description": .string(description(tool)),
      "inputSchema": schema(tool),
    ])
  }

  static func description(_ tool: BridgeTool) -> String {
    switch tool {
    case .listSessions:
      "List the other agent sessions in this project that you can message, with what each is doing."
    case .sendMessage:
      "Send a message to another agent session in this project. Corc types it into that session at its next pause; it never interrupts a turn. `to` is a session name from list_sessions or an agent id."
    case .readMessages:
      "Show the messages other agents sent you that you have not confirmed with ack_message yet."
    case .ackMessage:
      "Confirm that you handled a message, by the id shown with it."
    case .messageStatus:
      "Show the state of a message you sent: waiting, delivered, confirmed, not confirmed, failed or expired. `id` is the message id, or the request id a send that got no answer named."
    }
  }

  private static func schema(_ tool: BridgeTool) -> JSONValue {
    let properties: [String: JSONValue]
    switch tool {
    case .listSessions, .readMessages:
      properties = [:]
    case .sendMessage:
      properties = [
        "to": property("The recipient's session name or agent id."),
        "body": property("The message, at most 16 KB."),
      ]
    case .ackMessage, .messageStatus:
      properties = ["id": property(tool == .ackMessage ? "The message id." : "The message id, or the request id of your own send.")]
    }
    var fields: [String: JSONValue] = ["type": .string("object"), "properties": .object(properties)]
    if !properties.isEmpty { fields["required"] = .array(properties.keys.sorted().map(JSONValue.string)) }
    fields["additionalProperties"] = .bool(false)
    return .object(fields)
  }

  private static func property(_ description: String) -> JSONValue {
    .object(["type": .string("string"), "description": .string(description)])
  }

  /// A call's arguments as an operation, or the sentence that says what is wrong.
  static func operation(_ tool: BridgeTool, arguments: [String: JSONValue]) -> Result<BridgeOperation, ArgumentProblem> {
    func text(_ key: String, cap: Int) -> String? {
      guard let value = arguments[key]?.stringValue, !value.isEmpty, value.utf8.count <= cap else { return nil }
      return value
    }
    switch tool {
    case .listSessions: return .success(.listSessions)
    case .readMessages: return .success(.readMessages)
    case .sendMessage:
      guard let to = text("to", cap: BridgeWire.maximumAddressBytes) else {
        return .failure(ArgumentProblem("send_message needs `to`: a session name from list_sessions or an agent id."))
      }
      guard let body = arguments["body"]?.stringValue, !body.isEmpty else {
        return .failure(ArgumentProblem("send_message needs a `body`."))
      }
      guard body.utf8.count <= BridgeWire.maximumBodyBytes else {
        return .failure(ArgumentProblem("The message is over 16 KB. Shorten it or split it."))
      }
      return .success(.sendMessage(to: to, body: body))
    case .ackMessage, .messageStatus:
      guard let id = text("id", cap: BridgeWire.maximumMessageIDBytes) else {
        return .failure(ArgumentProblem("\(tool.rawValue) needs the message `id`."))
      }
      if tool == .ackMessage { return .success(.ackMessage(id: id)) }
      // A UUID is the request id a send that got no answer named; anything else is a message id.
      if let requestID = UUID(uuidString: id) { return .success(.sendStatus(requestID: requestID)) }
      return .success(.messageStatus(id: id))
    }
  }

  /// The text the agent reads for an answer.
  static func text(for result: BridgeResult) -> String {
    switch result {
    case .sessions(let caller, let others):
      guard !others.isEmpty else { return "You are \(caller). No other agent sessions are open in this project." }
      let lines = others.map { entry in
        let former = entry.formerNames.isEmpty ? "" : " (formerly \(entry.formerNames.joined(separator: ", ")))"
        return "- \(entry.name)\(former) — \(entry.provider), \(entry.status). Agent id \(entry.agentID)."
      }
      return (["You are \(caller). Other agent sessions in this project:"] + lines).joined(separator: "\n")
    case .sent(let receipt):
      return "Message \(receipt.id)\(peer(receipt, "to")): \(stateText(receipt)). Check it with message_status."
    case .messages(let messages):
      guard !messages.isEmpty else { return "You have no unconfirmed messages." }
      let formatter = ISO8601DateFormatter()
      return messages.map { message in
        "Message \(message.id) from \(message.from), sent \(formatter.string(from: message.sentAt)), \(stateWord(message.state)):\n\(message.body)"
      }.joined(separator: "\n\n")
    case .acknowledged(let receipt):
      return "Message \(receipt.id) is \(stateText(receipt))."
    case .status(let receipt):
      return "Message \(receipt.id)\(peer(receipt, "to")): \(stateText(receipt))."
    }
  }

  private static func peer(_ receipt: MessageReceipt, _ word: String) -> String {
    receipt.peer.map { " \(word) \($0)" } ?? ""
  }

  private static func stateText(_ receipt: MessageReceipt) -> String {
    stateWord(receipt.state) + (receipt.detail.map { " — \($0)" } ?? "")
  }

  static func stateWord(_ state: MessageState) -> String {
    switch state {
    case .waiting: "waiting"
    case .delivered: "delivered"
    case .confirmed: "confirmed"
    case .notConfirmed: "not confirmed"
    case .failed: "failed"
    case .expired: "expired"
    case .cancelled: "cancelled"
    }
  }
}

/// What is wrong with a tool call's arguments, as the sentence the agent reads.
struct ArgumentProblem: Error, Equatable {
  let sentence: String

  init(_ sentence: String) {
    self.sentence = sentence
  }
}
