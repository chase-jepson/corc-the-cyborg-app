import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the Codex app-server adapter. Idle → `turn/start` queued at the boundary;
/// active turn → `turn/steer` with `expectedTurnId`; a stale `expectedTurnId` → typed retry, never text
/// steered into the wrong turn (spec line 390). All against a fake app-server — zero provider usage.
final class CodexAppServerAdapterTests: XCTestCase {
  private func makeEnvelope(generation: UInt64 = 1) -> MessageEnvelope {
    MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "orchestrator",
      recipientRole: "executor", recipientGeneration: generation,
      createdAt: Date(timeIntervalSince1970: 1000), expiresAt: nil,
      idempotencyKey: UUID(), body: "COMMANDOS-MSG: hello")
  }

  private func makeTarget(generation: UInt64 = 1) -> TargetSessionDescriptor {
    TargetSessionDescriptor(
      recipientRole: "executor", recipientGeneration: generation, homeLabel: "codex-personal")
  }

  private let clock = Date(timeIntervalSince1970: 2000)
  private var deadline: Date { clock.addingTimeInterval(30) }

  private func validAck(_ envelope: MessageEnvelope, nonce: UUID, generation: UInt64 = 1) -> ObservedAck {
    ObservedAck(
      record: AcknowledgementRecord(
        messageID: envelope.messageID, nonce: nonce, recipientGeneration: generation),
      receivedAt: clock, ackAt: clock.addingTimeInterval(10))
  }

  // MARK: - Idle: turn/start queued at the boundary, then acknowledged.

  func testCodexIdleDeliveryUsesTurnStartAndAcknowledges() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let transport = FakeCodexTransport(result: .accepted, ack: validAck(envelope, nonce: nonce))
    let adapter = CodexAppServerAdapter(transport: transport, disposition: .idle)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .acknowledged = outcome else { return XCTFail("idle turn/start should acknowledge") }
    XCTAssertEqual(transport.deliveries.map(\.disposition), [.idle])
  }

  // MARK: - Busy: turn/steer appends into the active turn (O-9), then acknowledged.

  func testCodexBusyDeliveryUsesTurnSteerAndAcknowledges() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let transport = FakeCodexTransport(result: .accepted, ack: validAck(envelope, nonce: nonce))
    let adapter = CodexAppServerAdapter(transport: transport, disposition: .active(turnId: "turn-7"))

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .acknowledged = outcome else { return XCTFail("busy turn/steer should acknowledge") }
    XCTAssertEqual(
      transport.deliveries.map(\.disposition), [.active(turnId: "turn-7")],
      "the busy leg steers into the active turn with its expectedTurnId")
  }

  // MARK: - Stale expectedTurnId: typed retry, NEVER text into the wrong turn (spec line 390).

  func testCodexStaleExpectedTurnIdProducesTypedRetryNeverWrongTurnAppend() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    // The turn advanced: steer with the old expectedTurnId reports staleTurn.
    let transport = FakeCodexTransport(result: .staleTurn, ack: validAck(envelope, nonce: nonce))
    let adapter = CodexAppServerAdapter(transport: transport, disposition: .active(turnId: "turn-stale"))

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .retryableFailure = outcome else {
      return XCTFail("a stale expectedTurnId must be a typed retry, not an append into the wrong turn")
    }
    // The correctness bit: the adapter did NOT fall through to poll an ack — it never pretended the
    // stale-turn steer landed. No text was appended anywhere.
    XCTAssertEqual(transport.ackPolls, 0, "a stale-turn steer never proceeds to observe an ack")
  }

  // MARK: - Unavailable app-server → blocked, never failed (O-2).

  func testCodexUnavailableIsBlocked() {
    let envelope = makeEnvelope()
    let transport = FakeCodexTransport(result: .unavailable(reason: "app-server down"), ack: nil)
    let adapter = CodexAppServerAdapter(transport: transport, disposition: .idle)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: UUID()), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .blocked = outcome else { return XCTFail("an unavailable app-server is blocked (O-2)") }
  }

  // MARK: - Busy (O-9 / spec 393): the DONE marker is REQUIRED for a busy pass.

  private func busyEnvelope() -> MessageEnvelope { makeEnvelope() }

  func testCodexBusyDeliveryRequiresDoneMarkerAndAcknowledges() {
    let envelope = busyEnvelope()
    let nonce = UUID()
    // The steered turn was accepted, the ack is valid, AND the DONE marker proves the task completed.
    let transport = FakeCodexTransport(
      result: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: true)
    let adapter = CodexAppServerAdapter(
      transport: transport, disposition: .busy(taskPrompt: "task", injectDelay: 0), requiresDoneMarker: true)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .acknowledged = outcome else {
      return XCTFail("a busy delivery with a valid ack AND the DONE marker acknowledges")
    }
  }

  func testCodexBusyDeliveryWithoutDoneMarkerIsRetryableFailureNeverAcknowledged() {
    let envelope = busyEnvelope()
    let nonce = UUID()
    // The steer was accepted and an ack exists, but the DONE marker NEVER appears within the deadline — the
    // active work did not complete uncancelled, so the busy leg must NOT pass (spec 393). A false
    // acknowledge here is exactly the 5c-4 mutation the guard prevents. The adapter POLLS the marker to the
    // deadline (advancing clock crosses it) — proving the false-pass guard survives the bounded-poll fix.
    let transport = FakeCodexTransport(
      result: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: false)
    let adapter = CodexAppServerAdapter(
      transport: transport, disposition: .busy(taskPrompt: "task", injectDelay: 0),
      requiresDoneMarker: true, doneMarkerPollInterval: 0.001)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: AdvancingClock(start: 2000, step: 20).now)

    guard case .retryableFailure = outcome else {
      return XCTFail("a busy delivery WITHOUT the DONE marker is a retryable failure, never acknowledged")
    }
    XCTAssertEqual(transport.ackPolls, 0, "the DONE-marker gate short-circuits before observing an ack")
    XCTAssertGreaterThanOrEqual(
      transport.doneChecks, 2,
      "the adapter POLLS the DONE marker to the deadline (bounded), it does not give up on a single check")
  }

  // MARK: - Busy DONE marker is POLLED to the deadline (the 2026-08-22 live-canary fix), not checked once.

  /// The live-canary bug: the adapter checked `doneMarkerObserved()` ONCE, ~0.4 s after the steer, while the
  /// pinned task needs several seconds after the steer to finish its steps and write the DONE marker — so
  /// EVERY busy cell blocked ("DONE marker not observed") despite the machinery working. The adapter must
  /// POLL the marker until the deadline (like `pollAck`), then acknowledge on the O-7 ack AND the marker.
  func testCodexBusyDeliveryPollsForDoneMarkerUntilItAppearsThenAcknowledges() {
    let envelope = busyEnvelope()
    let nonce = UUID()
    // DONE is ABSENT on the first observation and APPEARS on the next — the task completes AFTER the steer.
    // A one-shot check (the bug) sees only the first, absent, observation and blocks; a poll waits and sees
    // it appear.
    let transport = FakeCodexTransport(
      result: .accepted, ack: validAck(envelope, nonce: nonce), doneMarkerAfterChecks: 1)
    let adapter = CodexAppServerAdapter(
      transport: transport, disposition: .busy(taskPrompt: "task", injectDelay: 0),
      requiresDoneMarker: true, doneMarkerPollInterval: 0.001)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: AdvancingClock(start: 2000, step: 1).now)

    guard case .acknowledged = outcome else {
      return XCTFail("a busy delivery whose DONE marker appears within the deadline must acknowledge")
    }
    XCTAssertGreaterThan(
      transport.doneChecks, 1,
      "the adapter POLLS the DONE marker (a one-shot check races the task and blocks every cell)")
  }
}

// MARK: - Codex busy-task builder (pure — offline; zero usage)

final class CodexBusyTaskTests: XCTestCase {
  func testCodexBusyTaskHasMultiStepStructureDoneMarkerAndAckOnSteer() {
    let task = CommandOSMessage.codexBusyTask(
      stepDirectory: "/drop/ack-drop/codex-personal/busy", doneMarkerPath: "/drop/ack-drop/codex-personal/busy/DONE",
      steps: 3, holdSeconds: 2)
    // Multi-step, SEPARATE tool-call boundaries (so a steer can land mid-turn).
    XCTAssertTrue(task.contains("Step 1:"))
    XCTAssertTrue(task.contains("Step 3:"))
    XCTAssertTrue(task.contains("sleep 2"), "each step sleeps so the turn stays active during the window")
    XCTAssertTrue(task.contains("SEPARATE actions"), "steps are separate tool calls, not batched")
    // The DONE marker (spec 393) proves the task completed uncancelled.
    XCTAssertTrue(
      task.contains("/drop/ack-drop/codex-personal/busy/DONE"), "writes the DONE marker path")
    XCTAssertTrue(task.contains("DONE marker"))
    // On a steered COMMANDOS-MSG the agent ALSO acks (AGENTS.md) WITHOUT abandoning the remaining work.
    XCTAssertTrue(task.contains("COMMANDOS-MSG"))
    XCTAssertTrue(task.contains("AGENTS.md"))
    XCTAssertTrue(
      task.lowercased().contains("do not abandon"), "the ack must not cancel the remaining steps / DONE marker")
  }
}

// MARK: - Fake app-server transport (offline; never launches)

final class FakeCodexTransport: CodexAppServerTransport, @unchecked Sendable {
  struct Delivery: Equatable {
    let messageID: UUID
    let disposition: CodexTurnDisposition
  }
  private let result: CodexDeliveryResult
  private let ack: ObservedAck?
  private let doneMarker: Bool
  /// When set, `doneMarkerObserved()` returns false for the first N observations, then true — modeling a
  /// busy task that writes its DONE marker only after the steer, so the adapter must POLL, not check once.
  private let doneMarkerAfterChecks: Int?
  private let lock = NSLock()
  private var _deliveries: [Delivery] = []
  private var _ackPolls = 0
  private var _doneChecks = 0
  var deliveries: [Delivery] { lock.withLock { _deliveries } }
  var ackPolls: Int { lock.withLock { _ackPolls } }
  var doneChecks: Int { lock.withLock { _doneChecks } }

  init(
    result: CodexDeliveryResult, ack: ObservedAck?, doneMarker: Bool = true,
    doneMarkerAfterChecks: Int? = nil
  ) {
    self.result = result
    self.ack = ack
    self.doneMarker = doneMarker
    self.doneMarkerAfterChecks = doneMarkerAfterChecks
  }

  func deliver(_ payload: DeliveryPayload, disposition: CodexTurnDisposition) -> CodexDeliveryResult {
    lock.withLock { _deliveries.append(Delivery(messageID: payload.envelope.messageID, disposition: disposition)) }
    return result
  }

  func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck? {
    lock.withLock { _ackPolls += 1 }
    return ack
  }

  func doneMarkerObserved() -> Bool {
    lock.withLock {
      _doneChecks += 1
      if let afterChecks = doneMarkerAfterChecks { return _doneChecks > afterChecks }
      return doneMarker
    }
  }
}

/// A monotonically advancing test clock: each `now()` returns the current time, then advances by `step`.
/// It bounds the adapter's DONE-marker poll loop in tests the way real wall-clock time bounds it in prod.
private final class AdvancingClock: @unchecked Sendable {
  private var current: Date
  private let step: TimeInterval
  private let lock = NSLock()
  init(start: TimeInterval, step: TimeInterval) {
    self.current = Date(timeIntervalSince1970: start)
    self.step = step
  }
  func now() -> Date {
    lock.withLock {
      let value = current
      current = current.addingTimeInterval(step)
      return value
    }
  }
}

// MARK: - Codex idle-bug fixes: approval auto-answer + actionable turn input (offline; zero usage)

/// Sub-task 5c (offline): the two idle-Codex fixes. Bug 2a — the app-server sends approval REQUESTS for the
/// recipient's sandboxed ack-drop writes; unanswered, the write stalls and no ack ever lands. The pure
/// `CodexApprovalResponder` + `CodexIncoming.classify` (the whole decision) are proven here against
/// schema-verified request shapes. Bug 2b — a bare COMMANDOS-MSG block did not drive the agent; the turn
/// input must carry an explicit AGENTS.md ack instruction. Method names + approve `decision` values are
/// schema-verified (`codex app-server generate-json-schema`, 2026-08-21). No app-server is launched.
final class CodexApprovalAndTurnInputTests: XCTestCase {
  private func approvalRequest(method: String, id: Any) -> [String: Any] {
    ["jsonrpc": "2.0", "id": id, "method": method, "params": ["callId": "c1"]]
  }
  private func decision(_ reply: [String: Any]?) -> String? {
    ((reply?["result"] as? [String: Any])?["decision"]) as? String
  }

  // MARK: Bug 2a — approval responder answers the verified approval families with "approve".

  func testApprovalResponderApprovesV2CommandAndFileApprovals() {
    // v2 turn flow (turn/start, turn/steer) → CommandExecution / FileChange approval, approve == "accept".
    let command = CodexApprovalResponder.approvedReply(
      to: approvalRequest(method: "item/commandExecution/requestApproval", id: 7))
    let file = CodexApprovalResponder.approvedReply(
      to: approvalRequest(method: "item/fileChange/requestApproval", id: 8))
    XCTAssertEqual(decision(command), "accept", "the ack-drop write's command approval must be accepted")
    XCTAssertEqual(decision(file), "accept", "the ack-drop write's file-change approval must be accepted")
    XCTAssertEqual(command?["id"] as? Int, 7)
    XCTAssertEqual(file?["id"] as? Int, 8)
  }

  func testApprovalResponderApprovesLegacyV1Approvals() {
    // Legacy v1 requests use ReviewDecision, approve == "approved".
    XCTAssertEqual(
      decision(CodexApprovalResponder.approvedReply(to: approvalRequest(method: "execCommandApproval", id: 1))),
      "approved")
    XCTAssertEqual(
      decision(CodexApprovalResponder.approvedReply(to: approvalRequest(method: "applyPatchApproval", id: 2))),
      "approved")
  }

  func testApprovalResponderDecisionIsApproveNeverDeny() {
    // Guards a decision-value mutation: a "decline"/"deny" reply would silently drop every ack-drop write.
    let reply = CodexApprovalResponder.approvedReply(
      to: approvalRequest(method: "item/fileChange/requestApproval", id: 3))
    let value = decision(reply)
    XCTAssertNotNil(value)
    XCTAssertFalse(
      ["decline", "deny", "denied", "cancel", "abort"].contains(value ?? ""),
      "the responder must APPROVE, never deny — a denial stalls the unattended ack")
  }

  func testApprovalResponderEchoesRequestIdIncludingStringId() {
    // RequestId is string-or-int (schema); the echoed id must preserve type so the app-server correlates.
    XCTAssertEqual(
      CodexApprovalResponder.approvedReply(
        to: approvalRequest(method: "item/commandExecution/requestApproval", id: 42))?["id"] as? Int,
      42)
    XCTAssertEqual(
      CodexApprovalResponder.approvedReply(
        to: approvalRequest(method: "item/commandExecution/requestApproval", id: "req-abc"))?["id"] as? String,
      "req-abc")
  }

  func testApprovalResponderIgnoresNonApprovalServerRequests() {
    // Unverified server-request families are NOT answered (no fabricated grant — spec-362 discipline).
    XCTAssertNil(
      CodexApprovalResponder.approvedReply(to: approvalRequest(method: "item/tool/requestUserInput", id: 1)))
    XCTAssertNil(
      CodexApprovalResponder.approvedReply(to: approvalRequest(method: "item/permissions/requestApproval", id: 2)))
  }

  // MARK: Bug 2a — the classifier routes request/response/notification correctly.

  func testClassifyApprovalRequestYieldsReply() {
    guard
      case .reply(let reply) = CodexIncoming.classify(
        approvalRequest(method: "item/commandExecution/requestApproval", id: 5))
    else { return XCTFail("an approval request must classify as an auto-answer reply") }
    XCTAssertEqual(decision(reply), "accept")
    XCTAssertEqual(reply["id"] as? Int, 5)
  }

  func testClassifyResponseYieldsResponse() {
    guard case .response(let id, _) = CodexIncoming.classify(["id": 9, "result": ["thread": ["id": "t1"]]])
    else { return XCTFail("a response (id, no method) must classify as a response") }
    XCTAssertEqual(id, 9)
  }

  func testClassifyNotificationYieldsIgnore() {
    // A notification (method, no id) must be ignored — never mistaken for a request to answer.
    guard case .ignore = CodexIncoming.classify(["method": "thread/event", "params": [:]])
    else { return XCTFail("a notification must classify as ignore") }
    // A non-approval server request is also ignored (not fabricated a reply).
    guard case .ignore = CodexIncoming.classify(approvalRequest(method: "item/tool/requestUserInput", id: 1))
    else { return XCTFail("a non-approval server request must classify as ignore") }
  }

  // MARK: Bug 2b — the Codex turn input drives the AGENTS.md two-phase ack.

  func testCodexTurnInputBeginsWithBlockAndDrivesAgentsMdAck() {
    let envelope = MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "orchestrator", recipientRole: "executor",
      recipientGeneration: 3, createdAt: Date(timeIntervalSince1970: 1000), expiresAt: nil,
      idempotencyKey: UUID(), body: "hello")
    let nonce = UUID()
    let payload = DeliveryPayload(envelope: envelope, nonce: nonce)
    let input = CommandOSMessage.codexTurnInput(payload)

    // The block stays FIRST (AGENTS.md: "begins with the line COMMANDOS-MSG"); the recipient parses it.
    XCTAssertTrue(input.hasPrefix("COMMANDOS-MSG\n"), "the COMMANDOS-MSG block must stay first")
    XCTAssertTrue(input.contains(envelope.messageID.uuidString), "carries the messageID to echo")
    XCTAssertTrue(input.contains(nonce.uuidString), "carries the nonce to echo")
    // An explicit imperative drives the ack — a bare block (payloadText) did not (idle Bug 2b).
    XCTAssertTrue(input.contains("AGENTS.md"), "the turn input must point the agent at AGENTS.md")
    XCTAssertTrue(input.contains("received"), "instructs the received marker")
    XCTAssertTrue(input.contains("ack"), "instructs the ack record")
    XCTAssertNotEqual(input, CommandOSMessage.payloadText(payload), "must add the imperative, not be bare")
  }
}

/// Fix B (PR carry-forward #4): the codex busy DONE marker must be attributed PER-ATTEMPT via a
/// BusyDoneFreshness anchor, mirroring the Claude transports. Before the fix `CodexAppServerLiveTransport`
/// used a bare `fileExists`, so a STALE same-path DONE from a prior attempt counted as a later attempt's
/// uncancelled-work proof (spec 393 false pass). Offline — the transport's client is never started.
final class CodexBusyDoneFreshnessTests: XCTestCase {
  /// Build a never-`start()`ed codex live transport for offline DONE-freshness tests. `doneMarkerObserved()`
  /// reads only the on-disk marker + the task-start anchor — it never touches the app-server client — so a
  /// constructed-but-unstarted client spawns no process. Mirrors the Claude-transport freshness wiring.
  private func makeOfflineCodexTransport(doneMarkerPath: String?) -> CodexAppServerLiveTransport {
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: "/repo", proofHomeRoot: "/proof", dailyDriverHomes: [])
    let launcher = GuardedSessionLauncher(
      provider: "codex", executablePath: "/nonexistent/codex.js", expectedExecutableSHA256: "0",
      configHomeVariable: "CODEX_HOME", proofHome: "/proof", realHome: "/proof/home",
      guardValidator: guardValidator)
    let client = CodexAppServerClient(
      launcher: launcher, nodeExecutable: "/nonexistent/node", codexJSPath: "/nonexistent/codex.js")
    return CodexAppServerLiveTransport(
      client: client, ackReader: LiveAckDropReader(ackDropDirectory: "/tmp"),
      turnDeadline: { Date() }, doneMarkerPath: doneMarkerPath)
  }

  private func makeBusyTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("codex-busy-freshness-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  /// Write a DONE marker with an EXPLICIT modification date, so freshness ordering is deterministic (no sleeps).
  private func writeDoneMarker(_ url: URL, modified: Date) throws {
    try Data("DONE".utf8).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
  }

  /// RED without the anchor: a STALE same-path DONE (mtime BEFORE this attempt's task-start — a prior
  /// attempt's / prior run's marker) must NOT be attributed to this later attempt. The pre-fix bare
  /// `fileExists` returned true, counting a prior attempt's marker as this attempt's uncancelled-work proof
  /// (proof theater, spec 393). The freshness anchor rejects it. This is the Fix B revert-catcher.
  func testCodexBusyStaleDoneIsNotAttributedToLaterAttempt() throws {
    let dir = try makeBusyTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let done = dir.appendingPathComponent("DONE")
    try writeDoneMarker(done, modified: Date(timeIntervalSince1970: 900))  // stale: from a prior attempt
    let transport = makeOfflineCodexTransport(doneMarkerPath: done.path)
    transport.recordBusyTaskStart(at: Date(timeIntervalSince1970: 1000))  // THIS attempt started later
    XCTAssertFalse(
      transport.doneMarkerObserved(),
      "a DONE older than this attempt's task-start is a prior attempt's marker, never this attempt's proof")
  }

  /// GREEN: a DONE that POST-dates this attempt's task-start is this attempt's honest uncancelled-work proof.
  func testCodexBusyFreshDoneAfterTaskStartIsObserved() throws {
    let dir = try makeBusyTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let done = dir.appendingPathComponent("DONE")
    try writeDoneMarker(done, modified: Date(timeIntervalSince1970: 1010))  // task finished after it started
    let transport = makeOfflineCodexTransport(doneMarkerPath: done.path)
    transport.recordBusyTaskStart(at: Date(timeIntervalSince1970: 1000))
    XCTAssertTrue(transport.doneMarkerObserved())
  }

  /// A busy leg whose task never wrote DONE fails closed (the active work did not complete uncancelled).
  func testCodexBusyMissingDoneFailsClosed() throws {
    let dir = try makeBusyTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let transport = makeOfflineCodexTransport(doneMarkerPath: dir.appendingPathComponent("DONE").path)
    transport.recordBusyTaskStart(at: Date(timeIntervalSince1970: 1000))
    XCTAssertFalse(transport.doneMarkerObserved())
  }

  /// Idle / active legs carry no doneMarkerPath — they never require a marker (trivially observed).
  func testCodexIdleLegHasNoDoneMarkerRequirement() {
    let transport = makeOfflineCodexTransport(doneMarkerPath: nil)
    XCTAssertTrue(transport.doneMarkerObserved())
  }
}
