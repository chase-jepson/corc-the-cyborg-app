import Foundation
import XCTest

@testable import MessagingPrototype

/// B1 — cross-pair foundation + O-1 live-sender origination (OFFLINE, zero provider usage). These prove
/// the bulk's cross-direction machinery against fakes: cross-pair enumeration, per-recipient mechanism
/// selection, per-sender outbox attribution, consolidated origination identity, and partial-write
/// blocking. Each behavioral guard carries a `MUTATION POINT` in the source, revert-proven here.
final class CrossPairMatrixTests: XCTestCase {
  private let bulkAccounts: [MessagingAccount] = [.claudeWork, .codexPersonal, .codexWork]

  // MARK: helpers

  private func makeEnvelope(
    sender: String, recipient: String, generation: UInt64 = 1, expiresAt: Date? = nil
  ) -> MessageEnvelope {
    MessageEnvelope(
      // Sub-second createdAt (a live envelope carries the sub-second precision the .iso8601 outbox codec
      // truncates) — so every origination test exercises the round-trip, not a whole-second value that
      // round-trips exactly and would mask the truncation bug (adversarial-review finding, B1a).
      messageID: UUID(), projectID: UUID(), senderRole: sender, recipientRole: recipient,
      recipientGeneration: generation, createdAt: Date(timeIntervalSince1970: 1_700_000_000.123456),
      expiresAt: expiresAt, idempotencyKey: UUID(), body: "COMMANDOS-MSG body")
  }

  private func makePayload(
    sender: String, recipient: String, generation: UInt64 = 1
  ) -> DeliveryPayload {
    DeliveryPayload(
      envelope: makeEnvelope(sender: sender, recipient: recipient, generation: generation),
      nonce: UUID())
  }

  private func tempDropRoot() throws -> String {
    let root = NSTemporaryDirectory() + "commandos-b1-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
    return root
  }

  /// A fake recipient adapter that returns a validated O-7 ack echoing the delivered payload — the happy
  /// path. It records every payload it was asked to deliver so a test can assert what was routed.
  final class FakeAckAdapter: RecipientAdapter, @unchecked Sendable {
    let mechanism: DeliveryMechanism
    private(set) var delivered: [DeliveryPayload] = []
    init(mechanism: DeliveryMechanism = .providerDirect) { self.mechanism = mechanism }
    func deliver(
      _ payload: DeliveryPayload, to target: TargetSessionDescriptor,
      deadline: Date, now: @escaping () -> Date
    ) -> AdapterOutcome {
      delivered.append(payload)
      let record = AcknowledgementRecord(
        messageID: payload.envelope.messageID, nonce: payload.nonce,
        recipientGeneration: target.recipientGeneration)
      return .acknowledged(record, receivedAt: now(), ackAt: now())
    }
  }

  /// A fake live sender that writes its outbox directly (no session launch). `onlyMessageIDs`, when set,
  /// simulates a PARTIAL write: it writes only the named messages and drops the rest (a launch that died
  /// mid-origination).
  struct FakeSenderOriginator: LiveSenderOriginator {
    var onlyMessageIDs: Set<UUID>? = nil
    func originate(_ payloads: [DeliveryPayload], to outbox: SenderOutbox) throws {
      for payload in payloads {
        if let only = onlyMessageIDs, !only.contains(payload.envelope.messageID) { continue }
        try OutboxIO.write(payload, to: outbox)
      }
    }
  }

  private func target(for recipient: MessagingAccount, generation: UInt64 = 1) -> TargetSessionDescriptor {
    TargetSessionDescriptor(
      recipientRole: recipient.rawValue, recipientGeneration: generation, homeLabel: recipient.rawValue)
  }

  // MARK: - Cross-pair enumeration (MUTATION POINT B1-crosspair)

  func testCrossDirectionsExcludeSelfPairsAndCoverAllOrderedPairs() {
    let cells = BulkMatrix.crossDirections(among: bulkAccounts)
    // 3 accounts → 3×3 − 3 diagonal = 6 ordered cross pairs, zero self-pairs.
    XCTAssertEqual(cells.count, 6)
    XCTAssertTrue(cells.allSatisfy { $0.sender != $0.recipient }, "a self-pair leaked into the bulk")
    let pairs = Set(cells.map { "\($0.sender.rawValue)->\($0.recipient.rawValue)" })
    XCTAssertEqual(
      pairs,
      [
        "claude-work->codex-personal", "claude-work->codex-work",
        "codex-personal->claude-work", "codex-personal->codex-work",
        "codex-work->claude-work", "codex-work->codex-personal",
      ])
  }

  // MARK: - Mechanism selection (MUTATION POINT B1-mechanism)

  func testCrossMechanismSelectsPromptBoundaryForClaudeRecipientAppServerForCodex() {
    XCTAssertEqual(BulkMatrix.crossMechanism(recipient: .claudeWork), .safePointPromptInjection)
    XCTAssertEqual(BulkMatrix.crossMechanism(recipient: .claudePersonal), .safePointPromptInjection)
    XCTAssertEqual(BulkMatrix.crossMechanism(recipient: .codexPersonal), .providerDirect)
    XCTAssertEqual(BulkMatrix.crossMechanism(recipient: .codexWork), .providerDirect)
  }

  // MARK: - Outbox attribution by path, not body (MUTATION POINT B1-attribution)

  func testOutboxAttributesEnvelopeToItsPerSenderPathNotItsBody() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    // The envelope body LIES about its sender (claims codex-work); attribution must follow the PATH.
    let payload = makePayload(sender: "codex-work", recipient: "codex-personal")
    try OutboxIO.write(payload, to: outbox)
    let originated = try XCTUnwrap(
      OutboxIO.read(messageID: payload.envelope.messageID, from: outbox))
    XCTAssertEqual(originated.attributedSenderLabel, "claude-work")
    // Compare at serialization precision — the read-back envelope is whole-second (the .iso8601 codec
    // truncates the sub-second createdAt), so raw equality against the original would falsely fail.
    XCTAssertEqual(originated.payload, OutboxIO.normalized(payload))
  }

  // MARK: - Consolidated origination preserves per-cell identity (MUTATION POINT B1-pathid)

  func testConsolidatedOriginationPreservesPerCellMessageIDAndNonce() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let payloads = [
      makePayload(sender: "claude-work", recipient: "codex-personal"),
      makePayload(sender: "claude-work", recipient: "codex-work"),
      makePayload(sender: "claude-work", recipient: "codex-personal"),
    ]
    try FakeSenderOriginator().originate(payloads, to: outbox)
    let originated = try OutboxIO.readAll(from: outbox)
    XCTAssertEqual(originated.count, 3, "consolidated origination collapsed distinct cells")
    XCTAssertEqual(Set(originated.map { $0.payload.envelope.messageID }).count, 3)
    XCTAssertEqual(Set(originated.map { $0.payload.nonce }).count, 3)
    XCTAssertEqual(
      Set(originated.map { $0.payload.envelope.messageID }),
      Set(payloads.map { $0.envelope.messageID }))
  }

  // MARK: - Router routes an originated envelope through the recipient adapter (happy path)

  func testRouterRoutesOriginatedEnvelopeThroughRecipientAdapter() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let payload = makePayload(sender: "claude-work", recipient: "codex-personal")
    try FakeSenderOriginator().originate([payload], to: outbox)
    let adapter = FakeAckAdapter()
    let plan = CrossCellPlan(
      key: CellKey(sender: .claudeWork, recipient: .codexPersonal, scenario: .idle),
      payload: payload, target: target(for: .codexPersonal), adapter: adapter)
    let records = SenderOriginationRouter.route(
      plans: [plan], outbox: outbox, deadline: Date(timeIntervalSince1970: 2_000),
      now: { Date(timeIntervalSince1970: 1_500) })
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(records[0].verdict, .accepted)
    XCTAssertEqual(adapter.delivered.map { $0.envelope.messageID }, [payload.envelope.messageID])
  }

  // MARK: - Partial write → un-originated cell blocked (MUTATION POINT B1-partial)

  func testRouterBlocksCellTheSenderDidNotOriginate() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let written = makePayload(sender: "claude-work", recipient: "codex-personal")
    let dropped = makePayload(sender: "claude-work", recipient: "codex-work")
    // The sender launched but died after writing only the first envelope.
    try FakeSenderOriginator(onlyMessageIDs: [written.envelope.messageID])
      .originate([written, dropped], to: outbox)
    let adapter = FakeAckAdapter()
    let plans = [
      CrossCellPlan(
        key: CellKey(sender: .claudeWork, recipient: .codexPersonal, scenario: .idle),
        payload: written, target: target(for: .codexPersonal), adapter: adapter),
      CrossCellPlan(
        key: CellKey(sender: .claudeWork, recipient: .codexWork, scenario: .idle),
        payload: dropped, target: target(for: .codexWork), adapter: adapter),
    ]
    let records = SenderOriginationRouter.route(
      plans: plans, outbox: outbox, deadline: Date(timeIntervalSince1970: 2_000),
      now: { Date(timeIntervalSince1970: 1_500) })
    XCTAssertEqual(records.first(where: { $0.key.recipient == .codexPersonal })?.verdict, .accepted)
    let droppedRecord = try XCTUnwrap(records.first(where: { $0.key.recipient == .codexWork }))
    XCTAssertEqual(droppedRecord.verdict, .blocked)
    XCTAssertTrue(droppedRecord.note.contains("did not originate"))
    // The un-originated cell was never routed to the adapter (no fabricated envelope).
    XCTAssertEqual(adapter.delivered.count, 1)
    XCTAssertEqual(adapter.delivered[0].envelope.messageID, written.envelope.messageID)
  }

  // MARK: - Origination guard robust to sub-second timestamp truncation (MUTATION POINT B1-timestamp)

  func testOriginationGuardRoutesDespiteSubSecondTimestampTruncation() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    // A real live-style envelope: Date() carries sub-second precision the .iso8601 outbox codec
    // truncates. Raw payload equality would falsely block; the guard must still route.
    let envelope = MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "claude-work", recipientRole: "codex-personal",
      recipientGeneration: 1, createdAt: Date(), expiresAt: Date().addingTimeInterval(600),
      idempotencyKey: UUID(), body: "COMMANDOS-MSG live")
    let payload = DeliveryPayload(envelope: envelope, nonce: UUID())
    try FakeSenderOriginator().originate([payload], to: outbox)
    let adapter = FakeAckAdapter()
    let plan = CrossCellPlan(
      key: CellKey(sender: .claudeWork, recipient: .codexPersonal, scenario: .idle),
      payload: payload, target: target(for: .codexPersonal), adapter: adapter)
    let records = SenderOriginationRouter.route(
      plans: [plan], outbox: outbox, deadline: Date(timeIntervalSince1970: 4_000),
      now: { Date(timeIntervalSince1970: 1_500) })
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(
      records[0].verdict, .accepted, "sub-second timestamp truncation falsely blocked a legit cell")
    XCTAssertEqual(adapter.delivered.count, 1)
  }

  // MARK: - Route guard: attribution owner mismatch → blocked (MUTATION POINT B1-route-owner)

  func testRouterBlocksCellWhoseOutboxOwnerIsNotThePlanSender() throws {
    let dropRoot = try tempDropRoot()
    // The envelope was written into claude-work's outbox, but the plan claims codex-work as the sender.
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let payload = makePayload(sender: "claude-work", recipient: "codex-personal")
    try FakeSenderOriginator().originate([payload], to: outbox)
    let adapter = FakeAckAdapter()
    let plan = CrossCellPlan(
      key: CellKey(sender: .codexWork, recipient: .codexPersonal, scenario: .idle),
      payload: payload, target: target(for: .codexPersonal), adapter: adapter)
    let records = SenderOriginationRouter.route(
      plans: [plan], outbox: outbox, deadline: Date(timeIntervalSince1970: 2_000),
      now: { Date(timeIntervalSince1970: 1_500) })
    XCTAssertEqual(records[0].verdict, .blocked)
    XCTAssertEqual(adapter.delivered.count, 0, "an attribution-mismatched cell must never be routed")
  }

  // MARK: - Route guard: payload/identity mismatch → blocked (MUTATION POINT B1-payload-equality)

  func testRouterBlocksCellWhoseOutboxPayloadDoesNotMatchThePlan() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let written = makePayload(sender: "claude-work", recipient: "codex-personal")
    try FakeSenderOriginator().originate([written], to: outbox)
    // Same messageID (so read finds the file) but a DIFFERENT body + nonce — a corrupted / substituted
    // origination the identity+body check must reject.
    let tampered = DeliveryPayload(
      envelope: MessageEnvelope(
        messageID: written.envelope.messageID, projectID: written.envelope.projectID,
        senderRole: "claude-work", recipientRole: "codex-personal", recipientGeneration: 1,
        createdAt: written.envelope.createdAt, expiresAt: nil,
        idempotencyKey: written.envelope.idempotencyKey, body: "TAMPERED body"),
      nonce: UUID())
    let adapter = FakeAckAdapter()
    let plan = CrossCellPlan(
      key: CellKey(sender: .claudeWork, recipient: .codexPersonal, scenario: .idle),
      payload: tampered, target: target(for: .codexPersonal), adapter: adapter)
    let records = SenderOriginationRouter.route(
      plans: [plan], outbox: outbox, deadline: Date(timeIntervalSince1970: 2_000),
      now: { Date(timeIntervalSince1970: 1_500) })
    XCTAssertEqual(records[0].verdict, .blocked)
    XCTAssertEqual(adapter.delivered.count, 0, "a payload-mismatched cell must never be routed")
  }

  // MARK: - Per-sender outbox isolation (each read sees only its own directory)

  func testPerSenderOutboxesAreIsolated() throws {
    let dropRoot = try tempDropRoot()
    let cwOutbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let cxOutbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "codex-work")
    let cwPayload = makePayload(sender: "claude-work", recipient: "codex-personal")
    let cxPayload = makePayload(sender: "codex-work", recipient: "codex-personal")
    try OutboxIO.write(cwPayload, to: cwOutbox)
    try OutboxIO.write(cxPayload, to: cxOutbox)
    let cwSeen = try OutboxIO.readAll(from: cwOutbox)
    let cxSeen = try OutboxIO.readAll(from: cxOutbox)
    XCTAssertEqual(cwSeen.map { $0.payload.envelope.messageID }, [cwPayload.envelope.messageID])
    XCTAssertEqual(cxSeen.map { $0.payload.envelope.messageID }, [cxPayload.envelope.messageID])
    XCTAssertTrue(cwSeen.allSatisfy { $0.attributedSenderLabel == "claude-work" })
    XCTAssertTrue(cxSeen.allSatisfy { $0.attributedSenderLabel == "codex-work" })
  }

  // MARK: - Mechanism→adapter binding (MUTATION POINT B1-binding)

  func testRouterBlocksClaudeRecipientPairedWithACodexAdapter() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "codex-personal")
    let payload = makePayload(sender: "codex-personal", recipient: "claude-work")
    try FakeSenderOriginator().originate([payload], to: outbox)
    // A .providerDirect (Codex app-server / same-home) adapter paired with a CLAUDE recipient — the exact
    // cross-provider misroute the binding must reject. It must NEVER reach the transport.
    let codexAdapter = FakeAckAdapter(mechanism: .providerDirect)
    let plan = CrossCellPlan(
      key: CellKey(sender: .codexPersonal, recipient: .claudeWork, scenario: .idle),
      payload: payload, target: target(for: .claudeWork), adapter: codexAdapter)
    let records = SenderOriginationRouter.route(
      plans: [plan], outbox: outbox, deadline: Date(timeIntervalSince1970: 2_000),
      now: { Date(timeIntervalSince1970: 1_500) })
    XCTAssertEqual(records[0].verdict, .blocked)
    XCTAssertTrue(records[0].note.contains("mechanism binding violation"))
    XCTAssertEqual(codexAdapter.delivered.count, 0, "a Claude recipient must never be routed via a codex adapter")
  }

  func testRouterRoutesClaudeRecipientPairedWithPromptBoundaryAdapter() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "codex-personal")
    let payload = makePayload(sender: "codex-personal", recipient: "claude-work")
    try FakeSenderOriginator().originate([payload], to: outbox)
    // The CORRECT binding: a Claude recipient reached via a prompt-boundary (.safePointPromptInjection)
    // adapter routes normally.
    let promptBoundary = FakeAckAdapter(mechanism: .safePointPromptInjection)
    let plan = CrossCellPlan(
      key: CellKey(sender: .codexPersonal, recipient: .claudeWork, scenario: .idle),
      payload: payload, target: target(for: .claudeWork), adapter: promptBoundary)
    let records = SenderOriginationRouter.route(
      plans: [plan], outbox: outbox, deadline: Date(timeIntervalSince1970: 2_000),
      now: { Date(timeIntervalSince1970: 1_500) })
    XCTAssertEqual(records[0].verdict, .accepted)
    XCTAssertEqual(promptBoundary.delivered.count, 1)
  }

  // MARK: - Cross-origination instruction: outbox-only, no messaging (MUTATION POINT B1-no-sendmessage)

  func testCrossOriginationInstructionWritesOutboxOnlyAndForbidsMessaging() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let p1 = makePayload(sender: "claude-work", recipient: "codex-personal")
    let p2 = makePayload(sender: "claude-work", recipient: "codex-work")
    let instruction = try XCTUnwrap(CrossOrigination.instruction(for: [p1, p2], outbox: outbox))
    XCTAssertTrue(instruction.contains(outbox.path(for: p1.envelope.messageID)))
    XCTAssertTrue(instruction.contains(outbox.path(for: p2.envelope.messageID)))
    XCTAssertTrue(instruction.contains(try XCTUnwrap(OutboxIO.encodedString(p1))))
    // The sender must be told NOT to self-deliver — the harness routes cross cells.
    XCTAssertTrue(instruction.contains("Do NOT use ListAgents, SendMessage"))
    XCTAssertFalse(instruction.lowercased().contains("deliver it to the peer"))
  }

  func testCrossOriginationInstructionBytesRoundTripThroughRead() throws {
    let dropRoot = try tempDropRoot()
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    let payload = makePayload(sender: "claude-work", recipient: "codex-personal")
    // Simulate a sender writing EXACTLY the instructed bytes; the harness must decode them to the same
    // payload it planned (at serialization precision) — proving origination round-trips faithfully.
    let json = try XCTUnwrap(OutboxIO.encodedString(payload))
    try FileManager.default.createDirectory(atPath: outbox.directory, withIntermediateDirectories: true)
    try json.write(
      toFile: outbox.path(for: payload.envelope.messageID), atomically: true, encoding: .utf8)
    let originated = try XCTUnwrap(OutboxIO.read(messageID: payload.envelope.messageID, from: outbox))
    XCTAssertEqual(originated.payload, OutboxIO.normalized(payload))
  }

  // MARK: - R2 origination pre-charge (MUTATION POINT B1-precharge)

  private var codexRecipientCrossCells: [MatrixCell] {
    BulkMatrix.crossDirections(among: [.claudeWork, .codexPersonal, .codexWork])
      .filter { $0.recipient.provider == "codex" }
  }

  func testOriginationPrechargeWithholdsASenderThatWouldBreachItsCapAndBlocksItsCells() {
    // claude-work originates 2 cross cells (→codex-personal, →codex-work). A cap of 1 (< 2 turns) must
    // WITHHOLD it (both cells blocked, NO launch); the codex senders (1 cell each, ample cap) clear.
    let caps: [MessagingAccount: Int] = [.claudeWork: 1, .codexPersonal: 62, .codexWork: 62]
    let plan = OriginationPrecharge.precharge(
      cells: codexRecipientCrossCells, scenario: .idle, senderTurnsPerCell: TurnCost.idleSender,
      ledger: TurnLedger(caps: caps))
    XCTAssertFalse(plan.clearedSenders.contains(.claudeWork), "a breaching sender must be withheld")
    let cwBlocked = plan.blockedRecords.filter { $0.key.sender == .claudeWork }
    XCTAssertEqual(cwBlocked.count, 2)
    XCTAssertTrue(cwBlocked.allSatisfy { $0.verdict == .blocked && $0.note.contains("origination withheld") })
    XCTAssertTrue(plan.clearedSenders.contains(.codexPersonal))
    XCTAssertTrue(plan.clearedSenders.contains(.codexWork))
    XCTAssertTrue(plan.blockedRecords.allSatisfy { $0.key.sender == .claudeWork })
  }

  func testOriginationPrechargeClearsAllSendersUnderAmpleCapsAndChargesTheLedger() {
    let caps: [MessagingAccount: Int] = [.claudeWork: 30, .codexPersonal: 62, .codexWork: 62]
    let plan = OriginationPrecharge.precharge(
      cells: codexRecipientCrossCells, scenario: .idle, senderTurnsPerCell: TurnCost.idleSender,
      ledger: TurnLedger(caps: caps))
    XCTAssertTrue(plan.blockedRecords.isEmpty)
    XCTAssertEqual(plan.clearedSenders, Set(codexRecipientCrossCells.map { $0.sender }))
    // claude-work originated 2 cells → 2 turns charged on the returned ledger.
    XCTAssertEqual(plan.ledger.usedTurns(for: .claudeWork), 2)
    XCTAssertEqual(plan.ledger.usedTurns(for: .codexPersonal), 1)
  }

  // MARK: - Cross-busy DONE-marker path (MUTATION POINT B1-busy-donepath)

  func testCrossBusyDoneMarkerIsPerCellUnderRecipientAckDropWritableRoot() {
    let mid1 = UUID()
    let mid2 = UUID()
    let p1 = CrossBusy.doneMarkerPath(
      dropRoot: "/proof/drops", recipientLabel: "codex-work", messageID: mid1)
    let p2 = CrossBusy.doneMarkerPath(
      dropRoot: "/proof/drops", recipientLabel: "codex-work", messageID: mid2)
    // Under the recipient's ack-drop (a codex sandbox writable_root) or the sandboxed recipient cannot
    // create it.
    XCTAssertTrue(
      p1.hasPrefix("/proof/drops/ack-drop/codex-work/busy/"), "DONE marker not under recipient ack-drop")
    XCTAssertTrue(p1.hasSuffix("/DONE"))
    // PER-CELL: two cells to the SAME recipient get DISTINCT DONE paths, so the 2nd cell can NEVER pass on
    // the 1st cell's stale marker (the live 2026-08-22 false-pass this fix closes).
    XCTAssertNotEqual(p1, p2, "two cells to one recipient share a DONE path — stale-marker false-pass")
    XCTAssertTrue(p1.contains(mid1.uuidString))
    XCTAssertTrue(p2.contains(mid2.uuidString))
  }

  func testOriginationPrechargeForBusyCarriesTheBusyScenarioAndBusySenderTurns() {
    // Busy origination pre-charge uses busySender (== idleSender here; the cost difference is
    // recipient-side). A cap below the sender's busy origination still withholds it, and the blocked
    // records carry scenario .busy.
    let caps: [MessagingAccount: Int] = [.claudeWork: 1, .codexPersonal: 62, .codexWork: 62]
    let plan = OriginationPrecharge.precharge(
      cells: codexRecipientCrossCells, scenario: .busy, senderTurnsPerCell: TurnCost.busySender,
      ledger: TurnLedger(caps: caps))
    XCTAssertFalse(plan.clearedSenders.contains(.claudeWork))
    XCTAssertTrue(plan.blockedRecords.allSatisfy { $0.key.scenario == .busy })
    XCTAssertEqual(plan.blockedRecords.filter { $0.key.sender == .claudeWork }.count, 2)
  }

  // MARK: - B2 gate i: cross-sender permission variant (outbox-only; NO SendMessage/ListAgents)

  private func fixturesRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures")
  }

  private func templateData(_ role: SeedingTemplate.Role) throws -> Data {
    let template = try XCTUnwrap(SeedingManifest.templates.first { $0.role == role })
    return try Data(contentsOf: fixturesRoot().appendingPathComponent(template.relativePath))
  }

  private func settingsJSON(allow: [String], defaultMode: String = "dontAsk") throws -> Data {
    try JSONSerialization.data(
      withJSONObject: ["permissions": ["defaultMode": defaultMode, "allow": allow]])
  }

  /// The committed cross-sender template validates, and its allow-list is outbox-only.
  func testCrossSenderTemplateValidatesAndIsOutboxOnly() throws {
    let data = try templateData(.claudeCrossSenderAllowlist)
    // Validates against the placeholder outbox fragment (the committed template's rule is
    // Edit(/<COMMANDOS_OUTBOX>/**) — the placeholder expands to //abs when seeded).
    XCTAssertNoThrow(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "COMMANDOS_OUTBOX"))
    let allow = try XCTUnwrap(CrossSenderSettings.allowList(inSettingsJSON: data))
    XCTAssertFalse(allow.contains { CrossSenderSettings.entry($0, grantsTool: "SendMessage") })
    XCTAssertFalse(allow.contains { CrossSenderSettings.entry($0, grantsTool: "ListAgents") })
    XCTAssertTrue(allow.contains("Edit(/<COMMANDOS_OUTBOX>/**)"), "the ONE allowed tool is the outbox write")
    XCTAssertEqual(allow.count, 1, "cross sender is outbox-only — no other tool")
  }

  /// The SELF-PAIR template is genuinely DISTINCT: it FAILS the cross-sender validator (it still grants
  /// SendMessage/ListAgents — its same-home transport). Proves gate i did NOT globally strip the messaging
  /// tools; the (A) self-pair sender keeps them.
  func testSelfPairTemplateFailsCrossSenderValidatorAndKeepsMessagingTransport() throws {
    let data = try templateData(.claudePermissionAllowlist)
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "COMMANDOS_OUTBOX")
    ) { error in
      guard case CrossSenderSettings.ValidationError.forbiddenToolAllowed = error else {
        return XCTFail("expected forbiddenToolAllowed, got \(error)")
      }
    }
    let allow = try XCTUnwrap(CrossSenderSettings.allowList(inSettingsJSON: data))
    XCTAssertTrue(allow.contains("SendMessage"), "self-pair keeps SendMessage (its transport)")
    XCTAssertTrue(allow.contains("ListAgents"), "self-pair keeps ListAgents (peer discovery)")
  }

  /// MUTATION POINT B2-i-forbid: a bare SendMessage in the allow-list is rejected.
  func testCrossSenderValidatorRejectsBareSendMessage() throws {
    let data = try settingsJSON(allow: ["Edit(/scratch/OUTBOX/**)", "SendMessage"])
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual(
        $0 as? CrossSenderSettings.ValidationError, .forbiddenToolAllowed("SendMessage"))
    }
  }

  /// A SCOPED messaging rule (`SendMessage(peer)`) is caught too — the guard matches `tool(` prefixes,
  /// so a future scoped form cannot slip a messaging tool past it.
  func testCrossSenderValidatorRejectsScopedSendMessage() throws {
    let data = try settingsJSON(allow: ["Edit(/scratch/OUTBOX/**)", "SendMessage(peer-42)"])
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual(
        $0 as? CrossSenderSettings.ValidationError, .forbiddenToolAllowed("SendMessage"))
    }
  }

  /// ListAgents is forbidden as well (peer discovery is a same-home transport).
  func testCrossSenderValidatorRejectsListAgents() throws {
    let data = try settingsJSON(allow: ["Edit(/scratch/OUTBOX/**)", "ListAgents"])
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual($0 as? CrossSenderSettings.ValidationError, .forbiddenToolAllowed("ListAgents"))
    }
  }

  /// MUTATION POINT B2-i-outbox: a cross sender with NO outbox Edit rule cannot originate — rejected.
  func testCrossSenderValidatorRequiresOutboxWrite() throws {
    let data = try settingsJSON(allow: ["Bash(sleep:*)"])
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual($0 as? CrossSenderSettings.ValidationError, .outboxWriteMissing)
    }
  }

  /// Malformed settings JSON is rejected, not silently treated as an empty allow-list.
  func testCrossSenderValidatorRejectsMalformedSettings() {
    let data = Data("not json".utf8)
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual($0 as? CrossSenderSettings.ValidationError, .malformedSettings)
    }
  }

  /// MUTATION POINT B2-i-allowlist: a WILDCARD grant `"*"` is rejected even though it never NAMES a
  /// messaging tool — a denylist would miss it while it silently grants SendMessage/ListAgents.
  func testCrossSenderValidatorRejectsWildcardGrant() throws {
    let data = try settingsJSON(allow: ["Edit(/scratch/OUTBOX/**)", "*"])
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual($0 as? CrossSenderSettings.ValidationError, .unexpectedGrant("*"))
    }
  }

  /// An extra BROADER Edit rule (write-anywhere `Edit(//**)`) alongside the outbox rule is an over-grant
  /// — the sender could write outside its outbox. Rejected by the allowlist assertion.
  func testCrossSenderValidatorRejectsExtraBroadEditRule() throws {
    let data = try settingsJSON(allow: ["Edit(/scratch/OUTBOX/**)", "Edit(//**)"])
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual($0 as? CrossSenderSettings.ValidationError, .unexpectedGrant("Edit(//**)"))
    }
  }

  /// Any extra NON-messaging tool (e.g. a Read grant) beyond the outbox rule is an over-grant too — a
  /// pure originator needs exactly one capability.
  func testCrossSenderValidatorRejectsExtraNonMessagingTool() throws {
    let data = try settingsJSON(allow: ["Edit(/scratch/OUTBOX/**)", "Read(/etc/**)"])
    XCTAssertThrowsError(
      try CrossSenderSettings.validate(settingsJSON: data, outboxPathFragment: "OUTBOX")
    ) {
      XCTAssertEqual($0 as? CrossSenderSettings.ValidationError, .unexpectedGrant("Read(/etc/**)"))
    }
  }

  /// LIVE-ENFORCEMENT refuse path (offline-provable): a `LiveCrossSenderOriginator` with settings
  /// validation ON, pointed at a mis-seeded workspace whose `.claude/settings.json` still grants
  /// SendMessage, REFUSES to originate — it throws BEFORE any spawn (the launcher's executable is bogus;
  /// reaching `launch` would throw a different error, so a `forbiddenToolAllowed` throw proves the guard
  /// fired first). Dropping the pre-launch `CrossSenderSettings.validate` call reds this test.
  func testLiveCrossSenderOriginatorRefusesMisSeededWorkspaceBeforeSpawn() throws {
    let dropRoot = try tempDropRoot()
    let workspace = FileManager.default.temporaryDirectory
      .appendingPathComponent("b2-cross-ws-\(UUID().uuidString)")
    let claudeDir = workspace.appendingPathComponent(".claude")
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }
    let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: "claude-work")
    // A mis-seeded workspace: it CAN write its outbox but ALSO still grants SendMessage.
    let badSettings = try settingsJSON(allow: ["Edit(\(outbox.directory)/**)", "SendMessage"])
    try badSettings.write(to: claudeDir.appendingPathComponent("settings.json"))

    let launcher = GuardedSessionLauncher(
      provider: "claude", executablePath: "/nonexistent/claude",
      expectedExecutableSHA256: String(repeating: "0", count: 64),
      configHomeVariable: "CLAUDE_CONFIG_DIR", proofHome: "/proof-homes/claude-work",
      realHome: "/proof/tester-home",
      guardValidator: AccountMatrixGuard(
        repositoryRoot: "/repo", proofHomeRoot: "/proof-homes",
        dailyDriverHomes: ["/daily/.claude", "/daily/.claude-work", "/daily/.codex"]))
    let originator = LiveCrossSenderOriginator(
      launcher: launcher, argumentsForInstruction: { [$0] }, workingDirectory: workspace.path,
      validatesCrossSenderSettings: true, settleDeadline: { Date() })
    let payload = makePayload(sender: "claude-work", recipient: "codex-personal")
    XCTAssertThrowsError(try originator.originate([payload], to: outbox)) { error in
      XCTAssertEqual(
        error as? CrossSenderSettings.ValidationError, .forbiddenToolAllowed("SendMessage"),
        "must refuse a mis-seeded workspace BEFORE any spawn")
    }
    // The refusal happened before origination: no outbox file was written.
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: outbox.path(for: payload.envelope.messageID)),
      "a refused cross sender never wrote its outbox")
  }
}
