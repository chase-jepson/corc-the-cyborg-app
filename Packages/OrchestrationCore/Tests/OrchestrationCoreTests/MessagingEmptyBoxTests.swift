import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import SessionPaneCore
import SessionRotation
import XCTest

@testable import OrchestrationCore

/// lane-rsafe, Chase's ruling of 2026-10-15 ("Yes, same rule"): a message from another agent goes into an idle
/// Claude pane on the same proof as the rotation's handoff request — a look at its empty input box. End to end:
/// the fake Claude on a real PTY (`MessagingFakeClaude`, here started as a Relaunch: `SessionStart` source
/// "resume"), its real monitor, the real ledger, the delivery loop through the arbiter, and AgentSignalsCore's
/// runner. The pane draws Claude's input box from what goes into it (`ClaudeBoxScreen`); the loop's verdict and
/// the injector look at it as the App does. The owner's keys go through the real classifier as the App's tap
/// takes them (`MessagingFakePanes.ownerTypes`). Every wait is bounded; `tearDown` kills what the panes started.
final class MessagingEmptyBoxTests: XCTestCase {
  private var panes: FakeCLIPanes!
  private var folder: URL!
  private var layout: AgentDataLayout!
  private var fake: MessagingFakePanes!
  private var pump: Task<Void, Never>?

  private let sender = MessagingFixtures.sender
  private let recipient = MessagingFixtures.recipient
  private var project: ProjectKey { ProjectKey(projectRoot: MessagingFixtures.projectRoot) }

  override func setUpWithError() throws {
    panes = try FakeCLIPanes()
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-rsafe-msg-\(UUID().uuidString)")
    layout = try AgentDataLayout(dataFolder: folder)
    try layout.makeAgentFolders(recipient.agentID)
    fake = MessagingFakePanes()
  }

  override func tearDown() {
    pump?.cancel()
    FileManager.default.createFile(atPath: panes.scratch.appendingPathComponent("stop").path, contents: nil)
    panes.close()
    try? FileManager.default.removeItem(at: folder)
    super.tearDown()
  }

  // MARK: Helpers

  private var spool: String { layout.signalsFile(recipient.agentID).path }

  /// A Relaunch of the recipient: its generation's own `SessionStart` is a resume, and nothing since.
  private func relaunch(drawsTheBox: Bool = true) throws -> SessionPane {
    fake.drawsClaudeBox = drawsTheBox
    let pane = try panes.launch(
      MessagingFakeClaude.script(spool: spool, agent: recipient.agentID, generation: recipient.generation, startSource: "resume"))
    fake.watch(pane, as: recipient, spool: spool)
    return pane
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
  }

  private func readiness() async -> DeliveryReadiness? {
    await fake.recipient(recipient.agentID, kind: .message)?.status.readiness
  }

  /// The App's signals timer: drains every monitor and feeds each recorded prompt to the ledger.
  private func startPump(_ ledger: MessageLedger) {
    pump?.cancel()
    let fake = fake!
    pump = Task {
      while !Task.isCancelled {
        await fake.pump(into: ledger)
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
  }

  private func send(_ body: String, in ledger: MessageLedger) async throws -> LedgerMessage {
    let directory = Directory(project: MessagingProject(ledger: ledger, book: MessagingFixtures.book()))
    let result = await MessagingBridgeHandler(directory: directory)
      .handle(BridgeCall(operation: .sendMessage(to: MessagingFixtures.recipientName, body: body), caller: sender, requestID: UUID()))
    guard case .success(.sent(let receipt)) = result else { throw XCTSkip("send failed: \(result)") }
    let messages = await ledger.snapshot.messages
    return try XCTUnwrap(messages.first { $0.wireID.display == receipt.id })
  }

  private func stepUntilTyped(_ loop: MessageDeliveryLoop) async -> MessageAttempt? {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      if case .step(.typed(let attempt)) = await loop.step(recipient.agentID) { return attempt }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return nil
  }

  private func typedBytes() -> String {
    let log = panes.scratch.appendingPathComponent("stdin-\(recipient.generation.rawValue).log")
    return (try? String(contentsOf: log, encoding: .utf8)) ?? ""
  }

  private actor Directory: MessagingCallDirectory {
    let open: MessagingProject
    init(project: MessagingProject) { open = project }
    func project(of caller: AgentRef) async -> MessagingProjectAccess { .open(open) }
    func stored(_ message: LedgerMessage) async {}
  }

  /// The message is typed into the pane and delivered on its own record.
  private func assertDelivered(_ body: String, in ledger: MessageLedger, file: StaticString = #filePath, line: UInt = #line)
    async throws
  {
    let message = try await send(body, in: ledger)
    let attempt = await stepUntilTyped(MessageDeliveryLoop(ledger: ledger, panes: fake))
    XCTAssertNotNil(attempt, "never typed", file: file, line: line)
    let delivered = await waitUntil(timeout: 10) { await ledger.state(of: message.id)?.state == .delivered }
    XCTAssertTrue(delivered, "never delivered", file: file, line: line)
    XCTAssertTrue(typedBytes().contains("Corc message \(message.wireID.display)"), typedBytes(), file: file, line: line)
  }

  // MARK: Goes in

  /// ⟲ A relaunched Claude pane idle at its empty prompt, before any prompt of the owner's, takes a message: typed,
  /// recorded, delivered. Before the ruling it waited for its first turn.
  func testAMessageGoesIntoARelaunchedClaudePaneAtItsEmptyPrompt() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    _ = try relaunch()
    startPump(ledger)
    let isReady = await waitUntil(timeout: 15) { await self.readiness() == .ready }
    let seen = await readiness()
    XCTAssertTrue(isReady, "the relaunched pane never took messages: \(String(describing: seen))")
    try await assertDelivered("please run the tests\nand report back", in: ledger)
    await ledger.close()
  }

  /// ⟲ The owner typed `x` and erased it with Backspace: once the box shows empty a second later, a message goes in.
  func testAMessageGoesInAfterTheOwnerErasedWhatTheyTyped() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let pane = try relaunch()
    startPump(ledger)
    try fake.ownerTypes(Data("x".utf8), into: pane)
    try fake.ownerTypes(Data([0x7F]), into: pane)
    let isReady = await waitUntil(timeout: 15) { await self.readiness() == .ready }
    let seen = await readiness()
    XCTAssertTrue(isReady, "the erased draft still holds: \(String(describing: seen))")
    try await assertDelivered("status?", in: ledger)
    XCTAssertTrue(typedBytes().hasPrefix("x\u{7F}"), typedBytes())
    await ledger.close()
  }

  // MARK: Holds

  /// After `x` and its Backspace, `key` — no text edit — holds a message until the owner's next prompt, though the
  /// box shows empty: nothing reaches the pane. The step comes 4 s after the keys, past a message's 3 s settle
  /// (`AgentInputStateMachine.messageBoxSettleSeconds`), so only the key holds it.
  private func assertAnOtherKeyHolds(_ key: String) async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let pane = try relaunch()
    startPump(ledger)
    for bytes in ["x", "\u{7F}", key] { try fake.ownerTypes(Data(bytes.utf8), into: pane) }
    let message = try await send("status?", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    XCTAssertLessThan(AgentInputStateMachine.messageBoxSettleSeconds, 4)
    try await Task.sleep(for: .seconds(4))
    let step = await loop.step(recipient.agentID)
    guard case .step(.waiting(let held, .userTyping)) = step else { return XCTFail("\(Array(key.utf8)): \(step)") }
    XCTAssertEqual(held.id, message.id)
    XCTAssertFalse(typedBytes().contains(message.wireID.display), "a byte reached the pane")
    await ledger.close()
  }

  /// ⟲ ← (picking an agent in Claude's list) after the erase holds the message.
  func testAMessageWaitsAfterAnArrow() async throws {
    try await assertAnOtherKeyHolds("\u{1B}[D")
  }

  /// ⟲ Tab after the erase holds the message.
  func testAMessageWaitsAfterATab() async throws {
    try await assertAnOtherKeyHolds("\t")
  }

  /// ⟲ Esc after the erase holds the message.
  func testAMessageWaitsAfterEsc() async throws {
    try await assertAnOtherKeyHolds("\u{1B}")
  }

  /// ⟲ A pane CommandOS can't see (no view: no box to look at) waits for its first turn, as before.
  func testWithNoLookAtTheBoxAMessageWaitsForTheFirstTurn() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    _ = try relaunch(drawsTheBox: false)
    startPump(ledger)
    let message = try await send("status?", in: ledger)
    try await Task.sleep(for: .milliseconds(2500))
    let step = await MessageDeliveryLoop(ledger: ledger, panes: fake).step(recipient.agentID)
    guard case .step(.waiting(let held, .waitingForFirstTurn)) = step else { return XCTFail("\(step)") }
    XCTAssertEqual(held.id, message.id)
    XCTAssertFalse(typedBytes().contains(message.wireID.display), "a byte reached the pane")
    await ledger.close()
  }

  /// ⟲ CX7 ("same rule"): a fresh Codex pane takes a message on a look at its empty box, so the loop's planner types; with no empty box
  /// it waits for its first turn. A Codex pane's look is empty only on a positive read of its idle main box (`CodexEmptyBoxTests`).
  func testAFreshCodexPaneTakesAMessageOnTheLookAtItsBox() {
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: Date().addingTimeInterval(-30), kind: .sessionStarted(.resume)))
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004h> ".utf8), at: Date().addingTimeInterval(-20))
    let look = ClaudeBoxLook(on: ClaudeBoxScreen().screen(), at: Date().addingTimeInterval(-0.1))
    XCTAssertEqual(look.box, .empty, "the drawn box reads empty")
    let verdict = codex.injectionVerdict(
      for: .message, now: Date(),
      context: VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: look, codexScreen: .mainConversation))
    XCTAssertEqual(verdict.holds, [])
    let status = MessageReadiness.status(agent: recipient, provider: .codex, verdict: verdict)
    XCTAssertTrue(status.hasFinishedFirstTurn)
    XCTAssertEqual(status.readiness, .ready)
    let notSeen = ClaudeBoxLook(box: .notSeen, at: Date().addingTimeInterval(-0.1))
    let held = codex.injectionVerdict(
      for: .message, now: Date(),
      context: VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: notSeen, codexScreen: .mainConversation))
    XCTAssertEqual(held.holds, [.firstTurnPending])
    let waiting = MessageReadiness.status(agent: recipient, provider: .codex, verdict: held)
    XCTAssertFalse(waiting.hasFinishedFirstTurn)
    XCTAssertEqual(waiting.readiness, .hold(.waitingForFirstTurn))
  }
}
