import AgentBridgeCore
import AgentStateCore
import Foundation
import SessionMessaging
import XCTest

@testable import OrchestrationCore

/// Core-three F2 #1: the five tools over the message ledger, for the caller the bridge proved (A12).
final class MessagingBridgeHandlerTests: XCTestCase {
  /// A journal whose next append first runs `hook`: a write that lands on the stream just before it, so
  /// that append loses the CAS (review-f2 N2).
  private actor DeliveryFirstJournal: EventJournal {
    let inner = InMemoryEventJournal()
    private var hook: (@Sendable () async throws -> Void)?
    private(set) var hasFired = false

    func beforeNextAppend(_ hook: @escaping @Sendable () async throws -> Void) { self.hook = hook }

    func append(stream: JournalStream, expectedRevision: UInt64, commandID: UUID, events: [Data]) async throws
      -> ClosedRange<UInt64>
    {
      if let hook {
        self.hook = nil
        hasFired = true
        try await hook()
      }
      return try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
    }

    func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
      try await inner.read(stream: stream, after: revision)
    }

    func head(of stream: JournalStream) async throws -> UInt64 {
      try await inner.head(of: stream)
    }
  }

  private actor Directory: MessagingCallDirectory {
    var access: MessagingProjectAccess
    private(set) var stored: [UUID] = []

    init(_ access: MessagingProjectAccess) {
      self.access = access
    }

    func project(of caller: AgentRef) async -> MessagingProjectAccess { access }
    func stored(_ message: LedgerMessage) async { stored.append(message.id) }
  }

  private func handler(_ ledger: MessageLedger, holds: [AgentID: DeliveryHold] = [:]) -> (MessagingBridgeHandler, Directory) {
    let project = MessagingProject(
      ledger: ledger, book: MessagingFixtures.book(),
      statuses: [MessagingFixtures.recipient.agentID: "at its prompt"], holds: holds)
    let directory = Directory(.open(project))
    return (MessagingBridgeHandler(directory: directory), directory)
  }

  private func call(_ operation: BridgeOperation, from caller: AgentRef = MessagingFixtures.sender, id: UUID = UUID()) -> BridgeCall {
    BridgeCall(operation: operation, caller: caller, requestID: id)
  }

  /// ⟲ A send is stored waiting, answered with its wire id, the recipient's name and why it waits, and
  /// the recipient's loop is nudged.
  func testASendIsStoredWaitingAndTheLoopIsNudged() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let (handler, directory) = handler(ledger, holds: [MessagingFixtures.recipient.agentID: .agentWorking])

    let result = await handler.handle(call(.sendMessage(to: MessagingFixtures.recipientName, body: "run the tests")))

    guard case .success(.sent(let receipt)) = result else { return XCTFail("\(result)") }
    let messages = await ledger.snapshot.messages
    let stored = try XCTUnwrap(messages.first)
    XCTAssertEqual(receipt, MessageReceipt(id: stored.wireID.display, state: .waiting, peer: MessagingFixtures.recipientName, detail: "agent is working"))
    XCTAssertEqual(stored.state, .queued)
    let nudged = await directory.stored
    XCTAssertEqual(nudged, [stored.id])
  }

  /// ⟲ CT-176: the sending agent reads why its message waits in the recipient's terms: "this session" would be its own.
  func testASendToAScrolledUpLeadNamesTheRecipientsSession() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let (handler, _) = handler(ledger, holds: [MessagingFixtures.recipient.agentID: .leadScrolledUp])

    let result = await handler.handle(call(.sendMessage(to: MessagingFixtures.recipientName, body: "run the tests")))

    guard case .success(.sent(let receipt)) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(receipt.detail, "the recipient's session was scrolled up; the message goes in after its next turn")
  }

  /// ⟲ The helper's resend carries the call's request id: the same call twice is ONE message (§16).
  func testAResentCallIsOneMessage() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let (handler, _) = handler(ledger)
    let id = UUID()
    let send = BridgeOperation.sendMessage(to: MessagingFixtures.recipientName, body: "once")

    let first = await handler.handle(call(send, id: id))
    let again = await handler.handle(call(send, id: id))

    XCTAssertEqual(first, again)
    let count = await ledger.snapshot.messages.count
    XCTAssertEqual(count, 1)
    guard case .success(.status(let byRequest)) = await handler.handle(call(.sendStatus(requestID: id))) else {
      return XCTFail("status by request id")
    }
    guard case .success(.sent(let sent)) = first else { return XCTFail("\(first)") }
    XCTAssertEqual(byRequest.id, sent.id)
  }

  /// ⟲ Off answers say why, in the bridge's own codes: the setting or a second CommandOS (messages_off),
  /// a caller CommandOS doesn't run (unknown_caller). Nothing is stored.
  func testOffAndUnknownCallersAreRefused() async throws {
    let off = MessagingBridgeHandler(directory: Directory(.off(MessagingText.settingOff)))
    let refused = await off.handle(call(.sendMessage(to: MessagingFixtures.recipientName, body: "hi")))
    XCTAssertEqual(refused, .failure(BridgeRefusal(.messagesOff, MessagingText.settingOff)))

    let unknown = MessagingBridgeHandler(directory: Directory(.unknownCaller))
    let unknownResult = await unknown.handle(call(.listSessions))
    XCTAssertEqual(unknownResult, .failure(.unknownCaller))
  }

  /// ⟲ (Review Focus 5, F2 #7) In a second CommandOS the project's ledger is read-only: a send is refused
  /// "Another copy of Corc is running — messages are off here." and stores nothing.
  func testASecondCommandOSRefusesSendsAsMessagesOff() async throws {
    let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-f2-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let layout = try AgentDataLayout(dataFolder: folder)
    let key = ProjectKey(projectRoot: MessagingFixtures.projectRoot)
    let first = try await MessageLedger.open(layout: layout, project: key)
    let second = try await MessageLedger.open(layout: layout, project: key)
    let isReadOnly = await second.isReadOnly
    XCTAssertTrue(isReadOnly)

    let (handler, _) = handler(second)
    let result = await handler.handle(call(.sendMessage(to: MessagingFixtures.recipientName, body: "hi")))

    XCTAssertEqual(result, .failure(BridgeRefusal(.messagesOff, MessagingText.readOnly)))
    let stored = await first.snapshot.messages.count
    XCTAssertEqual(stored, 0)
    await first.close()
  }

  /// ⟲ The recipient reads what it got and has not confirmed, confirms it, and either side asks its state.
  func testReadAckAndStatus() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let (handler, _) = handler(ledger)
    let message = try await MessagingFixtures.send("the body", in: ledger)
    let attempt = try await MessagingFixtures.attempt(in: ledger)
    try await ledger.beginTyping(attempt, activeGeneration: attempt.recipient.generation, now: Date())
    try await ledger.record(
      RecordedPrompt(
        recipient: attempt.recipient, markers: [attempt.wireID.rawValue, attempt.bodyNonce.rawValue], origin: .other,
        recordedAt: Date().addingTimeInterval(1)))

    let read = await handler.handle(call(.readMessages, from: MessagingFixtures.recipient))
    guard case .success(.messages(let inbox)) = read else { return XCTFail("\(read)") }
    XCTAssertEqual(inbox.map(\.body), ["the body"])
    XCTAssertEqual(inbox.map(\.from), [MessagingFixtures.senderName])
    XCTAssertEqual(inbox.map(\.state), [.delivered])

    let ack = await handler.handle(call(.ackMessage(id: message.wireID.display + "."), from: MessagingFixtures.recipient))
    guard case .success(.acknowledged(let confirmed)) = ack else { return XCTFail("\(ack)") }
    XCTAssertEqual(confirmed.state, .confirmed)
    XCTAssertEqual(confirmed.peer, MessagingFixtures.senderName)

    let status = await handler.handle(call(.messageStatus(id: message.wireID.display)))
    guard case .success(.status(let seen)) = status else { return XCTFail("\(status)") }
    XCTAssertEqual(seen.state, .confirmed)
    XCTAssertEqual(seen.peer, MessagingFixtures.recipientName)
  }

  /// ⟲ The ledger's refusals reach the agent in its words: no sends to oneself (A13).
  func testASendToOneselfIsRefusedInPlainWords() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let (handler, directory) = handler(ledger)

    let result = await handler.handle(call(.sendMessage(to: MessagingFixtures.senderName, body: "me")))

    XCTAssertEqual(result, .failure(BridgeRefusal(.refused, "You can't send a message to yourself.")))
    let nudged = await directory.stored
    XCTAssertEqual(nudged, [])
  }

  /// Types the oldest waiting message into the recipient and records `markers` for it.
  private static func type(in ledger: MessageLedger, bodyArrives: Bool, at: Date) async throws -> UUID {
    let attempt = try await MessagingFixtures.attempt(in: ledger, nonce: .fresh())
    try await ledger.beginTyping(attempt, activeGeneration: attempt.recipient.generation, now: at)
    let markers = bodyArrives ? [attempt.wireID.rawValue, attempt.bodyNonce.rawValue] : [attempt.wireID.rawValue]
    try await ledger.record(
      RecordedPrompt(recipient: attempt.recipient, markers: markers, origin: .other, recordedAt: at.addingTimeInterval(1)))
    return attempt.messageID
  }

  /// ⟲ (B1) read_messages shows the NEWEST page, newest first: 25 unacknowledged messages never pin
  /// the newest ones off the page.
  func testReadMessagesShowsTheNewestPageNewestFirst() async throws {
    let ledger = try await MessagingFixtures.ledger(limits: true)
    var ids: [UUID] = []
    for index in 0..<25 {
      let at = Date().addingTimeInterval(Double(index) * 2)
      try await MessagingFixtures.send("message \(index)", in: ledger, at: at)
      ids.append(try await Self.type(in: ledger, bodyArrives: true, at: at))
    }
    let (handler, _) = handler(ledger)

    let read = await handler.handle(call(.readMessages, from: MessagingFixtures.recipient))

    guard case .success(.messages(let inbox)) = read else { return XCTFail("\(read)") }
    XCTAssertEqual(inbox.count, 20)
    XCTAssertEqual(inbox.first?.body, "message 24")
    XCTAssertEqual(inbox.last?.body, "message 5")
  }

  /// ⟲ (review-f2 N2) read_messages reads the ledger ONCE: a delivery that lands while the read runs —
  /// here it wins the CAS against the read's own write, so the read is planned again — still shows,
  /// newest first. A page anchored on an earlier read would push it off.
  func testADeliveryDuringTheReadStillShowsNewestFirst() async throws {
    let journal = DeliveryFirstJournal()
    let ledger = try await MessagingFixtures.ledger(limits: true, journal: journal)
    let start = Date()
    for index in 0..<20 {
      let at = start.addingTimeInterval(Double(index) * 2)
      try await MessagingFixtures.send("message \(index)", in: ledger, at: at)
      // The newest one's body was lost: reading it is a write (it turns delivered).
      _ = try await Self.type(in: ledger, bodyArrives: index < 19, at: at)
    }
    let outsider = try await MessageLedger.load(
      project: ProjectKey(projectRoot: MessagingFixtures.projectRoot), journal: journal.inner, limits: ledger.limits)
    await journal.beforeNextAppend {
      try await outsider.refresh()
      let at = start.addingTimeInterval(60)
      try await MessagingFixtures.send("delivered during the read", in: outsider, at: at)
      _ = try await Self.type(in: outsider, bodyArrives: true, at: at)
    }
    let (handler, _) = handler(ledger)

    let read = await handler.handle(call(.readMessages, from: MessagingFixtures.recipient))

    guard case .success(.messages(let inbox)) = read else { return XCTFail("\(read)") }
    let hasFired = await journal.hasFired
    XCTAssertTrue(hasFired, "no delivery landed during the read")
    XCTAssertEqual(inbox.count, 20)
    XCTAssertEqual(inbox.first?.body, "delivered during the read")
    XCTAssertEqual(inbox.dropFirst().first?.body, "message 19")
    XCTAssertEqual(inbox.dropFirst().first?.state, .delivered)
    XCTAssertEqual(inbox.last?.body, "message 1")
  }

  /// ⟲ (B2) A staged successor's read (a generation the book doesn't show) changes nothing: a message
  /// whose body never arrived stays not confirmed. The active generation's read makes it delivered.
  func testOnlyTheActiveGenerationsReadChangesState() async throws {
    let ledger = try await MessagingFixtures.ledger()
    try await MessagingFixtures.send("the body was lost", in: ledger)
    let id = try await Self.type(in: ledger, bodyArrives: false, at: Date())
    let (handler, _) = handler(ledger)
    let staged = AgentRef(agentID: MessagingFixtures.recipient.agentID, generation: try Generation.first.next())

    let stagedRead = await handler.handle(call(.readMessages, from: staged))

    guard case .success(.messages(let seen)) = stagedRead else { return XCTFail("\(stagedRead)") }
    XCTAssertEqual(seen.map(\.state), [.notConfirmed])
    let afterStaged = await ledger.state(of: id)?.state
    XCTAssertEqual(afterStaged, .uncertain)
    _ = await handler.handle(call(.readMessages, from: MessagingFixtures.recipient))
    let afterActive = await ledger.state(of: id)?.state
    XCTAssertEqual(afterActive, .delivered)
  }

  /// list_sessions names the caller and every OTHER agent of its project, with what each is doing.
  func testListSessionsNamesTheOthers() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let (handler, _) = handler(ledger)

    let result = await handler.handle(call(.listSessions))

    XCTAssertEqual(
      result,
      .success(.sessions(caller: MessagingFixtures.senderName, others: [
        SessionEntry(
          name: MessagingFixtures.recipientName, agentID: MessagingFixtures.recipient.agentID.description,
          provider: "claude", status: "at its prompt"),
      ])))
  }
}
