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

/// cl5a, end to end: a message to a Claude lead with a teammate. The fake Claude on a real PTY plays the lead as Claude
/// 2.1.302 does (`MessagingFakeClaude`, `team`): a transcript, a teammate's `TeammateIdle`, the idle notice's record and
/// its turn with no hook. The pane draws Claude's input box and its agent list (`ClaudeBoxScreen`); the loop's verdict
/// and the injector read them as the App does. Two holds: while the pane shows a teammate's conversation (PQ-3), and
/// while a teammate's report is due (review-cl5d M3). Every wait is bounded; `tearDown` kills what the panes started.
final class MessagingTeammateHoldTests: XCTestCase {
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
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-cl5a-msg-\(UUID().uuidString)")
    layout = try AgentDataLayout(dataFolder: folder)
    try layout.makeAgentFolders(recipient.agentID)
    fake = MessagingFakePanes()
    fake.drawsClaudeBox = true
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

  /// The lead, relaunched (its box shows empty, so a message may go in before its first turn), with a team.
  private func lead() throws -> SessionPane {
    let pane = try panes.launch(
      MessagingFakeClaude.script(
        spool: spool, agent: recipient.agentID, generation: recipient.generation, startSource: "resume", team: true))
    fake.watch(pane, as: recipient, spool: spool)
    return pane
  }

  /// Puts `name-<gen>` in the fake's folder: its cue.
  private func cue(_ name: String) {
    let file = panes.scratch.appendingPathComponent("\(name)-\(recipient.generation.rawValue)")
    FileManager.default.createFile(atPath: file.path, contents: nil)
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

  /// The lead idle at its empty box, taking messages.
  private func readyLead(_ ledger: MessageLedger) async throws -> SessionPane {
    let pane = try lead()
    startPump(ledger)
    let isReady = await waitUntil(timeout: 15) { await self.recipientNow()?.status.readiness == .ready }
    let seen = await recipientNow()
    XCTAssertTrue(isReady, "the lead never took messages: \(String(describing: seen?.holds))")
    return pane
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

  private func assertDelivered(_ message: LedgerMessage, _ loop: MessageDeliveryLoop, in ledger: MessageLedger,
                               file: StaticString = #filePath, line: UInt = #line) async {
    let attempt = await stepUntilTyped(loop)
    XCTAssertNotNil(attempt, "never typed", file: file, line: line)
    let delivered = await waitUntil(timeout: 10) { await ledger.state(of: message.id)?.state == .delivered }
    XCTAssertTrue(delivered, "never delivered", file: file, line: line)
    XCTAssertTrue(typedBytes().contains("Corc message \(message.wireID.display)"), typedBytes(), file: file, line: line)
  }

  // MARK: The teammate's view (PQ-3)

  /// ⟲ The owner opens the teammate's view (a click: no key CommandOS sees). A message waits — the box shows empty,
  /// the lead is idle, nothing else holds — and not one byte is typed. Back on the main conversation, it goes in.
  func testAMessageWaitsWhileThePaneShowsATeammatesView() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    let pane = try await readyLead(ledger)
    let box = try XCTUnwrap(fake.box(of: pane.id))
    box.show(.main)
    let onMain = await waitUntil(timeout: 5) { await self.recipientNow()?.status.readiness == .ready }
    XCTAssertTrue(onMain, "the main conversation with its agent list takes messages")
    box.show(.teammate)
    let message = try await send("status?", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    await assertHeld(message, loop, for: .other("Claude shows a teammate's conversation"))
    box.show(.main)
    await assertDelivered(message, loop, in: ledger)
    await ledger.close()
  }

  // MARK: A teammate's report (review-cl5d M3)

  /// ⟲ The teammate goes idle (`TeammateIdle`): Claude is about to start the idle notice's turn with no hook. A
  /// message waits from that line, through the notice turn — its record, its run — until that turn's `Stop` is
  /// confirmed; then it goes in.
  func testAMessageWaitsForATeammatesReportUntilItsTurnEnds() async throws {
    let ledger = try await MessageLedger.open(layout: layout, project: project)
    _ = try await readyLead(ledger)
    cue("idle")
    let isDue = await waitUntil(timeout: 10) { await self.recipientNow()?.holds.contains(.teammateReportDue) == true }
    XCTAssertTrue(isDue, "the TeammateIdle line never held")
    let message = try await send("status?", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: fake)
    await assertHeld(message, loop, for: .agentWorking)

    cue("notice-go")
    let isRunning = await waitUntil(timeout: 10) { self.fake.shownEntry(self.recipient.agentID)?.monitor.current.signals.machine.state == .working }
    XCTAssertTrue(isRunning, "the notice turn never showed")
    await assertHeld(message, loop, for: .agentWorking)

    cue("notice-done")
    await assertDelivered(message, loop, in: ledger)
    await ledger.close()
  }
}
