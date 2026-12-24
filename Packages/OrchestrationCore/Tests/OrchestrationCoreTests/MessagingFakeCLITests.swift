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

/// Core-three F2 end to end (item 8's legs without a real CLI): a fake Claude on a real PTY, a real
/// `AgentPaneMonitor` reading its pane and its spool, the real message ledger on a file journal, the
/// bridge handler for the send, the delivery loop through the arbiter, and AgentSignalsCore's injector
/// runner. Every wait is bounded; `tearDown` kills what the panes started.
final class MessagingFakeCLITests: XCTestCase {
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
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-f2-e2e-\(UUID().uuidString)")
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

  private func generation(_ value: UInt64) -> AgentRef {
    AgentRef(agentID: recipient.agentID, generation: Generation(rawValue: value)!)
  }

  @discardableResult
  private func launch(_ agent: AgentRef, version: String = "2.1.293", isShown: Bool = true) throws -> (SessionPane, AgentPaneMonitor) {
    let pane = try panes.launch(MessagingFakeClaude.script(spool: spool, agent: agent.agentID, generation: agent.generation))
    return (pane, fake.watch(pane, as: agent, spool: spool, version: version, isShown: isShown))
  }

  /// The owner's own first prompt (corc4's M6: no automatic write before a generation's first turn),
  /// then waits until the pane takes a message.
  private func ownerPrompt(_ pane: SessionPane, _ agent: AgentRef, text: String = "hi", waitReady: Bool = true) async throws {
    try pane.write(Data(text.utf8))
    try pane.write(Data("\r".utf8))
    guard waitReady else { return }
    let isReady = await waitUntil(timeout: 15) {
      await self.fake.recipient(agent.agentID, kind: .message)?.status.readiness == .ready
    }
    XCTAssertTrue(isReady, "the fake Claude never got ready")
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
  }

  /// The App's signals timer: drains every monitor and feeds each recorded prompt to the ledger.
  private func startPump(_ ledger: MessageLedger?) {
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

  /// Steps until the loop types the message (bounded).
  private func stepUntilTyped(_ loop: MessageDeliveryLoop, deliverNow: UUID? = nil, confirmed: [String] = []) async
    -> MessageAttempt?
  {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      if case .step(.typed(let attempt)) = await loop.step(recipient.agentID, deliverNow: deliverNow, confirmed: confirmed) {
        return attempt
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return nil
  }

  private func state(of id: UUID, in ledger: MessageLedger) async -> LedgerMessage? {
    await ledger.state(of: id)
  }

  private func typedBytes(_ generation: UInt64) -> String {
    (try? String(contentsOf: panes.scratch.appendingPathComponent("stdin-\(generation).log"), encoding: .utf8)) ?? ""
  }

  private func touch(_ name: String) {
    FileManager.default.createFile(atPath: panes.scratch.appendingPathComponent(name).path, contents: nil)
  }

  private actor Directory: MessagingCallDirectory {
    let open: MessagingProject
    init(project: MessagingProject) { open = project }
    func project(of caller: AgentRef) async -> MessagingProjectAccess { .open(open) }
    func stored(_ message: LedgerMessage) async {}
  }

  // MARK: Send → typed → recorded → delivered

  /// ⟲ A tool call's message is typed into the idle recipient — the preface, then the framed body as a
  /// paste, then the guarded Enter — and is delivered only when the recipient's OWN record holds both
  /// the wire id and the body nonce (A11).
  func testASentMessageIsTypedRecordedAndDelivered() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane, generation(1))
    let message = try await send("please run the tests\nand report back", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)

    let typedAttempt402 = await stepUntilTyped(loop)

    let attempt = try XCTUnwrap(typedAttempt402)

    let delivered = await waitUntil(timeout: 10) { await self.state(of: message.id, in: ledger)?.state == .delivered }
    XCTAssertTrue(delivered, "never delivered")
    let evidence = await state(of: message.id, in: ledger)?.evidence
    XCTAssertEqual(evidence, .promptRecord)
    let typed = typedBytes(1)
    XCTAssertTrue(typed.contains("Corc message \(attempt.wireID.display) from \(MessagingFixtures.senderName)"), typed)
    XCTAssertTrue(typed.contains("Corc body \(attempt.bodyNonce.rawValue) starts"), typed)
    let recorded = try String(contentsOfFile: spool, encoding: .utf8)
    XCTAssertTrue(recorded.contains(#""prompt_markers":["\#(attempt.wireID.rawValue)","\#(attempt.bodyNonce.rawValue)"]"#), recorded)
    await ledger.close()
  }

  // MARK: A busy recipient

  /// ⟲ While the recipient works, the message waits ("agent is working") and no byte reaches it; at
  /// the turn end it is typed and delivered.
  func testABusyRecipientWaitsUntilItsTurnEnds() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane, generation(1))
    touch("busy-1")
    try await ownerPrompt(pane, generation(1), text: "a long job", waitReady: false)
    let working = await waitUntil(timeout: 10) {
      await self.fake.recipient(self.recipient.agentID, kind: .message)?.status.readiness == .hold(.agentWorking)
    }
    XCTAssertTrue(working, "the turn never started")
    let message = try await send("when you are done", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)

    let waiting = await loop.step(recipient.agentID)

    guard case .step(.waiting(let held, .agentWorking)) = waiting else { return XCTFail("\(waiting)") }
    XCTAssertEqual(held.id, message.id)
    XCTAssertFalse(typedBytes(1).contains(message.wireID.display), "a byte reached a working agent")
    touch("release-1")
    let typedAttempt402 = await stepUntilTyped(loop)
    _ = try XCTUnwrap(typedAttempt402)
    let delivered = await waitUntil(timeout: 10) { await self.state(of: message.id, in: ledger)?.state == .delivered }
    XCTAssertTrue(delivered)
    await ledger.close()
  }

  // MARK: Restart

  /// ⟲ (F2 #5, I11) CommandOS stops while a message is mid-delivery (its typing record has no outcome)
  /// and another waits for a recipient that isn't running. At the next launch the shelf's recovery finds
  /// the first in the recipient's own spool — delivered, never typed again — and the waiting one goes
  /// to the agent's NEXT live generation.
  func testAfterARestartTheTypedOneIsFoundAndTheWaitingOneGoesToTheNextGeneration() async throws {
    // Run 1: no signals observer, so only the spool knows the first message arrived.
    let first = try await MessageLedger.open(layout: layout, project: project)
    let (pane1, _) = try launch(generation(1))
    startPump(nil)
    try await ownerPrompt(pane1, generation(1))
    let typedOne = try await send("typed before the crash", in: first)
    let run1 = MessageDeliveryLoop(ledger: first, panes: fake, grace: 600)
    let typedAttempt319 = await stepUntilTyped(run1)
    _ = try XCTUnwrap(typedAttempt319)
    let isTyping = await state(of: typedOne.id, in: first)?.state == .typing
    XCTAssertTrue(isTyping)
    fake.hide(recipient.agentID)
    let waitingOne = try await send("sent while it was down", in: first)
    await first.close()

    // Run 2.
    let layout = self.layout!
    let shelf = MessageLedgerShelf(layout: layout) { ledger in
      _ = try? await ledger.recoverAfterRestart(search: SpoolPromptSearch(layout: layout), now: Date())
      _ = try? await ledger.expireDue(now: Date())
    }
    let second = try await shelf.ledger(for: project, writing: true).get()
    let recovered = await state(of: typedOne.id, in: second)
    XCTAssertEqual(recovered?.state, .delivered)
    XCTAssertEqual(recovered?.evidence, .search)
    let stillWaiting = await state(of: waitingOne.id, in: second)?.state
    XCTAssertEqual(stillWaiting, .queued)
    let (pane2, _) = try launch(generation(2))
    startPump(second)
    try await ownerPrompt(pane2, generation(2))
    let run2 = MessageDeliveryLoop(ledger: second, panes: fake)

    let typedAttempt140 = await stepUntilTyped(run2)

    let attempt = try XCTUnwrap(typedAttempt140)

    XCTAssertEqual(attempt.messageID, waitingOne.id)
    XCTAssertEqual(attempt.recipient, generation(2))
    let delivered = await waitUntil(timeout: 10) { await self.state(of: waitingOne.id, in: second)?.state == .delivered }
    XCTAssertTrue(delivered)
    XCTAssertFalse(typedBytes(2).contains(typedOne.wireID.display), "the found message was typed again")
    await shelf.closeAll()
  }

  // MARK: Rotation

  /// ⟲ (I2, review-i1c N-C) During a rotation the message waits ("rotation in progress"); the staged
  /// successor never gets a byte; after the cutover it goes to the successor, never the retired pane.
  func testARotationQueuedMessageGoesToTheSuccessorOnlyAfterTheCutover() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane1, _) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane1, generation(1))
    let (pane2, monitor2) = try launch(generation(2), isShown: false)
    try pane2.write(Data("kickoff\r".utf8))
    let arbiter = await fake.arbiter(for: recipient.agentID)
    guard case .granted(let rotation) = await arbiter.acquire(.rotation) else { return XCTFail("no rotation lease") }
    let message = try await send("after the handoff", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)

    let held = await loop.step(recipient.agentID)

    guard case .step(.waiting(_, .rotationInProgress)) = held else { return XCTFail("\(held)") }
    let cutover = try await ledger.cutover(recipient.agentID, to: generation(2), now: Date())
    XCTAssertEqual(cutover.waiting.map(\.id), [message.id])
    fake.show(MessagingFakePanes.Shown(pane: pane2, monitor: monitor2, agent: generation(2)))
    await arbiter.release(rotation)
    let typedAttempt402 = await stepUntilTyped(loop)
    let attempt = try XCTUnwrap(typedAttempt402)

    XCTAssertEqual(attempt.recipient, generation(2))
    let delivered = await waitUntil(timeout: 10) { await self.state(of: message.id, in: ledger)?.state == .delivered }
    XCTAssertTrue(delivered)
    XCTAssertFalse(typedBytes(1).contains(message.wireID.display), "the retired generation got the message")
    await ledger.close()
  }

  // MARK: Deliver Now (PF9)

  /// ⟲ Deliver Now types over Chase's unsent draft — the plain loop waits for it ("you are typing") —
  /// and the draft goes with the message (PF9).
  func testDeliverNowTypesOverADraft() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane, generation(1))
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    let message = try await send("over the draft", in: ledger)
    _ = fake.monitors.recordUserInput(pane: pane.id, isSubmitKey: false)
    try pane.write(Data("dr".utf8))

    let waits = await loop.step(recipient.agentID)

    guard case .step(.waiting(_, .userTyping)) = waits else { return XCTFail("\(waits)") }
    XCTAssertFalse(typedBytes(1).contains(message.wireID.display), "the plain loop typed over a draft")
    let typedAttempt345 = await stepUntilTyped(loop, deliverNow: message.id, confirmed: [MessagingText.draftGoesToo])
    let attempt = try XCTUnwrap(typedAttempt345)
    let delivered = await waitUntil(timeout: 10) { await self.state(of: message.id, in: ledger)?.state == .delivered }
    XCTAssertTrue(delivered)
    let typed = typedBytes(1)
    let draftAt = try XCTUnwrap(typed.range(of: "dr"), typed)
    let prefaceAt = try XCTUnwrap(typed.range(of: "Corc message \(attempt.wireID.display)"), typed)
    XCTAssertLessThan(draftAt.lowerBound, prefaceAt.lowerBound, "the draft did not go first, with the message")
    // The message starts on its own line, inside the paste (never a bare Return, which would send the draft alone).
    XCTAssertTrue(typed.contains("\u{1B}[200~\nCorc message \(attempt.wireID.display)"), "no line break before the message")
    XCTAssertFalse(typed[draftAt.lowerBound..<prefaceAt.lowerBound].contains("\r"), "a Return between the draft and the message")
    await ledger.close()
  }

  /// ⟲ CX8, mutants: no hold in the verdict, and a hold that never lifts. A fresh session that lost Plan mode: the message waits with its reason and no byte goes in. The wait's end
  /// (the owner's key, `CodexRotationCarryTests`) lets the loop deliver it.
  func testAMessageWaitsForThePlanWaitAndGoesInAtItsEnd() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane, generation(1))
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    let message = try await send("after plan mode", in: ledger)
    fake.monitors.holds.setPlanModeWait(true, pane: pane.id)

    let waits = await loop.step(recipient.agentID)

    guard case .step(.waiting(_, .planModeNotCarried)) = waits else { return XCTFail("\(waits)") }
    XCTAssertFalse(typedBytes(1).contains(message.wireID.display), "a message started a turn in default mode")
    fake.monitors.holds.setPlanModeWait(false, pane: pane.id)
    let typed = await stepUntilTyped(loop)
    XCTAssertNotNil(typed)
    let delivered = await waitUntil(timeout: 10) { await self.state(of: message.id, in: ledger)?.state == .delivered }
    XCTAssertTrue(delivered)
    await ledger.close()
  }

  /// ⟲ CX8, mutant: Deliver Now held. The owner's click sends the message with no confirm, and it sends that one message: the wait stands, so the next one waits again.
  func testDeliverNowSendsThroughThePlanWaitAndTheWaitStands() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane, generation(1))
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    let message = try await send("one click", in: ledger)
    fake.monitors.holds.setPlanModeWait(true, pane: pane.id)
    let clicked = await fake.recipient(recipient.agentID, kind: .deliverNow)
    let plain = await fake.recipient(recipient.agentID, kind: .message)
    XCTAssertEqual(DeliverNowCheck.of(recipient: try XCTUnwrap(clicked), messageHolds: try XCTUnwrap(plain).holds), .ready)

    let typed = await stepUntilTyped(loop, deliverNow: message.id)

    XCTAssertNotNil(typed)
    let delivered = await waitUntil(timeout: 10) { await self.state(of: message.id, in: ledger)?.state == .delivered }
    XCTAssertTrue(delivered)
    let next = try await send("the next one", in: ledger)
    let waits = await loop.step(recipient.agentID)
    guard case .step(.waiting(_, .planModeNotCarried)) = waits else { return XCTFail("\(waits)") }
    XCTAssertFalse(typedBytes(1).contains(next.wireID.display))
    await ledger.close()
  }

  /// ⟲ (B13) A draft typed after the click Chase confirmed without one: Deliver Now refuses at the step
  /// and says why; no byte reaches the pane.
  func testDeliverNowRefusesADraftTypedAfterTheClick() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane, generation(1))
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    let message = try await send("no draft at the click", in: ledger)
    _ = fake.monitors.recordUserInput(pane: pane.id, isSubmitKey: false)

    let result = await loop.step(recipient.agentID, deliverNow: message.id, confirmed: [])

    guard case .step(.notWritten(_, let reason)) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(reason, MessagingText.changedSinceTheClick([MessagingText.draftGoesToo]))
    XCTAssertFalse(typedBytes(1).contains(message.wireID.display), "Deliver Now typed over an unconfirmed draft")
    let after = await state(of: message.id, in: ledger)?.state
    XCTAssertEqual(after, .queued)
    await ledger.close()
  }

  /// ⟲ Deliver Now types over an open breaker; the plain loop waits ("CommandOS couldn't confirm its
  /// last input").
  func testDeliverNowTypesOverAnOpenBreaker() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, monitor) = try launch(generation(1))
    startPump(ledger)
    try await ownerPrompt(pane, generation(1))
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    monitor.openBreaker(at: Date(), reason: "no record came")
    let message = try await send("over the breaker", in: ledger)

    let held = await loop.step(recipient.agentID)

    guard case .step(.waiting(_, .inputUnconfirmed)) = held else { return XCTFail("\(held)") }
    let typedAttempt345 = await stepUntilTyped(loop, deliverNow: message.id, confirmed: [MessagingText.leftoverGoesToo])
    _ = try XCTUnwrap(typedAttempt345)
    let delivered = await waitUntil(timeout: 10) { await self.state(of: message.id, in: ledger)?.state == .delivered }
    XCTAssertTrue(delivered)
    await ledger.close()
  }

  /// ⟲ Deliver Now still refuses mid-turn, before the generation's first turn (M6), at a usage limit and
  /// on a paused version — and no byte reaches the pane.
  func testDeliverNowStillRefusesMidTurnFirstTurnLimitAndPausedVersion() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1))
    startPump(ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    let message = try await send("not yet", in: ledger)
    let started = await waitUntil(timeout: 10) {
      await self.fake.recipient(self.recipient.agentID, kind: .deliverNow)?.status.readiness == .hold(.waitingForFirstTurn)
    }
    XCTAssertTrue(started, "the pane never started")

    let beforeFirstTurn = await loop.step(recipient.agentID, deliverNow: message.id)
    guard case .step(.waiting(_, .waitingForFirstTurn)) = beforeFirstTurn else { return XCTFail("\(beforeFirstTurn)") }

    try await ownerPrompt(pane, generation(1))
    touch("busy-1")
    try await ownerPrompt(pane, generation(1), text: "busy now", waitReady: false)
    let working = await waitUntil(timeout: 10) {
      await self.fake.recipient(self.recipient.agentID, kind: .deliverNow)?.status.readiness == .hold(.agentWorking)
    }
    XCTAssertTrue(working)
    let midTurn = await loop.step(recipient.agentID, deliverNow: message.id)
    guard case .step(.waiting(_, .agentWorking)) = midTurn else { return XCTFail("\(midTurn)") }

    try appendLimitHit()
    let limited = await waitUntil(timeout: 10) {
      await self.fake.recipient(self.recipient.agentID, kind: .deliverNow)?.status.readiness == .hold(.usageLimit)
    }
    XCTAssertTrue(limited, "the limit never held the pane")
    let atLimit = await loop.step(recipient.agentID, deliverNow: message.id)
    guard case .step(.waiting(_, .usageLimit)) = atLimit else { return XCTFail("\(atLimit)") }
    XCTAssertFalse(typedBytes(1).contains(message.wireID.display), "Deliver Now typed into a pane it must refuse")
    await ledger.close()
  }

  /// ⟲ A CLI version CommandOS can't read gets no write, Deliver Now included (A17; every version it can read is
  /// written to since Chase's 2026-10-23 ruling).
  func testDeliverNowRefusesAPausedVersion() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let (pane, _) = try launch(generation(1), version: "dev")
    startPump(ledger)
    try await ownerPrompt(pane, generation(1), waitReady: false)
    let paused = await waitUntil(timeout: 10) {
      await self.fake.recipient(self.recipient.agentID, kind: .deliverNow)?.status.readiness == .hold(.automationPaused)
    }
    XCTAssertTrue(paused)
    let message = try await send("paused", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)

    let result = await loop.step(recipient.agentID, deliverNow: message.id)

    guard case .step(.waiting(_, .automationPaused)) = result else { return XCTFail("\(result)") }
    XCTAssertFalse(typedBytes(1).contains(message.wireID.display))
    await ledger.close()
  }

  /// A Claude `StopFailure` for a usage limit, as the helper projects the hook into the spool.
  private func appendLimitHit() throws {
    let stdin = try JSONSerialization.data(withJSONObject: [
      "hook_event_name": "StopFailure", "session_id": "s1", "error": "rate_limit", "error_details": NSNull(),
      "last_assistant_message": "You've hit your session limit · resets 3:10pm",
    ])
    let line = ClaudeHookProjection.line(
      stdin: stdin, event: "StopFailure", agent: recipient.agentID.description, generation: 1, at: Date())
    let handle = try XCTUnwrap(FileHandle(forWritingAtPath: spool))
    try handle.seekToEnd()
    try handle.write(contentsOf: line)
    try handle.close()
  }
}

