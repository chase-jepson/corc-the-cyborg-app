@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import SessionRotation
import XCTest

@testable import OrchestrationCore

/// Core-three F2 #2: one step of a recipient's delivery loop over a stub injector — what each outcome
/// leaves in the ledger, the arbiter, the write-ahead check. The fake-CLI tests drive the same loop
/// over a real PTY.
final class MessageDeliveryLoopTests: XCTestCase {
  private final class StubPanes: MessageDeliveryPanes, @unchecked Sendable {
    let arbiter = AgentAutomationArbiter(agent: MessagingFixtures.recipient.agentID)
    private let lock = NSLock()
    private var outcome: AutomationWriteOutcome
    private var shown: MessageRecipient?
    private var plainHolds: [InjectionHold]?
    private var beforeFirstByte: (@Sendable () async -> Void)?
    private(set) var bytesWritten = 0

    init(outcome: AutomationWriteOutcome, shown: Bool = true) {
      self.outcome = outcome
      self.shown = shown ? MessageRecipient(pane: UUID(), agent: MessagingFixtures.recipient, status: MessagingFixtures.ready) : nil
    }

    init(outcome: AutomationWriteOutcome, recipient: MessageRecipient) {
      self.outcome = outcome
      self.shown = recipient
    }

    func runBeforeFirstByte(_ work: @escaping @Sendable () async -> Void) { lock.withLock { beforeFirstByte = work } }

    func setPlainHolds(_ holds: [InjectionHold]) { lock.withLock { plainHolds = holds } }

    func recipient(_ agent: AgentID, kind: WriteKind) async -> MessageRecipient? {
      lock.withLock {
        guard let shown else { return nil }
        guard kind == .message, let plainHolds else { return shown }
        return MessageRecipient.shown(
          pane: shown.pane, agent: shown.agent, provider: .codex, holds: plainHolds,
          automationHold: nil, tools: nil)
      }
    }
    func arbiter(for agent: AgentID) async -> AgentAutomationArbiter { arbiter }

    func write(
      _ write: AutomationWrite, into pane: UUID, of agent: AgentRef, lease: AutomationLease,
      writeAhead: any AutomationWriteAhead
    ) async -> AutomationWriteOutcome {
      guard await arbiter.holds(lease) else { return .notWritten("not the holder") }
      if let work = lock.withLock({ beforeFirstByte }) { await work() }
      do {
        try await writeAhead.typing(write)
      } catch {
        return .notWritten(String(describing: error))
      }
      let outcome = lock.withLock {
        bytesWritten += 1
        return self.outcome
      }
      await writeAhead.finished(write, outcome: outcome)
      return outcome
    }
  }

  private func run(_ outcome: AutomationWriteOutcome, grace: TimeInterval = 600) async throws
    -> (MessageLedger, LedgerMessage, MessageStepResult, StubPanes)
  {
    let ledger = try await MessagingFixtures.ledger()
    let message = try await MessagingFixtures.send("hello", in: ledger)
    let panes = StubPanes(outcome: outcome)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: panes, grace: grace, sleep: { _ in })
    let result = await loop.step(MessagingFixtures.recipient.agentID)
    return (ledger, message, result, panes)
  }

  private func ownTextAfterCleanCodexTurn() -> [InjectionHold] {
    func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: at(2), kind: .turnStarted(turnID: "first")))
      .applying(AgentSignal(generation: 1, at: at(2.1), kind: .promptRecorded(markers: [])))
      .applying(AgentSignal(generation: 1, at: at(5), kind: .turnEnded(TurnEnd(turnID: "first"))))
      .notingWriteLeftInBox(.handoffRequest, at: at(20))
      .openingBreaker(at: at(21), reason: "Enter withheld")
      .applying(AgentSignal(generation: 1, at: at(30), kind: .turnStarted(turnID: "next")))
      .applying(AgentSignal(generation: 1, at: at(35), kind: .turnEnded(TurnEnd(turnID: "next"))))
    XCTAssertFalse(machine.isBreakerOpen)
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: at(1))
    let context = VerdictContext(writeGate: .allowed, terminal: terminal, codexScreen: .mainConversation)
    let holds = machine.injectionVerdict(for: .message, now: at(40), context: context).holds
    XCTAssertTrue(holds.contains(.ownWriteInBox(.handoffRequest)))
    return holds
  }

  /// The Agents sheet's click reads the plain verdict; Cancel leaves the queue and pane untouched.
  /// Accepting the existing line lets the manually permitted write reach the injector.
  func testDeliverNowClickWithOwnLeftoverCanBeCancelledOrAccepted() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let message = try await MessagingFixtures.send("hello", in: ledger)
    let panes = StubPanes(outcome: .recorded(at: Date()))
    panes.setPlainHolds(ownTextAfterCleanCodexTurn())
    let clickedRecipient = await panes.recipient(message.recipient, kind: .deliverNow)
    let plainRecipient = await panes.recipient(message.recipient, kind: .message)
    let clicked = try XCTUnwrap(clickedRecipient)
    let plain = try XCTUnwrap(plainRecipient)
    let check = DeliverNowCheck.of(recipient: clicked, messageHolds: plain.holds)
    XCTAssertEqual(check, .confirm([MessagingText.leftoverGoesToo]))
    // Cancel closes the UI confirmation without calling step.
    XCTAssertEqual(panes.bytesWritten, 0)
    let stateAfterCancel = await ledger.state(of: message.id)?.state
    XCTAssertEqual(stateAfterCancel, .queued)
    guard case .confirm(let lines) = check else { return XCTFail("no confirmation") }
    let loop = MessageDeliveryLoop(ledger: ledger, panes: panes, grace: 600, sleep: { _ in })
    let result = await loop.step(message.recipient, deliverNow: message.id, confirmed: lines)
    guard case .step(.typed) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(panes.bytesWritten, 1)
  }

  /// The manual prewrite read sees a box hold that appeared after the click and refuses every byte.
  func testDeliverNowRefusesOwnLeftoverThatAppearsAfterClick() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let message = try await MessagingFixtures.send("hello", in: ledger)
    let panes = StubPanes(outcome: .recorded(at: Date()))
    let clickedRecipient = await panes.recipient(message.recipient, kind: .deliverNow)
    let clicked = try XCTUnwrap(clickedRecipient)
    XCTAssertEqual(DeliverNowCheck.of(recipient: clicked, messageHolds: []), .ready)
    panes.setPlainHolds(ownTextAfterCleanCodexTurn())
    let loop = MessageDeliveryLoop(ledger: ledger, panes: panes, grace: 600, sleep: { _ in })
    let result = await loop.step(message.recipient, deliverNow: message.id, confirmed: [])
    guard case .step(.notWritten(_, let reason)) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(reason, MessagingText.changedSinceTheClick([MessagingText.leftoverGoesToo]))
    XCTAssertEqual(panes.bytesWritten, 0)
    let stateAfterRefusal = await ledger.state(of: message.id)?.state
    XCTAssertEqual(stateAfterRefusal, .queued)
  }

  /// ⟲ Chase, 2026-11-05: a message that goes because Corc let go of its doubt is known, so its row can say so. One that goes for any other reason isn't, nor one the owner's Deliver Now sent, nor one not typed. Mutants: all or none.
  func testAMessageThatWentAfterTheQuietIsKnown() async throws {
    func typed(isLetGo: Bool, deliverNow: Bool = false, outcome: AutomationWriteOutcome = .recorded(at: Date())) async throws -> (UUID, Set<UUID>) {
      let ledger = try await MessagingFixtures.ledger()
      let message = try await MessagingFixtures.send("hello", in: ledger)
      let recipient = MessageRecipient(
        pane: UUID(), agent: MessagingFixtures.recipient, status: MessagingFixtures.ready, isSubAgentDoubtLetGo: isLetGo)
      let loop = MessageDeliveryLoop(ledger: ledger, panes: StubPanes(outcome: outcome, recipient: recipient), grace: 600, sleep: { _ in })
      _ = await loop.step(MessagingFixtures.recipient.agentID, deliverNow: deliverNow ? message.id : nil)
      return (message.id, await loop.wentOnAfterQuiet)
    }
    let went = try await typed(isLetGo: true)
    XCTAssertEqual(went.1, [went.0])
    let plain = try await typed(isLetGo: false)
    XCTAssertEqual(plain.1, [])
    let clicked = try await typed(isLetGo: true, deliverNow: true)
    XCTAssertEqual(clicked.1, [], "Deliver Now doesn't change")
    let refused = try await typed(isLetGo: true, outcome: .notWritten("a key"))
    XCTAssertEqual(refused.1, [], "it never went")
    XCTAssertEqual(MessagingText.wentOnAfterQuiet, CodexSubAgentDoubt.wentOn)
  }

  /// ⟲ The Enter went in and no record came in the injector's window (its breaker opened): not
  /// confirmed, never delivered, never typed again on its own.
  func testAnEnterWithNoRecordIsNotConfirmed() async throws {
    let (ledger, message, result, _) = try await run(.uncertain("no record within 5 s", enterSent: true))

    guard case .step(.typed) = result else { return XCTFail("\(result)") }
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state, .uncertain)
    XCTAssertEqual(after?.uncertainReason, .notRecorded)
  }

  /// ⟲ The pastes went in and the Enter was withheld: not confirmed (`enterWithheld`).
  func testAWithheldEnterIsNotConfirmed() async throws {
    let (ledger, message, result, _) = try await run(.uncertain("no echo", enterSent: false))

    guard case .step(.enterWithheld) = result else { return XCTFail("\(result)") }
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.uncertainReason, .enterWithheld)
  }

  /// ⟲ lane-paste R3: the ledger keeps why the Enter was held back — the injector's sentence and its code.
  func testAWithheldEnterKeepsItsReasonInTheLedger() async throws {
    let sentence = "The pasted message body did not show on this session's screen."
    let (ledger, message, result, _) = try await run(.uncertain(sentence, enterSent: false))

    XCTAssertEqual(MessagingText.deliverNowProblem(result), sentence)
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.withheldEnter, WithheldEnter(code: "screenBodyMissing", detail: sentence))
    XCTAssertEqual(after?.reason, "Corc pasted it but didn't press Enter", "the row's words stay")
  }

  /// ⟲ lane-prec: a held paste the screen rule judged keeps its last look's facts in the ledger, beside the
  /// code and sentence; the row's words stay.
  func testAScreenHoldKeepsItsLookInTheLedger() async throws {
    let sentence = "The pasted line did not show on this session's screen."
    let look = ScreenLook(
      part: .whole, seen: .unseen(.caretInsideText),
      box: ScreenEcho.BoxFacts(
        topRuleRow: 30, bottomRuleRow: 37, rowCount: 6, caretRowLength: 40, isLine: false, hasLine: true, hasMarker: true,
        endsInPlaceholder: true, screenHasLine: true),
      before: .empty, cursorRow: 31, cursorColumn: 10, isCursorVisible: true, isAlternateScreen: true, isRedrawing: false,
      screenRows: 40, view: nil, viewBytesSinceWrite: nil, looks: 62, msSinceWrite: 3420, outputTextBytesSinceWrite: 310,
      outputReadsSinceWrite: 2, msSinceOutput: 3010)
    let (ledger, message, _, _) = try await run(.uncertain(sentence, enterSent: false, look: look))

    let after = await ledger.state(of: message.id)
    let why = try XCTUnwrap(after?.withheldEnter)
    XCTAssertEqual(why.code, "screenLineMissing")
    XCTAssertEqual(why.detail, sentence)
    XCTAssertEqual(why.look, MessageWrite.withheldLook(look))
    XCTAssertEqual(why.look?.words["unseen"], "caretInsideText")
    XCTAssertEqual(why.look?.numbers["looks"], 62)
    XCTAssertEqual(after?.reason, "Corc pasted it but didn't press Enter", "the row's words stay")
  }

  /// ⟲ (R3, I11) A hop that wrote nothing puts the message back in the queue — never delivered.
  func testNothingWrittenWaitsAgain() async throws {
    let (ledger, message, result, _) = try await run(.notWritten("The agent is working."))

    guard case .step(.notWritten) = result else { return XCTFail("\(result)") }
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state, .queued)
  }

  /// ⟲ The injector saw the prompt recorded, but no record reached the ledger in the grace window: not
  /// confirmed — "recorded" from the injector alone never makes a message delivered (A11).
  func testARecordThatNeverReachesTheLedgerIsNotConfirmed() async throws {
    let (ledger, message, result, _) = try await run(.recorded(at: Date()), grace: 0)

    guard case .step(.typed) = result else { return XCTFail("\(result)") }
    let unconfirmed = await waitUntil { await ledger.state(of: message.id)?.state == .uncertain }
    XCTAssertTrue(unconfirmed)
  }

  /// ⟲ A recorded write whose record reached the ledger stays delivered when the grace check runs.
  func testADeliveredMessageIsLeftAlone() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let message = try await MessagingFixtures.send("hello", in: ledger)
    let gate = Gate()
    let loop = MessageDeliveryLoop(ledger: ledger, panes: StubPanes(outcome: .recorded(at: Date())), grace: 0) { _ in
      await gate.wait()
    }
    guard case .step(.typed(let attempt)) = await loop.step(MessagingFixtures.recipient.agentID) else {
      return XCTFail("not typed")
    }
    try await ledger.record(
      RecordedPrompt(
        recipient: attempt.recipient, markers: [attempt.wireID.rawValue, attempt.bodyNonce.rawValue], origin: .other,
        recordedAt: Date().addingTimeInterval(1)))

    await gate.open()
    try await Task.sleep(for: .milliseconds(200))

    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state, .delivered)
  }

  /// ⟲ (I20) A rotation holding the agent's arbiter: the message waits "rotation in progress" — no typing
  /// record, no byte.
  func testARotationHoldingTheArbiterKeepsTheMessageWaiting() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let message = try await MessagingFixtures.send("hello", in: ledger)
    let panes = StubPanes(outcome: .recorded(at: Date()))
    guard case .granted = await panes.arbiter.acquire(.rotation) else { return XCTFail("no lease") }
    let loop = MessageDeliveryLoop(ledger: ledger, panes: panes, sleep: { _ in })

    let result = await loop.step(MessagingFixtures.recipient.agentID)

    guard case .step(.waiting(let waiting, .rotationInProgress)) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(waiting.id, message.id)
    let attempts = await ledger.state(of: message.id)?.attempts
    XCTAssertEqual(attempts, 0)
    XCTAssertEqual(panes.bytesWritten, 0)
  }

  /// ⟲ The lease goes back after the step, so the next step (or a rotation) can take the agent.
  func testTheLeaseIsReleasedAfterAStep() async throws {
    let (_, _, _, panes) = try await run(.notWritten("busy"))
    let current = await panes.arbiter.current
    XCTAssertNil(current)
  }

  /// ⟲ (I2) A cutover between the typing record and the first byte: the write-ahead refuses the byte,
  /// and the message goes back to the queue for the successor.
  func testACutoverBeforeTheFirstByteRequeuesTheMessage() async throws {
    let ledger = try await MessagingFixtures.ledger()
    let message = try await MessagingFixtures.send("hello", in: ledger)
    let panes = StubPanes(outcome: .recorded(at: Date()))
    let successor = AgentRef(agentID: MessagingFixtures.recipient.agentID, generation: try Generation.first.next())
    panes.runBeforeFirstByte { _ = try? await ledger.cutover(successor.agentID, to: successor, now: Date()) }
    let loop = MessageDeliveryLoop(ledger: ledger, panes: panes, sleep: { _ in })

    let result = await loop.step(MessagingFixtures.recipient.agentID)

    guard case .step(.notWritten) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(panes.bytesWritten, 0)
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state, .queued)
  }

  /// No shown pane runs the recipient (relaunching, or a staged successor only): it waits "the session
  /// isn't running".
  func testNoShownPaneWaitsAsNotRunning() async throws {
    let ledger = try await MessagingFixtures.ledger()
    try await MessagingFixtures.send("hello", in: ledger)
    let loop = MessageDeliveryLoop(ledger: ledger, panes: StubPanes(outcome: .recorded(at: Date()), shown: false))

    let result = await loop.step(MessagingFixtures.recipient.agentID)

    guard case .step(.waiting(_, .notRunning)) = result else { return XCTFail("\(result)") }
  }

  /// ⟲ (review-cx S3) A Codex pane launched without CommandOS's message tools (B11: its config has a
  /// `commandos` server, or couldn't be checked) gets nothing typed — not a message, not Deliver Now — and
  /// the hover says why. A Claude pane whose tools are only not pre-approved still gets its messages.
  func testACodexPaneWithoutMessageToolsGetsNothingTyped() async throws {
    for check in [UserServerCheck.defined, .unchecked] {
      let ledger = try await MessagingFixtures.ledger()
      let message = try await MessagingFixtures.send("hello", in: ledger)
      let recipient = MessageRecipient.shown(
        pane: UUID(), agent: MessagingFixtures.recipient, provider: .codex, holds: [], automationHold: nil,
        tools: .codexWithoutTools(check))
      let panes = StubPanes(outcome: .recorded(at: Date()), recipient: recipient)
      let loop = MessageDeliveryLoop(ledger: ledger, panes: panes, grace: 600, sleep: { _ in })

      let plain = await loop.step(MessagingFixtures.recipient.agentID)
      let now = await loop.step(MessagingFixtures.recipient.agentID, deliverNow: message.id)

      for result in [plain, now] {
        guard case .step(.waiting(_, .other(let reason))) = result else { return XCTFail("\(check): \(result)") }
        XCTAssertEqual(reason, MessagingText.noMessageToolsHold(.codexWithoutTools(check)))
      }
      XCTAssertEqual(panes.bytesWritten, 0, "typed into a Codex pane without its tools")
      let after = await ledger.state(of: message.id)?.state
      XCTAssertEqual(after, .queued)
    }
    let claude = MessageRecipient.shown(
      pane: UUID(), agent: MessagingFixtures.recipient, provider: .claude, holds: [], automationHold: nil,
      tools: .notPreApproved(.defined))
    XCTAssertEqual(claude.status.readiness, .ready)
  }

  /// ⟲ (review-cx D1) A session launched while Messages was off, or a Codex session Codex's background
  /// server runs, has no `commandos` server: nothing is typed — not a message, not Deliver Now — and the
  /// hover says why.
  func testASessionThatStartedWithoutToolsGetsNothingTyped() async throws {
    let cases: [(Provider, LaunchWithoutTools)] = [(.claude, .messagesOff), (.codex, .messagesOff), (.codex, .codexDaemon)]
    for (provider, reason) in cases {
      let ledger = try await MessagingFixtures.ledger()
      let message = try await MessagingFixtures.send("hello", in: ledger)
      let recipient = MessageRecipient.shown(
        pane: UUID(), agent: MessagingFixtures.recipient, provider: provider, holds: [], automationHold: nil,
        tools: .startedWithoutTools(reason))
      let panes = StubPanes(outcome: .recorded(at: Date()), recipient: recipient)
      let loop = MessageDeliveryLoop(ledger: ledger, panes: panes, grace: 600, sleep: { _ in })

      let plain = await loop.step(MessagingFixtures.recipient.agentID)
      let now = await loop.step(MessagingFixtures.recipient.agentID, deliverNow: message.id)

      for result in [plain, now] {
        guard case .step(.waiting(_, .other(let why))) = result else { return XCTFail("\(provider) \(reason): \(result)") }
        XCTAssertEqual(why, MessagingText.noMessageToolsHold(.startedWithoutTools(reason)))
      }
      XCTAssertEqual(panes.bytesWritten, 0, "typed into a session without its tools")
      let after = await ledger.state(of: message.id)?.state
      XCTAssertEqual(after, .queued)
    }
  }

  private func waitUntil(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<100 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
  }

  private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
      guard !isOpen else { return }
      await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
      isOpen = true
      waiters.forEach { $0.resume() }
      waiters = []
    }
  }
}
