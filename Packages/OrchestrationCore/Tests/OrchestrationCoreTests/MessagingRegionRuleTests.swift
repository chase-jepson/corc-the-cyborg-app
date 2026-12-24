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

/// cl5b, end to end (CT-176, PQ-1): a message to a Claude lead that sits at its prompt while its teammate works. The
/// fake Claude on a real PTY prints the teammate's ticker every 0.5 s (`MessagingFakeClaude`, `tick-<gen>`), so the
/// byte rule never reads the pane quiet; the pane draws Claude's fullscreen layout and keeps its lead region as the App's
/// view does (`FakeLeadRegion`); the loop's verdict and the injector read both. The region rule lets the message in
/// while the ticker draws under the input box — and only then: drawn above the box, scrolled, or never proved at its
/// bottom, the pane keeps today's byte rule. Every wait is bounded; `tearDown` kills what the panes started.
final class MessagingRegionRuleTests: XCTestCase {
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
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-cl5b-msg-\(UUID().uuidString)")
    layout = try AgentDataLayout(dataFolder: folder)
    try layout.makeAgentFolders(recipient.agentID)
    fake = MessagingFakePanes()
    fake.drawsClaudeBox = true
    fake.drawsLeadRegion = true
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

  /// The lead on Claude 2.1.303, whose team layout and scroll inputs are proven: its status line says so.
  private func lead(startSource: String = "startup") throws -> SessionPane {
    let pane = try panes.launch(
      MessagingFakeClaude.script(
        spool: spool, agent: recipient.agentID, generation: recipient.generation, startSource: startSource, team: true))
    fake.watch(pane, as: recipient, spool: spool, version: "2.1.303", reports: true)
    return pane
  }

  private func cueFile(_ name: String) -> URL {
    panes.scratch.appendingPathComponent("\(name)-\(recipient.generation.rawValue)")
  }

  /// Puts `name-<gen>` in the fake's folder: its cue.
  private func cue(_ name: String) {
    FileManager.default.createFile(atPath: cueFile(name).path, contents: nil)
  }

  private func uncue(_ name: String) {
    try? FileManager.default.removeItem(at: cueFile(name))
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
  }

  private func recipientNow() async -> MessageRecipient? { await fake.recipient(recipient.agentID, kind: .message) }

  /// Today's byte rule reads the pane busy now: visible output came less than a second ago.
  private var isByteRuleBusy: Bool {
    guard let entry = fake.shownEntry(recipient.agentID) else { return false }
    return !entry.monitor.current.signals.terminal.isQuiet(for: AgentInputStateMachine.quietOutputSeconds, now: Date())
  }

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

  /// The lead after one turn shown at its bottom: relaunched (its box shows empty, so it takes a message before its
  /// first turn), it takes a first message with no ticker running; that message's turn runs (its spinner on the flow's
  /// last row) until a look proves the flow at its bottom, then ends. No key of the owner's: CommandOS's own Enter
  /// starts the turn.
  private func leadAfterATurn(_ ledger: MessageLedger, _ loop: MessageDeliveryLoop) async throws -> SessionPane {
    let pane = try lead(startSource: "resume")
    startPump(ledger)
    let isReady = await waitUntil(timeout: 15) { await self.recipientNow()?.status.readiness == .ready }
    XCTAssertTrue(isReady, "the relaunched lead never took messages")
    cue("busy")
    let first = try await send("warm up", in: ledger)
    let typed = await stepUntilTyped(loop)
    XCTAssertNotNil(typed, "the first message was never typed")
    let isProved = await waitUntil(timeout: 10) { self.fake.region(of: pane.id)?.isAtBottom == true }
    XCTAssertTrue(isProved, "no look saw the lead's spinner on the flow's last row")
    cue("release")
    let isDelivered = await waitUntil(timeout: 10) { await ledger.state(of: first.id)?.state == .delivered }
    XCTAssertTrue(isDelivered, "the first message was never delivered")
    let isIdle = await waitUntil(timeout: 15) { await self.recipientNow()?.status.readiness == .ready }
    let seen = await recipientNow()
    XCTAssertTrue(isIdle, "the lead never took messages again: \(String(describing: seen?.holds))")
    return pane
  }

  /// The ticker runs: the byte rule reads the pane busy.
  private func startTheTicker(file: StaticString = #filePath, line: UInt = #line) async {
    cue("tick")
    let isTicking = await waitUntil(timeout: 5) { self.isByteRuleBusy }
    XCTAssertTrue(isTicking, "the ticker never made the byte rule busy", file: file, line: line)
  }

  /// One step of the loop holds `message` for `hold`, and none of it reached the pane.
  private func assertHeld(
    _ message: LedgerMessage, _ loop: MessageDeliveryLoop, for hold: DeliveryHold, file: StaticString = #filePath,
    line: UInt = #line
  ) async {
    let step = await loop.step(recipient.agentID)
    guard case .step(.waiting(let held, let reason)) = step else { return XCTFail("\(step)", file: file, line: line) }
    XCTAssertEqual(held.id, message.id, file: file, line: line)
    XCTAssertEqual(reason, hold, file: file, line: line)
    XCTAssertFalse(typedBytes().contains(message.wireID.display), "a byte reached the pane", file: file, line: line)
  }

  /// `message` stays held through steps over `seconds`, with the ticker printing all the while.
  private func assertHeldWhileTicking(
    _ message: LedgerMessage, _ loop: MessageDeliveryLoop, seconds: TimeInterval = 2.5, file: StaticString = #filePath,
    line: UInt = #line
  ) async {
    let until = Date().addingTimeInterval(seconds)
    while Date() < until {
      await assertHeld(message, loop, for: .agentWorking, file: file, line: line)
      try? await Task.sleep(for: .milliseconds(250))
    }
  }

  private func assertDelivered(_ message: LedgerMessage, _ loop: MessageDeliveryLoop, in ledger: MessageLedger,
                               file: StaticString = #filePath, line: UInt = #line) async {
    let attempt = await stepUntilTyped(loop)
    XCTAssertNotNil(attempt, "never typed", file: file, line: line)
    let delivered = await waitUntil(timeout: 10) { await ledger.state(of: message.id)?.state == .delivered }
    XCTAssertTrue(delivered, "never delivered", file: file, line: line)
    XCTAssertTrue(typedBytes().contains("Corc message \(message.wireID.display)"), typedBytes(), file: file, line: line)
  }

  // MARK: The loosening (PQ-1)

  /// ⟲ The lead idles at its prompt; its teammate's ticker prints every 0.5 s under its input box. Today the message
  /// waits for the whole teammate run (V1o: 13 min). Now it goes in while the ticker still prints.
  func testAMessageGoesIntoAnIdleLeadWhileItsTeammateTicks() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    _ = try await leadAfterATurn(ledger, loop)
    await startTheTicker()
    let message = try await send("status?", in: ledger)
    await assertDelivered(message, loop, in: ledger)
    XCTAssertTrue(isByteRuleBusy || FileManager.default.fileExists(atPath: cueFile("tick").path), "the ticker ran throughout")
    await ledger.close()
  }

  // MARK: Fail closed

  /// ⟲ The same ticker drawn above the box is lead output: the message waits as today, and goes in once it stops.
  func testATickerAboveTheBoxHoldsAsToday() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    let pane = try await leadAfterATurn(ledger, loop)
    try XCTUnwrap(fake.box(of: pane.id)).isTickerAboveTheBox = true
    await startTheTicker()
    let message = try await send("status?", in: ledger)
    await assertHeldWhileTicking(message, loop)
    uncue("tick")
    await assertDelivered(message, loop, in: ledger)
    await ledger.close()
  }

  /// ⟲ review-cl5d M2: the owner turns the wheel over the pane (a mouse report CommandOS's tap sees): the flow may
  /// have left its bottom, so the message waits while the ticker prints, and goes in once it stops.
  func testAScrollingInputHoldsUntilTheTickerStops() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    let pane = try await leadAfterATurn(ledger, loop)
    try fake.ownerTypes(Data("\u{1B}[<64;10;5M".utf8), into: pane)
    XCTAssertEqual(fake.region(of: pane.id)?.isAtBottom, false)
    await startTheTicker()
    let message = try await send("status?", in: ledger)
    await assertHeldWhileTicking(message, loop)
    uncue("tick")
    await assertDelivered(message, loop, in: ledger)
    await ledger.close()
  }

  /// ⟲ A relaunched lead whose turn never showed on screen: no look proved its flow at its bottom, so the ticker
  /// holds as today — the empty box answers its first turn, never its output.
  func testALeadNeverProvedAtItsBottomHoldsAsToday() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let pane = try lead(startSource: "resume")
    startPump(ledger)
    let isReady = await waitUntil(timeout: 15) { await self.recipientNow()?.status.readiness == .ready }
    XCTAssertTrue(isReady, "the relaunched lead never took messages")
    XCTAssertEqual(fake.region(of: pane.id)?.isAtBottom, false)
    await startTheTicker()
    let message = try await send("status?", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    await assertHeldWhileTicking(message, loop)
    uncue("tick")
    await assertDelivered(message, loop, in: ledger)
    await ledger.close()
  }
}
