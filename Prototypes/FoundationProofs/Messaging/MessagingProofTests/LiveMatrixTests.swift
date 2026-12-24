import Foundation
import ProofHarness
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the live-matrix integration layer. The live legs are env-gated (default OFF)
/// and record the blocked verdict; the blocked ladder, outage isolation, cross-home negative control,
/// and O-13 resume are all proven OFFLINE against fakes — zero provider usage.
final class LiveMatrixTests: XCTestCase {
  private let plan = MatrixPlan()

  private func gate() -> LiveGateState {
    let env = ProcessInfo.processInfo.environment
    return LiveGateState(
      messagingLiveEnabled: env["COMMANDOS_MESSAGING_LIVE"] == "1",
      matrixPresent: env["COMMANDOS_ACCOUNT_MATRIX"] != nil,
      claudeCLIAvailable: env["COMMANDOS_CLAUDE_CLI"] != nil,
      codexCLIAvailable: env["COMMANDOS_CODEX_JS"] != nil)
  }

  // MARK: - The live matrix is env-gated: default OFF records the blocked verdict, never passed/failed.

  func testLiveMatrixIsBlockedWhenGateOff() throws {
    try XCTSkipIf(
      gate().messagingLiveEnabled,
      "live gate ON — the live matrix runs in a DESIGNATED live invocation, not the offline battery")
    // Gate off (the offline default): the matrix does not run; it holds the blocked verdict (O-2).
    XCTAssertFalse(gate().messagingLiveEnabled, "offline default: no provider usage")
  }

  // MARK: - Blocked ladder: gate off → every cell blocked BY NAME + manifest-blocked.json (O-12).

  /// NOTE: this test is ALSO the generator for the committed `manifest-blocked.json` evidence artifact
  /// (it writes the file), not a pure assertion — a suite run regenerates it (deterministically, no
  /// timestamp, so the output is byte-stable).
  func testBlockedLadderRecordsBlockedVerdictsByNameAndWritesManifest() throws {
    let offGate = LiveGateState(
      messagingLiveEnabled: false, matrixPresent: false,
      claudeCLIAvailable: false, codexCLIAvailable: false)
    let records = LiveMatrix.blockedRecords(gate: offGate, plan: plan)

    // 16 directions x 2 scenarios (idle, busy) = 32 records, ALL blocked — never passed, never failed.
    XCTAssertEqual(records.count, 32)
    XCTAssertTrue(records.allSatisfy { $0.verdict == .blocked }, "gate off → every cell blocked (O-2)")
    XCTAssertTrue(
      records.allSatisfy { $0.note.contains("live gate off") },
      "the blocked reason names the gate-off cause")

    // The 12 verdict-required cross-account directions are each present, blocked, in BOTH scenarios.
    let crossDirections = plan.cells.filter { $0.sender != $0.recipient }
    XCTAssertEqual(crossDirections.count, 12)
    for cell in crossDirections {
      for scenario in [CellScenario.idle, .busy] {
        let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
        let record = try XCTUnwrap(records.first { $0.key == key })
        XCTAssertEqual(
          record.verdict, .blocked,
          "\(cell.sender.rawValue)->\(cell.recipient.rawValue) [\(scenario.rawValue)] blocked by name")
      }
    }

    // O-12: write manifest-blocked.json (SEPARATE from the live manifest.json a designated run writes).
    // Deterministic (no timestamp) so a regenerating suite run is byte-identical (tree-equality).
    let manifest = BlockedManifest(gate: offGate, cells: records)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(manifest)

    let dir = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/evidence/foundations/messaging")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try data.write(to: dir.appendingPathComponent("manifest-blocked.json"))

    // Round-trips (the artifact is well-formed).
    let reloaded = try JSONDecoder().decode(BlockedManifest.self, from: data)
    XCTAssertEqual(reloaded.cells.count, 32)
  }

  // MARK: - Mutation 5: one dead endpoint does not stall an unrelated leg (progress isolation).

  func testOutageIsolationOneDeadEndpointDoesNotStallOthers() {
    let envelopeA = makeEnvelope(), envelopeB = makeEnvelope()
    let nonceB = UUID()
    let deadLeg = MatrixLeg(
      adapter: ClaudeCrossSessionAdapter(
        transport: FakeRecipientTransport(acceptance: .unavailable(reason: "dead endpoint"), ack: nil)),
      payload: DeliveryPayload(envelope: envelopeA, nonce: UUID()),
      target: makeTarget())
    let healthyAck = ObservedAck(
      record: AcknowledgementRecord(messageID: envelopeB.messageID, nonce: nonceB, recipientGeneration: 1),
      receivedAt: clock, ackAt: clock)
    let healthyLeg = MatrixLeg(
      adapter: ClaudeCrossSessionAdapter(
        transport: FakeRecipientTransport(acceptance: .accepted, ack: healthyAck)),
      payload: DeliveryPayload(envelope: envelopeB, nonce: nonceB),
      target: makeTarget())

    let outcomes = OutageIsolatedRun.run([deadLeg, healthyLeg], deadline: clock.addingTimeInterval(30), now: { self.clock })

    guard case .blocked = outcomes[0] else { return XCTFail("the dead endpoint is blocked") }
    guard case .acknowledged = outcomes[1] else {
      return XCTFail("an unrelated leg still makes progress despite the outage (spec line 395)")
    }
  }

  // MARK: - Mutation 8: cross-home discovery rejects a withheld/fake peer (negative control).

  func testCrossHomeDiscoveryNegativeControlRejectsUnvalidatedPeer() {
    // A withheld/fake registry entry (validated == false) must NOT be discovered.
    let fakeRegistry = [PeerRegistryEntry(homeLabel: "claude-work", sessionID: "sess-x", validated: false)]
    XCTAssertNil(
      PeerDiscovery.discover(targetHomeLabel: "claude-work", registry: fakeRegistry),
      "a fake/unvalidated peer is not discovered — no fabricated cross-home discovery")

    // A genuinely validated peer IS discovered.
    let realRegistry = [PeerRegistryEntry(homeLabel: "claude-work", sessionID: "sess-y", validated: true)]
    XCTAssertEqual(
      PeerDiscovery.discover(targetHomeLabel: "claude-work", registry: realRegistry)?.sessionID, "sess-y")
  }

  // MARK: - Mutation 9: O-13 resume retains prior-passed cells without re-spending usage.

  func testResumeRetainsPriorPassedCellsWithoutRespend() {
    let passedKey = CellKey(sender: .claudePersonal, recipient: .codexWork, scenario: .idle)
    let freshKey = CellKey(sender: .claudeWork, recipient: .codexPersonal, scenario: .busy)
    let priorPassed: Set<CellKey> = [passedKey]

    // Hashes still match on the resume day → the passed cell is retained, not re-run.
    let plans = MatrixResume.classify(
      cells: [passedKey, freshKey], priorPassed: priorPassed, hashesMatch: { _ in true })
    XCTAssertEqual(plans.first { $0.key == passedKey }?.action, .retainedEvidence)
    XCTAssertEqual(plans.first { $0.key == freshKey }?.action, .toRun)

    // A hash mismatch on the resume day forces a re-run (the endpoints changed).
    let mismatchPlans = MatrixResume.classify(
      cells: [passedKey], priorPassed: priorPassed, hashesMatch: { _ in false })
    XCTAssertEqual(mismatchPlans.first?.action, .toRun, "a hash mismatch re-runs, never blindly retains")
  }

  // MARK: - CellVerdictFold: only a validated O-7 ack is `accepted`; nothing else ever passes.

  func testFoldAcceptsOnlyAValidatedAck() {
    let env = makeEnvelope()
    let nonce = UUID()
    let ack = AcknowledgementRecord(
      messageID: env.messageID, nonce: nonce, recipientGeneration: env.recipientGeneration)
    XCTAssertEqual(
      CellVerdictFold.classify(
        .acknowledged(ack, receivedAt: clock, ackAt: clock), envelope: env, now: clock
      ).verdict, .accepted, "a validated O-7 ack that advances the state machine is a live delivery")

    // Every non-acknowledged outcome is blocked, NEVER accepted — no false pass.
    let nonAccepted: [AdapterOutcome] = [
      .acceptedNoAck(nonce: nonce), .blocked(reason: "cli absent"),
      .degraded(reason: "doc fallback"), .held(reason: "busy"),
      .retryableFailure(reason: "timeout"),
    ]
    for outcome in nonAccepted {
      XCTAssertNotEqual(
        CellVerdictFold.classify(outcome, envelope: env, now: clock).verdict, .accepted,
        "\(outcome) must never be accepted")
    }
  }

  /// 5c-fold mutation: dropping the `isLiveDelivered` guard would accept an ack the state machine
  /// REFUSES. A wrong-generation ack never reaches `.acknowledged`, so the fold must return blocked.
  func testFoldRejectsAnAckTheStateMachineRefuses() {
    let env = makeEnvelope()  // recipientGeneration 1
    let staleAck = AcknowledgementRecord(
      messageID: env.messageID, nonce: UUID(), recipientGeneration: 999)
    XCTAssertEqual(
      CellVerdictFold.classify(
        .acknowledged(staleAck, receivedAt: clock, ackAt: clock), envelope: env, now: clock
      ).verdict, .blocked, "a state machine that refuses the ack is never a live delivery (no false pass)")
  }

  // MARK: - LiveCanaryRunner orchestration (offline: ledger abort + retry budget + fold, minus the spawn).

  func testRunnerAcceptsAnAckedCanaryCell() {
    let result = LiveCanaryRunner.run(cells: [canaryCell(.claudePersonal)], now: clock, ledger: generousLedger()) {
      cell, _ in ackedOutcome(cell)
    }
    XCTAssertEqual(result.records.first?.verdict, .accepted)
    XCTAssertFalse(result.aborted)
  }

  func testRunnerRetriesExactlyOnceThenAccepts() {
    var attempts: [Int] = []
    let result = LiveCanaryRunner.run(cells: [canaryCell(.claudeWork)], now: clock, ledger: generousLedger()) {
      cell, attempt in
      attempts.append(attempt)
      return attempt == 1 ? .acceptedNoAck(nonce: UUID()) : ackedOutcome(cell)
    }
    XCTAssertEqual(attempts, [1, 2], "a retryable no-ack is retried EXACTLY once")
    XCTAssertEqual(result.records.first?.verdict, .accepted)
    XCTAssertTrue(result.records.first?.note.contains("after 1 retry") ?? false)
  }

  func testRunnerNeverRetriesABlockedPrerequisite() {
    var attempts = 0
    let result = LiveCanaryRunner.run(cells: [canaryCell(.codexPersonal)], now: clock, ledger: generousLedger()) {
      _, _ in attempts += 1; return .blocked(reason: "cli absent")
    }
    XCTAssertEqual(attempts, 1, "a blocked prerequisite is never retried (O-2)")
    XCTAssertEqual(result.records.first?.verdict, .blocked)
  }

  func testRunnerAbortsOnR2CapAndBlocksRemainingWithoutDelivering() {
    // claude-work cap = 1: the base charge (sender 1 + recipient 1 = 2) breaches it → abort.
    let tight = TurnLedger(caps: [
      .claudeWork: 1, .claudePersonal: 1000, .codexPersonal: 1000, .codexWork: 1000,
    ])
    var delivered: [MessagingAccount] = []
    let result = LiveCanaryRunner.run(
      cells: [canaryCell(.claudeWork), canaryCell(.claudePersonal)], now: clock, ledger: tight
    ) { cell, _ in delivered.append(cell.sender); return ackedOutcome(cell) }

    XCTAssertTrue(result.aborted, "the run aborts rather than break the R2 cap")
    XCTAssertEqual(result.records.first?.verdict, .blocked)
    XCTAssertTrue(result.records.first?.note.contains("R2 cap") ?? false)
    XCTAssertEqual(result.records.last?.verdict, .blocked, "a cell after the abort is blocked-class")
    XCTAssertTrue(delivered.isEmpty, "no delivery is attempted once the cap is hit — no usage spent")
  }

  // MARK: - LiveManifestBuilder (offline): all-accepted → accepted; any non-accepted → blocked, no false pass.

  func testManifestBuilderAcceptsOnlyWhenEveryCellAccepted() throws {
    let accepted = [
      CellRecord(key: CellKey(sender: .claudePersonal, recipient: .claudePersonal, scenario: .idle), verdict: .accepted, note: "ok"),
      CellRecord(key: CellKey(sender: .codexWork, recipient: .codexWork, scenario: .idle), verdict: .accepted, note: "ok"),
    ]
    let manifest = try LiveManifestBuilder.build(
      records: accepted, sourceRevision: String(repeating: "a", count: 40),
      toolVersions: ["proof": "messaging"], usagePlanSHA256: "de3ee54d183f8510be2bb6392fe7c7173ef1da5e90aa0af5a0900fc0b187c5ad",
      startedAt: clock, finishedAt: clock)
    XCTAssertEqual(manifest.result.verdict, .accepted)
    XCTAssertNil(manifest.result.blockedReason)
    XCTAssertEqual(manifest.artifactHashes["usage-plan-sha256"], "de3ee54d183f8510be2bb6392fe7c7173ef1da5e90aa0af5a0900fc0b187c5ad")

    // One blocked cell → the whole manifest is blocked (never a false accepted), reason names the cell.
    let mixed = accepted + [
      CellRecord(key: CellKey(sender: .claudeWork, recipient: .claudeWork, scenario: .idle), verdict: .blocked, note: "no ack"),
    ]
    let blocked = try LiveManifestBuilder.build(
      records: mixed, sourceRevision: String(repeating: "b", count: 40),
      toolVersions: ["proof": "messaging"], usagePlanSHA256: "de3ee54d183f8510be2bb6392fe7c7173ef1da5e90aa0af5a0900fc0b187c5ad",
      startedAt: clock, finishedAt: clock)
    XCTAssertEqual(blocked.result.verdict, .blocked)
    XCTAssertTrue(blocked.result.blockedReason?.contains("claude-work->claude-work[idle]") ?? false)
  }

  // MARK: - Last-gate path guard: drop/workspace paths refused if unsafe (safety-review requirement).

  func testDropAndWorkspacePathsAreGuardedBeforeSpawn() {
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: "/repo", proofHomeRoot: "/proof/root",
      dailyDriverHomes: ["/dd-home/.claude", "/dd-home/.claude-work", "/dd-home/.codex"])
    let labels = ["claude-personal", "codex-work"]

    // Legit paths under the proof-home root are accepted.
    XCTAssertNoThrow(
      try LiveCanaryPaths.validate(
        dropRoot: "/proof/root/drops", workspaceRoot: "/proof/root/workspaces", labels: labels,
        using: guardValidator))

    // A drop root inside a daily-driver home is REFUSED — no session write lands in ~/.claude.
    XCTAssertThrowsError(
      try LiveCanaryPaths.validate(
        dropRoot: "/dd-home/.claude/drops", workspaceRoot: "/proof/root/workspaces", labels: labels,
        using: guardValidator)
    ) { XCTAssertEqual($0 as? AccountMatrixGuardViolation, .dailyDriverHome) }

    // A workspace root inside the repo is REFUSED.
    XCTAssertThrowsError(
      try LiveCanaryPaths.validate(
        dropRoot: "/proof/root/drops", workspaceRoot: "/repo/workspaces", labels: labels,
        using: guardValidator)
    ) { XCTAssertEqual($0 as? AccountMatrixGuardViolation, .insideRepository) }

    // A workspace root outside the proof-home root is REFUSED.
    XCTAssertThrowsError(
      try LiveCanaryPaths.validate(
        dropRoot: "/proof/root/drops", workspaceRoot: "/opt/elsewhere", labels: labels,
        using: guardValidator)
    ) { XCTAssertEqual($0 as? AccountMatrixGuardViolation, .outsideProofHomeRoot) }
  }

  // MARK: - The LIVE canary driver (batch 1: 4 self-pairs, IDLE). Gated OFF in the offline battery.

  /// Authored now for command-orc's safety review; EXECUTES only in a designated live invocation
  /// (COMMANDOS_MESSAGING_LIVE=1) after the safety review + GO. It wires the REAL transports for the four
  /// canary self-pairs (idle), drives them through `LiveCanaryRunner` (R2 ledger + one retry + fold), and
  /// writes the O-12 live `manifest.json`. Version-sensitive live config (CLI paths+hashes, config-home
  /// vars, drop paths, session argv, model, hold/deadline seconds) is read from the environment supplied
  /// at live-prep — the committed harness hardcodes NO CLI flag (spec 362, re-verified on the run date).
  func testLiveCanarySelfPairsIdleWritesManifest() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["COMMANDOS_MESSAGING_LIVE"] == "1",
      "live gate off — the canary runs ONLY in a designated live invocation (O-10), never the offline battery")

    // Pre-run print gate (spec 389): a COMPLETE print AND every account clears the R2 cap.
    let preflight = LiveRunPreflight()
    print(preflight.renderPreRunPrint())
    guard preflight.authorizesLiveLegs() else {
      XCTFail("pre-run print did not authorize live legs (R2 cap not cleared)"); return
    }
    let usagePlanSHA = try XCTUnwrap(
      env["COMMANDOS_USAGE_PLAN_SHA256"], "live run requires the validated usage-plan SHA (O-10)")

    // Load + guard-validate the account matrix (outside the repo, gitignored).
    let matrixPath = try XCTUnwrap(env["COMMANDOS_ACCOUNT_MATRIX"])
    let matrixData = try Data(contentsOf: URL(fileURLWithPath: matrixPath))
    let proofHomeRoot = try XCTUnwrap(env["COMMANDOS_PROOF_HOME_ROOT"])
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: Self.repositoryRoot.path, proofHomeRoot: proofHomeRoot,
      dailyDriverHomes: [NSString("~/.claude").expandingTildeInPath, NSString("~/.claude-work").expandingTildeInPath, NSString("~/.codex").expandingTildeInPath])
    try guardValidator.validate(matrixData: matrixData)
    let entries = try JSONDecoder().decode([AccountMatrixEntry].self, from: matrixData)
    let homeByLabel = Dictionary(uniqueKeysWithValues: entries.map { ($0.label, $0.home) })

    // Phase 2 canary-label allowlist: an env-gated subset (e.g. claude-work only) scopes the run. Unset →
    // all cases (unchanged). An omitted account (e.g. claude-personal near its weekly cap) is excluded from
    // the SAME selection that drives path-validation AND adapter construction below — so it is neither
    // path-validated nor built nor launched. A typo throws (never a silent fall-back to the full matrix).
    let selectedAccounts = try CanaryLabelSelection.selectedAccounts(from: env)

    // Last-gate path guard (safety-review requirement 2026-08-21): the drop/workspace paths are
    // operator-supplied; refuse any that is inside a daily-driver home, inside the repo, or outside the
    // proof-home root BEFORE any spawn — so no session cwd/write can land in ~/.claude etc.
    try LiveCanaryPaths.validate(
      dropRoot: try XCTUnwrap(env["COMMANDOS_DROP_ROOT"]),
      workspaceRoot: try XCTUnwrap(env["COMMANDOS_WORKSPACE_ROOT"]),
      labels: selectedAccounts.map(\.rawValue), using: guardValidator)

    // Build the self-pair cells + their real-transport adapters for the SELECTED accounts; run the canary
    // (idle). The loop iterates `selectedAccounts`, so an excluded account's adapter is never constructed.
    let now = Date()
    let caps = Dictionary(
      uniqueKeysWithValues: selectedAccounts.map { ($0, MatrixPlan().r2Cap(for: $0)) })
    var cells: [LiveCanaryRunner.Cell] = []
    var adapters: [CellKey: any RecipientAdapter] = [:]
    var teardowns: [() -> Void] = []
    for account in selectedAccounts {
      let cell = canaryCell(account)
      cells.append(cell)
      let built = try makeLiveAdapter(
        account: account, home: try XCTUnwrap(homeByLabel[account.rawValue]),
        guardValidator: guardValidator, env: env)
      adapters[cell.key] = built.adapter
      teardowns.append(built.teardown)
    }
    // Identity-validated teardown of EVERY launched session (the fence: signal only harness-launched
    // sessions). Fires at method exit, after the manifest is written — no leaked recipient/sender/
    // app-server processes on the machine.
    defer { for teardown in teardowns { teardown() } }

    let result = LiveCanaryRunner.run(cells: cells, now: now, ledger: TurnLedger(caps: caps)) { cell, _ in
      let payload = DeliveryPayload(envelope: cell.envelope, nonce: UUID())  // fresh nonce per attempt (O-1)
      let target = TargetSessionDescriptor(
        recipientRole: cell.envelope.recipientRole,
        recipientGeneration: cell.envelope.recipientGeneration, homeLabel: cell.recipient.rawValue)
      let deadline = Date().addingTimeInterval(Double(env["COMMANDOS_ACK_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 120))
      return adapters[cell.key]!.deliver(payload, to: target, deadline: deadline, now: { Date() })
    }

    // O-12 LIVE evidence: write manifest.json (never rewritten by later battery runs — validated by hash).
    let manifest = try LiveManifestBuilder.build(
      records: result.records, sourceRevision: try XCTUnwrap(Self.currentGitRevision()),
      toolVersions: Self.liveToolVersions(env: env), usagePlanSHA256: usagePlanSHA,
      startedAt: now, finishedAt: Date())
    try Self.writeLiveManifest(manifest)

    for record in result.records {
      print("CANARY \(LiveManifestBuilder.assertionName(record.key)): \(record.verdict.rawValue) — \(record.note)")
    }
  }

  /// Gate-ON LIVE Codex BUSY self-pairs (O-9 / spec 393). Runs ONLY the 2 Codex accounts, busy: the
  /// recipient starts a pinned multi-step task as its active turn; the harness `turn/steer`s the message
  /// into that live turn; the busy pass requires the O-7 ack AND the DONE marker (active work completed
  /// uncancelled). Claude busy cells are SKIPPED (onboarding-blocked, like the idle ones). Same env +
  /// guards as the idle canary; no CLI flag hardcoded. Writes the O-12 live manifest for the busy cells.
  func testLiveCanaryCodexBusySelfPairs() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["COMMANDOS_MESSAGING_LIVE"] == "1",
      "live gate off — the busy canary runs ONLY in a designated live invocation (O-10)")

    let preflight = LiveRunPreflight()
    print(preflight.renderPreRunPrint())
    guard preflight.authorizesLiveLegs() else {
      XCTFail("pre-run print did not authorize live legs (R2 cap not cleared)"); return
    }
    let usagePlanSHA = try XCTUnwrap(env["COMMANDOS_USAGE_PLAN_SHA256"])

    let matrixPath = try XCTUnwrap(env["COMMANDOS_ACCOUNT_MATRIX"])
    let matrixData = try Data(contentsOf: URL(fileURLWithPath: matrixPath))
    let proofHomeRoot = try XCTUnwrap(env["COMMANDOS_PROOF_HOME_ROOT"])
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: Self.repositoryRoot.path, proofHomeRoot: proofHomeRoot,
      dailyDriverHomes: [NSString("~/.claude").expandingTildeInPath, NSString("~/.claude-work").expandingTildeInPath, NSString("~/.codex").expandingTildeInPath])
    try guardValidator.validate(matrixData: matrixData)
    let entries = try JSONDecoder().decode([AccountMatrixEntry].self, from: matrixData)
    let homeByLabel = Dictionary(uniqueKeysWithValues: entries.map { ($0.label, $0.home) })
    try LiveCanaryPaths.validate(
      dropRoot: try XCTUnwrap(env["COMMANDOS_DROP_ROOT"]),
      workspaceRoot: try XCTUnwrap(env["COMMANDOS_WORKSPACE_ROOT"]),
      labels: MessagingAccount.allCases.map(\.rawValue), using: guardValidator)

    let now = Date()
    let caps = Dictionary(
      uniqueKeysWithValues: MessagingAccount.allCases.map { ($0, MatrixPlan().r2Cap(for: $0)) })
    var cells: [LiveCanaryRunner.Cell] = []
    var adapters: [CellKey: any RecipientAdapter] = [:]
    var teardowns: [() -> Void] = []
    for account in MessagingAccount.allCases where account.provider == "codex" {
      let cell = codexBusyCell(account)
      cells.append(cell)
      let built = try makeLiveCodexBusyAdapter(
        account: account, home: try XCTUnwrap(homeByLabel[account.rawValue]),
        guardValidator: guardValidator, env: env)
      adapters[cell.key] = built.adapter
      teardowns.append(built.teardown)
    }
    defer { for teardown in teardowns { teardown() } }

    let result = LiveCanaryRunner.run(cells: cells, now: now, ledger: TurnLedger(caps: caps)) { cell, _ in
      let payload = DeliveryPayload(envelope: cell.envelope, nonce: UUID())
      let target = TargetSessionDescriptor(
        recipientRole: cell.envelope.recipientRole,
        recipientGeneration: cell.envelope.recipientGeneration, homeLabel: cell.recipient.rawValue)
      let deadline = Date().addingTimeInterval(Double(env["COMMANDOS_ACK_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 180))
      return adapters[cell.key]!.deliver(payload, to: target, deadline: deadline, now: { Date() })
    }

    let manifest = try LiveManifestBuilder.build(
      records: result.records, sourceRevision: try XCTUnwrap(Self.currentGitRevision()),
      toolVersions: Self.liveToolVersions(env: env), usagePlanSHA256: usagePlanSHA,
      startedAt: now, finishedAt: Date())
    try Self.writeLiveManifest(manifest)
    for record in result.records {
      print("CANARY-BUSY \(LiveManifestBuilder.assertionName(record.key)): \(record.verdict.rawValue) — \(record.note)")
    }
  }

  /// Gate-ON LIVE (Claude, cross-session) BUSY self-pair (O-8 required leg; O-9 queue-drain). Runs ONLY
  /// claude-work (claude-personal is EXCLUDED — headroom). The recipient is made busy with a pinned per-cell
  /// task; the sender delivers via official `SendMessage`; the queued message drains at the recipient's next
  /// tool-call round. A busy pass needs the O-7 ack AND the FRESH per-cell DONE. This is the ONLY live proof
  /// of the (Claude, cross-session) busy boundary (O-8). Same env + guards as the canary; STOP-gated. Writes
  /// the O-12 live manifest for the busy self-pair cell.
  func testLiveCanaryClaudeBusySelfPair() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["COMMANDOS_MESSAGING_LIVE"] == "1",
      "live gate off — the claude cross-session busy self-pair runs ONLY in a designated live invocation (O-10)")

    let preflight = LiveRunPreflight()
    print(preflight.renderPreRunPrint())
    guard preflight.authorizesLiveLegs() else {
      XCTFail("pre-run print did not authorize live legs (R2 cap not cleared)"); return
    }
    let usagePlanSHA = try XCTUnwrap(env["COMMANDOS_USAGE_PLAN_SHA256"])

    let matrixPath = try XCTUnwrap(env["COMMANDOS_ACCOUNT_MATRIX"])
    let matrixData = try Data(contentsOf: URL(fileURLWithPath: matrixPath))
    let proofHomeRoot = try XCTUnwrap(env["COMMANDOS_PROOF_HOME_ROOT"])
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: Self.repositoryRoot.path, proofHomeRoot: proofHomeRoot,
      dailyDriverHomes: [NSString("~/.claude").expandingTildeInPath, NSString("~/.claude-work").expandingTildeInPath, NSString("~/.codex").expandingTildeInPath])
    try guardValidator.validate(matrixData: matrixData)
    let entries = try JSONDecoder().decode([AccountMatrixEntry].self, from: matrixData)
    let homeByLabel = Dictionary(uniqueKeysWithValues: entries.map { ($0.label, $0.home) })
    try LiveCanaryPaths.validate(
      dropRoot: try XCTUnwrap(env["COMMANDOS_DROP_ROOT"]),
      workspaceRoot: try XCTUnwrap(env["COMMANDOS_WORKSPACE_ROOT"]),
      labels: MessagingAccount.allCases.map(\.rawValue), using: guardValidator)

    let now = Date()
    let caps = Dictionary(
      uniqueKeysWithValues: MessagingAccount.allCases.map { ($0, MatrixPlan().r2Cap(for: $0)) })
    var cells: [LiveCanaryRunner.Cell] = []
    var adapters: [CellKey: any RecipientAdapter] = [:]
    var teardowns: [() -> Void] = []
    // claude-work ONLY (the O-8 required cross-session busy leg); claude-personal EXCLUDED (headroom). The
    // busy self-pair cell (sender==recipient, .busy) is `codexBusyCell` — a provider-agnostic busy self-pair
    // factory, reused here for the claude account.
    for account in MessagingAccount.allCases where account == .claudeWork {
      let cell = codexBusyCell(account)
      cells.append(cell)
      let built = try makeLiveClaudeCrossSessionBusyAdapter(
        account: account, home: try XCTUnwrap(homeByLabel[account.rawValue]),
        messageID: cell.envelope.messageID, guardValidator: guardValidator, env: env)
      adapters[cell.key] = built.adapter
      teardowns.append(built.teardown)
    }
    defer { for teardown in teardowns { teardown() } }

    let result = LiveCanaryRunner.run(cells: cells, now: now, ledger: TurnLedger(caps: caps)) { cell, _ in
      let payload = DeliveryPayload(envelope: cell.envelope, nonce: UUID())
      let target = TargetSessionDescriptor(
        recipientRole: cell.envelope.recipientRole,
        recipientGeneration: cell.envelope.recipientGeneration, homeLabel: cell.recipient.rawValue)
      let deadline = Date().addingTimeInterval(Double(env["COMMANDOS_ACK_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 180))
      return adapters[cell.key]!.deliver(payload, to: target, deadline: deadline, now: { Date() })
    }

    let manifest = try LiveManifestBuilder.build(
      records: result.records, sourceRevision: try XCTUnwrap(Self.currentGitRevision()),
      toolVersions: Self.liveToolVersions(env: env), usagePlanSHA256: usagePlanSHA,
      startedAt: now, finishedAt: Date())
    try Self.writeLiveManifest(manifest)
    for record in result.records {
      print("CANARY-CLAUDE-XSESSION-BUSY \(LiveManifestBuilder.assertionName(record.key)): \(record.verdict.rawValue) — \(record.note)")
    }
  }

  /// Gate-ON LIVE cross-pair legs — CODEX-recipient cross cells (idle) among the 3 HEALTHY bulk accounts
  /// {claude-work, codex-personal, codex-work}; claude-personal is EXCLUDED from the bulk. Each cell:
  /// its SENDER originates its envelope to a per-sender outbox (O-1, consolidated: ONE sender session per
  /// account writes all its cells), then the HARNESS routes the ORIGINATED envelope to the Codex
  /// recipient via the app-server (no SendMessage). Verdict via the SAME `SenderOriginationRouter.
  /// deliverOutcome` + `LiveCanaryRunner` R2 ledger the offline tests exercise. Claude-recipient cross
  /// cells (prompt-boundary) and busy cells are later stages. Same env/guards as the canary; STOP-gated.
  func testLiveCrossPairsCodexRecipientIdle() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["COMMANDOS_MESSAGING_LIVE"] == "1",
      "live gate off — the cross-pair live legs run ONLY in a designated live invocation (O-10)")
    try runCodexRecipientCrossLive(
      scenario: .idle, senderTurnsPerCell: TurnCost.idleSender, recipientTurns: TurnCost.idleRecipient,
      buildAdapters: buildIdleAdaptersPerRecipient, printPrefix: "CROSS", env: env)
  }

  /// Gate-ON LIVE cross-pair BUSY legs — CODEX-recipient cross cells. Reuses the PROVEN codex busy
  /// machinery (turn/start pinned task → turn/steer the ROUTED message → PASS needs the O-7 ack AND the
  /// DONE marker: delivery at a safe boundary of live, uncancelled work). Origination is identical to
  /// idle; only the recipient adapter (PER-CELL busy disposition + per-messageID DONE marker) and the
  /// recipient turn cost differ. Each busy cell gets its OWN codex session + busyDir/DONE keyed by
  /// messageID, so a cell passes ONLY if ITS OWN steered task completed uncancelled (no shared/stale
  /// DONE — the 2026-08-22 false-pass this closes). STOP-gated; claude-recipient cross-busy is a B2 stage.
  func testLiveCrossPairsCodexRecipientBusy() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["COMMANDOS_MESSAGING_LIVE"] == "1",
      "live gate off — the cross-pair busy legs run ONLY in a designated live invocation (O-10)")
    try runCodexRecipientCrossLive(
      scenario: .busy, senderTurnsPerCell: TurnCost.busySender, recipientTurns: TurnCost.busyRecipient,
      buildAdapters: buildBusyAdaptersPerCell, printPrefix: "CROSS-BUSY", env: env)
  }

  /// Gate-ON LIVE cross-pair legs — CLAUDE-recipient cross cells (day-2): CP→CW, CX→CW (codex senders →
  /// claude-work recipient) via the prompt-boundary adapter (O-3). claude-work is the recipient (healthy);
  /// claude-personal is EXCLUDED. Reuses the shared origination + R2 machinery; the recipient adapter is
  /// prompt-boundary (idle). Adds the gate-(ii) recipient-level duplicate-receipt audit. STOP-gated.
  func testLiveCrossPairsClaudeRecipientIdle() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["COMMANDOS_MESSAGING_LIVE"] == "1",
      "live gate off — the cross-pair live legs run ONLY in a designated live invocation (O-10)")
    try runClaudeRecipientCrossLive(
      scenario: .idle, senderTurnsPerCell: TurnCost.idleSender, recipientTurns: TurnCost.idleRecipient,
      buildAdapters: buildClaudeIdleAdaptersPerCell, printPrefix: "CROSS-CLAUDE", env: env)
  }

  /// Gate-ON LIVE cross-pair BUSY legs — CLAUDE-recipient cross cells (day-2, O-9 HOLD-then-deliver). The
  /// recipient runs a pinned per-cell task (claude-work receives BOTH CP→CW and CX→CW → per-cell DONE keyed
  /// by messageID from the start); the message is HELD and delivered at the post-task idle boundary; a busy
  /// PASS needs the O-7 ack AND the fresh per-cell DONE. STOP-gated.
  func testLiveCrossPairsClaudeRecipientBusy() throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      env["COMMANDOS_MESSAGING_LIVE"] == "1",
      "live gate off — the cross-pair busy legs run ONLY in a designated live invocation (O-10)")
    try runClaudeRecipientCrossLive(
      scenario: .busy, senderTurnsPerCell: TurnCost.busySender, recipientTurns: TurnCost.busyRecipient,
      buildAdapters: buildBusyAdaptersPerCell, printPrefix: "CROSS-CLAUDE-BUSY", env: env)
  }

  /// The CLAUDE-recipient cross-pair live driver (day-2). Deliberately a SEPARATE copy of
  /// `runCodexRecipientCrossLive` — the proven day-1 codex driver stays BYTE-UNCHANGED (codex-byte-unchanged
  /// requirement). Differences: (1) the recipient filter is `claude`; (2) gate-(ii) — each claude recipient's
  /// ack drop is snapshotted BEFORE delivery, `AckDropAudit`ed AFTER, and `RecipientAuditWiring` downgrades
  /// ALL that recipient's cells on any duplicate/rogue receipt. Origination, R2 pre-charge, LiveCanaryRunner,
  /// and the manifest are the SAME shared helpers. LIVE ONLY.
  private func runClaudeRecipientCrossLive(
    scenario: CellScenario, senderTurnsPerCell: Int, recipientTurns: Int,
    buildAdapters: (
      _ clearedCells: [MatrixCell], _ payloadByCell: [CellKey: DeliveryPayload], _ scenario: CellScenario,
      _ homeByLabel: [String: String], _ guardValidator: AccountMatrixGuard, _ env: [String: String]
    ) throws -> (resolve: (CellKey) -> any RecipientAdapter, teardowns: [() -> Void]),
    printPrefix: String, env: [String: String]
  ) throws {
    let preflight = LiveRunPreflight()
    print(preflight.renderPreRunPrint())
    guard preflight.authorizesLiveLegs() else {
      XCTFail("pre-run print did not authorize live legs (R2 cap not cleared)"); return
    }
    let usagePlanSHA = try XCTUnwrap(env["COMMANDOS_USAGE_PLAN_SHA256"])

    let matrixPath = try XCTUnwrap(env["COMMANDOS_ACCOUNT_MATRIX"])
    let matrixData = try Data(contentsOf: URL(fileURLWithPath: matrixPath))
    let proofHomeRoot = try XCTUnwrap(env["COMMANDOS_PROOF_HOME_ROOT"])
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: Self.repositoryRoot.path, proofHomeRoot: proofHomeRoot,
      dailyDriverHomes: [
        NSString("~/.claude").expandingTildeInPath, NSString("~/.claude-work").expandingTildeInPath,
        NSString("~/.codex").expandingTildeInPath,
      ])
    try guardValidator.validate(matrixData: matrixData)
    let entries = try JSONDecoder().decode([AccountMatrixEntry].self, from: matrixData)
    let homeByLabel = Dictionary(uniqueKeysWithValues: entries.map { ($0.label, $0.home) })

    let bulk: [MessagingAccount] = [.claudeWork, .codexPersonal, .codexWork]
    // Day-2: CLAUDE recipients only. claude-personal is EXCLUDED (not in `bulk`), so no claude-personal cell.
    let crossCells = BulkMatrix.crossDirections(among: bulk).filter { $0.recipient.provider == "claude" }
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let workspaceRoot = try Self.req(env, "COMMANDOS_WORKSPACE_ROOT")
    try LiveCanaryPaths.validate(
      dropRoot: dropRoot, workspaceRoot: workspaceRoot, labels: bulk.map(\.rawValue),
      using: guardValidator)

    let now = Date()
    var payloadByCell: [CellKey: DeliveryPayload] = [:]
    for cell in crossCells {
      let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
      payloadByCell[key] = DeliveryPayload(
        envelope: makeCrossEnvelope(sender: cell.sender, recipient: cell.recipient), nonce: UUID())
    }

    let caps = Dictionary(uniqueKeysWithValues: bulk.map { ($0, MatrixPlan().r2Cap(for: $0)) })
    let precharge = OriginationPrecharge.precharge(
      cells: crossCells, scenario: scenario, senderTurnsPerCell: senderTurnsPerCell,
      ledger: TurnLedger(caps: caps))
    let clearedCells = crossCells.filter { precharge.clearedSenders.contains($0.sender) }

    var teardowns: [() -> Void] = []
    defer { for teardown in teardowns.reversed() { teardown() } }

    for sender in MessagingAccount.allCases
    where precharge.clearedSenders.contains(sender) && clearedCells.contains(where: { $0.sender == sender }) {
      let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: sender.rawValue)
      try? FileManager.default.removeItem(atPath: outbox.directory)
      let payloads = clearedCells.filter { $0.sender == sender }.map {
        payloadByCell[CellKey(sender: $0.sender, recipient: $0.recipient, scenario: scenario)]!
      }
      let built = try makeLiveCrossSender(
        account: sender, home: try XCTUnwrap(homeByLabel[sender.rawValue]),
        guardValidator: guardValidator, env: env)
      teardowns.append(built.teardown)
      try built.originator.originate(payloads, to: outbox)
    }

    // GATE (ii) — snapshot each claude recipient's ack drop BEFORE delivery (baseline for stale scoping).
    let recipients = Set(clearedCells.map { $0.recipient })
    var priorAckByRecipient: [MessagingAccount: Set<String>] = [:]
    for recipient in recipients {
      let names = (try? FileManager.default.contentsOfDirectory(
        atPath: "\(dropRoot)/ack-drop/\(recipient.rawValue)")) ?? []
      priorAckByRecipient[recipient] = Set(names.filter { $0.hasSuffix(".ack.json") })
    }

    let (resolveAdapter, adapterTeardowns) = try buildAdapters(
      clearedCells, payloadByCell, scenario, homeByLabel, guardValidator, env)
    teardowns.append(contentsOf: adapterTeardowns)

    let cells = clearedCells.map { cell -> LiveCanaryRunner.Cell in
      let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
      return LiveCanaryRunner.Cell(
        key: key, envelope: payloadByCell[key]!.envelope, sender: cell.sender, recipient: cell.recipient,
        baseSenderTurns: 0, baseRecipientTurns: recipientTurns,
        retrySenderTurns: 0, retryRecipientTurns: TurnCost.retryRecipient)
    }
    let ackSeconds = Double(env["COMMANDOS_ACK_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 180)
    let result = LiveCanaryRunner.run(cells: cells, now: now, ledger: precharge.ledger) { cell, _ in
      let plan = CrossCellPlan(
        key: cell.key, payload: payloadByCell[cell.key]!,
        target: TargetSessionDescriptor(
          recipientRole: cell.recipient.rawValue, recipientGeneration: cell.envelope.recipientGeneration,
          homeLabel: cell.recipient.rawValue),
        adapter: resolveAdapter(cell.key))
      let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: cell.sender.rawValue)
      return SenderOriginationRouter.deliverOutcome(
        plan: plan, outbox: outbox, deadline: Date().addingTimeInterval(ackSeconds), now: { Date() })
    }

    // GATE (ii) — audit each claude recipient AFTER delivery; a violation downgrades ALL its cells.
    var violationsByRecipient: [MessagingAccount: [AckDropAudit.Violation]] = [:]
    for recipient in recipients {
      let expected = Set(
        clearedCells.filter { $0.recipient == recipient }.map {
          payloadByCell[CellKey(sender: $0.sender, recipient: $0.recipient, scenario: scenario)]!
            .envelope.messageID
        })
      let violations = AckDropAudit.audit(
        ackDropDirectory: "\(dropRoot)/ack-drop/\(recipient.rawValue)", expectedMessageIDs: expected,
        priorAckFiles: priorAckByRecipient[recipient] ?? [])
      if !violations.isEmpty { violationsByRecipient[recipient] = violations }
    }
    let guardedRecords = RecipientAuditWiring.apply(
      records: result.records, violationsByRecipient: violationsByRecipient)

    let allRecords = precharge.blockedRecords + guardedRecords
    let manifest = try LiveManifestBuilder.build(
      records: allRecords, sourceRevision: try XCTUnwrap(Self.currentGitRevision()),
      toolVersions: Self.liveToolVersions(env: env), usagePlanSHA256: usagePlanSHA,
      startedAt: now, finishedAt: Date())
    try Self.writeLiveManifest(manifest)
    for record in allRecords {
      print("\(printPrefix) \(LiveManifestBuilder.assertionName(record.key)): \(record.verdict.rawValue) — \(record.note)")
    }
  }

  /// The SHARED cross-pair live driver (idle + busy — one reviewed path). Pre-charges origination,
  /// launches ONLY cleared senders (consolidated), builds one recipient adapter per recipient via
  /// `makeRecipientAdapter`, routes each cleared cell through `SenderOriginationRouter.deliverOutcome` +
  /// the R2 ledger (sender turns ZERO — charged at pre-charge), and writes the O-12 live manifest. Only
  /// the scenario, turn costs, recipient-adapter factory, and print prefix vary between idle and busy.
  private func runCodexRecipientCrossLive(
    scenario: CellScenario, senderTurnsPerCell: Int, recipientTurns: Int,
    buildAdapters: (
      _ clearedCells: [MatrixCell], _ payloadByCell: [CellKey: DeliveryPayload], _ scenario: CellScenario,
      _ homeByLabel: [String: String], _ guardValidator: AccountMatrixGuard, _ env: [String: String]
    ) throws -> (resolve: (CellKey) -> any RecipientAdapter, teardowns: [() -> Void]),
    printPrefix: String, env: [String: String]
  ) throws {
    let preflight = LiveRunPreflight()
    print(preflight.renderPreRunPrint())
    guard preflight.authorizesLiveLegs() else {
      XCTFail("pre-run print did not authorize live legs (R2 cap not cleared)"); return
    }
    let usagePlanSHA = try XCTUnwrap(env["COMMANDOS_USAGE_PLAN_SHA256"])

    let matrixPath = try XCTUnwrap(env["COMMANDOS_ACCOUNT_MATRIX"])
    let matrixData = try Data(contentsOf: URL(fileURLWithPath: matrixPath))
    let proofHomeRoot = try XCTUnwrap(env["COMMANDOS_PROOF_HOME_ROOT"])
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: Self.repositoryRoot.path, proofHomeRoot: proofHomeRoot,
      dailyDriverHomes: [
        NSString("~/.claude").expandingTildeInPath, NSString("~/.claude-work").expandingTildeInPath,
        NSString("~/.codex").expandingTildeInPath,
      ])
    try guardValidator.validate(matrixData: matrixData)
    let entries = try JSONDecoder().decode([AccountMatrixEntry].self, from: matrixData)
    let homeByLabel = Dictionary(uniqueKeysWithValues: entries.map { ($0.label, $0.home) })

    // The 3 HEALTHY bulk accounts; claude-personal is NEVER constructed here.
    let bulk: [MessagingAccount] = [.claudeWork, .codexPersonal, .codexWork]
    let crossCells = BulkMatrix.crossDirections(among: bulk).filter { $0.recipient.provider == "codex" }
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let workspaceRoot = try Self.req(env, "COMMANDOS_WORKSPACE_ROOT")
    try LiveCanaryPaths.validate(
      dropRoot: dropRoot, workspaceRoot: workspaceRoot, labels: bulk.map(\.rawValue),
      using: guardValidator)

    let now = Date()
    var payloadByCell: [CellKey: DeliveryPayload] = [:]
    for cell in crossCells {
      let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
      payloadByCell[key] = DeliveryPayload(
        envelope: makeCrossEnvelope(sender: cell.sender, recipient: cell.recipient), nonce: UUID())
    }

    // R2 PRE-CHARGE (before ANY spawn): a sender that would breach its cap is WITHHELD (cells blocked, no
    // launch) — origination under the SAME ledger-abort as delivery.
    let caps = Dictionary(uniqueKeysWithValues: bulk.map { ($0, MatrixPlan().r2Cap(for: $0)) })
    let precharge = OriginationPrecharge.precharge(
      cells: crossCells, scenario: scenario, senderTurnsPerCell: senderTurnsPerCell,
      ledger: TurnLedger(caps: caps))
    let clearedCells = crossCells.filter { precharge.clearedSenders.contains($0.sender) }

    var teardowns: [() -> Void] = []
    defer { for teardown in teardowns.reversed() { teardown() } }

    // 1. Consolidated origination: ONE sender session per CLEARED account writes its cells' outboxes.
    for sender in MessagingAccount.allCases
    where precharge.clearedSenders.contains(sender) && clearedCells.contains(where: { $0.sender == sender }) {
      let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: sender.rawValue)
      try? FileManager.default.removeItem(atPath: outbox.directory)
      let payloads = clearedCells.filter { $0.sender == sender }.map {
        payloadByCell[CellKey(sender: $0.sender, recipient: $0.recipient, scenario: scenario)]!
      }
      let built = try makeLiveCrossSender(
        account: sender, home: try XCTUnwrap(homeByLabel[sender.rawValue]),
        guardValidator: guardValidator, env: env)
      teardowns.append(built.teardown)
      try built.originator.originate(payloads, to: outbox)
    }

    // 2. Recipient adapters via the scenario's builder (idle: one per recipient; busy: one PER CELL with a
    // per-messageID DONE, so each cell's uncancelled-work proof is independent — no shared/stale marker).
    let (resolveAdapter, adapterTeardowns) = try buildAdapters(
      clearedCells, payloadByCell, scenario, homeByLabel, guardValidator, env)
    teardowns.append(contentsOf: adapterTeardowns)

    // 3. Route each CLEARED cell through the R2 ledger. Sender turns ZERO (charged at pre-charge; a cross
    // retry re-routes the same originated envelope, no new sender launch) — recipient turns only.
    let cells = clearedCells.map { cell -> LiveCanaryRunner.Cell in
      let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
      return LiveCanaryRunner.Cell(
        key: key, envelope: payloadByCell[key]!.envelope, sender: cell.sender, recipient: cell.recipient,
        baseSenderTurns: 0, baseRecipientTurns: recipientTurns,
        retrySenderTurns: 0, retryRecipientTurns: TurnCost.retryRecipient)
    }
    let ackSeconds = Double(env["COMMANDOS_ACK_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 180)
    let result = LiveCanaryRunner.run(cells: cells, now: now, ledger: precharge.ledger) { cell, _ in
      let plan = CrossCellPlan(
        key: cell.key, payload: payloadByCell[cell.key]!,
        target: TargetSessionDescriptor(
          recipientRole: cell.recipient.rawValue, recipientGeneration: cell.envelope.recipientGeneration,
          homeLabel: cell.recipient.rawValue),
        adapter: resolveAdapter(cell.key))
      let outbox = SenderOutbox(dropRoot: dropRoot, senderLabel: cell.sender.rawValue)
      return SenderOriginationRouter.deliverOutcome(
        plan: plan, outbox: outbox, deadline: Date().addingTimeInterval(ackSeconds), now: { Date() })
    }

    // Withheld senders' cells (pre-charge blocked, never launched) + the delivery records.
    let allRecords = precharge.blockedRecords + result.records
    let manifest = try LiveManifestBuilder.build(
      records: allRecords, sourceRevision: try XCTUnwrap(Self.currentGitRevision()),
      toolVersions: Self.liveToolVersions(env: env), usagePlanSHA256: usagePlanSHA,
      startedAt: now, finishedAt: Date())
    try Self.writeLiveManifest(manifest)
    for record in allRecords {
      print("\(printPrefix) \(LiveManifestBuilder.assertionName(record.key)): \(record.verdict.rawValue) — \(record.note)")
    }
  }

  // MARK: - Fixtures

  private let clock = Date(timeIntervalSince1970: 3000)

  private func makeCrossEnvelope(sender: MessagingAccount, recipient: MessagingAccount) -> MessageEnvelope {
    MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: sender.rawValue, recipientRole: recipient.rawValue,
      recipientGeneration: 1, createdAt: Date(), expiresAt: nil, idempotencyKey: UUID(),
      body: "COMMANDOS-MSG cross")
  }

  private func codexBusyCell(_ account: MessagingAccount) -> LiveCanaryRunner.Cell {
    LiveCanaryRunner.Cell(
      key: CellKey(sender: account, recipient: account, scenario: .busy),
      envelope: makeEnvelope(), sender: account, recipient: account,
      baseSenderTurns: TurnCost.busySender, baseRecipientTurns: TurnCost.busyRecipient,
      retrySenderTurns: TurnCost.retrySender, retryRecipientTurns: TurnCost.retryRecipient)
  }

  private func canaryCell(_ account: MessagingAccount) -> LiveCanaryRunner.Cell {
    LiveCanaryRunner.Cell(
      key: CellKey(sender: account, recipient: account, scenario: .idle),
      envelope: makeEnvelope(), sender: account, recipient: account,
      baseSenderTurns: TurnCost.idleSender, baseRecipientTurns: TurnCost.idleRecipient,
      retrySenderTurns: TurnCost.retrySender, retryRecipientTurns: TurnCost.retryRecipient)
  }

  private func generousLedger() -> TurnLedger {
    TurnLedger(caps: Dictionary(uniqueKeysWithValues: MessagingAccount.allCases.map { ($0, 1000) }))
  }

  private func ackedOutcome(_ cell: LiveCanaryRunner.Cell) -> AdapterOutcome {
    let ack = AcknowledgementRecord(
      messageID: cell.envelope.messageID, nonce: UUID(),
      recipientGeneration: cell.envelope.recipientGeneration)
    return .acknowledged(ack, receivedAt: clock, ackAt: clock)
  }

  private func makeEnvelope() -> MessageEnvelope {
    MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "orchestrator", recipientRole: "executor",
      recipientGeneration: 1, createdAt: Date(timeIntervalSince1970: 1000), expiresAt: nil,
      idempotencyKey: UUID(), body: "COMMANDOS-MSG: hi")
  }

  // MARK: - LIVE wiring (executes only under COMMANDOS_MESSAGING_LIVE=1; nothing here runs offline)

  /// Construct the real-transport adapter for one self-pair account. Claude → cross-session
  /// (`ClaudeCrossSessionLiveTransport` in the seeded workspace, hook-drop readiness); Codex → app-server
  /// (`CodexAppServerLiveTransport`). All version-sensitive values come from the live-prep environment.
  private func makeLiveAdapter(
    account: MessagingAccount, home: String, guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (adapter: any RecipientAdapter, teardown: () -> Void) {
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let realHome = try Self.req(env, "HOME")
    let label = account.rawValue
    let ackReader = LiveAckDropReader(ackDropDirectory: "\(dropRoot)/ack-drop/\(label)")
    let readySeconds = Double(env["COMMANDOS_READY_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 60)
    let turnSeconds = Double(env["COMMANDOS_TURN_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 60)

    switch account.provider {
    case "claude":
      let cli = try Self.req(env, "COMMANDOS_CLAUDE_CLI")
      let sha = try Self.req(env, "COMMANDOS_CLAUDE_CLI_SHA256")
      let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"
      let hookDrop = "\(dropRoot)/hook-drop/\(label)/signals.tsv"
      let outbox = "\(dropRoot)/outbox/\(label)"
      let recipientArgv = try Self.jsonArray(env, "COMMANDOS_CLAUDE_RECIPIENT_ARGV")
      let senderPrefix = try Self.jsonArray(env, "COMMANDOS_CLAUDE_SENDER_ARGV_PREFIX")
      let launcher = GuardedSessionLauncher(
        provider: "claude", executablePath: cli, expectedExecutableSHA256: sha,
        configHomeVariable: "CLAUDE_CONFIG_DIR", proofHome: home, realHome: realHome,
        guardValidator: guardValidator)
      let transport = ClaudeCrossSessionLiveTransport(
        recipientLauncher: launcher, senderLauncher: launcher, ackReader: ackReader,
        recipientArguments: recipientArgv,
        senderArguments: { payload in senderPrefix + [Self.sendInstruction(payload, outbox: outbox)] },
        recipientReady: { anchor in HookDropSignals.recipientHasStarted(hookDropPath: hookDrop, notBefore: anchor) },
        readyDeadline: { Date().addingTimeInterval(readySeconds) },
        workingDirectory: workspace, extraEnvironment: ["COMMANDOS_HOOK_DROP": hookDrop])
      return (ClaudeCrossSessionAdapter(transport: transport), { transport.teardown() })

    case "codex":
      let node = try Self.req(env, "COMMANDOS_CODEX_NODE")
      let js = try Self.req(env, "COMMANDOS_CODEX_JS")
      let sha = try Self.req(env, "COMMANDOS_CODEX_JS_SHA256")
      // The guard hash-binds the codex.js CLI (the real binary); node is the runner.
      let launcher = GuardedSessionLauncher(
        provider: "codex", executablePath: js, expectedExecutableSHA256: sha,
        configHomeVariable: "CODEX_HOME", proofHome: home, realHome: realHome,
        guardValidator: guardValidator)
      let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"
      let client = CodexAppServerClient(launcher: launcher, nodeExecutable: node, codexJSPath: js)
      try client.start()  // initialize handshake only — account/protocol level, no model turn.
      let transport = CodexAppServerLiveTransport(
        client: client, ackReader: ackReader, turnDeadline: { Date().addingTimeInterval(turnSeconds) },
        workspaceDirectory: workspace, model: env["COMMANDOS_CODEX_MODEL"])
      return (CodexAppServerAdapter(transport: transport, disposition: .idle), { client.terminate() })

    default:
      throw LiveWiringError.unknownProvider(account.provider)
    }
  }

  /// Construct the real Codex BUSY adapter (O-9): the app-server transport with a DONE-marker path, driven
  /// by a `.busy` disposition — start the pinned multi-step task as the active turn, then steer the message
  /// into it. Busy artifacts live under the recipient's ack-drop writable root and are cleaned so the DONE
  /// marker proves THIS run's uncancelled completion. LIVE ONLY.
  private func makeLiveCodexBusyAdapter(
    account: MessagingAccount, home: String, guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (adapter: any RecipientAdapter, teardown: () -> Void) {
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let realHome = try Self.req(env, "HOME")
    let label = account.rawValue
    let ackReader = LiveAckDropReader(ackDropDirectory: "\(dropRoot)/ack-drop/\(label)")
    let turnSeconds = Double(env["COMMANDOS_TURN_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 60)
    let node = try Self.req(env, "COMMANDOS_CODEX_NODE")
    let js = try Self.req(env, "COMMANDOS_CODEX_JS")
    let sha = try Self.req(env, "COMMANDOS_CODEX_JS_SHA256")
    let launcher = GuardedSessionLauncher(
      provider: "codex", executablePath: js, expectedExecutableSHA256: sha,
      configHomeVariable: "CODEX_HOME", proofHome: home, realHome: realHome, guardValidator: guardValidator)
    let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"

    let busyDir = "\(dropRoot)/ack-drop/\(label)/busy"
    try? FileManager.default.removeItem(atPath: busyDir)
    try FileManager.default.createDirectory(atPath: busyDir, withIntermediateDirectories: true)
    let doneMarker = "\(busyDir)/DONE"
    let steps = env["COMMANDOS_BUSY_STEPS"].flatMap { Int($0) } ?? 3
    let holdSeconds = env["COMMANDOS_BUSY_HOLD_SECONDS"].flatMap { Int($0) } ?? 2
    let injectDelay = Double(env["COMMANDOS_BUSY_INJECT_DELAY_SECONDS"].flatMap { Int($0) } ?? 3)
    let taskPrompt = CommandOSMessage.codexBusyTask(
      stepDirectory: busyDir, doneMarkerPath: doneMarker, steps: steps, holdSeconds: holdSeconds)

    let client = CodexAppServerClient(launcher: launcher, nodeExecutable: node, codexJSPath: js)
    try client.start()
    let transport = CodexAppServerLiveTransport(
      client: client, ackReader: ackReader, turnDeadline: { Date().addingTimeInterval(turnSeconds) },
      workspaceDirectory: workspace, model: env["COMMANDOS_CODEX_MODEL"], doneMarkerPath: doneMarker)
    let adapter = CodexAppServerAdapter(
      transport: transport, disposition: .busy(taskPrompt: taskPrompt, injectDelay: injectDelay),
      requiresDoneMarker: true)
    return (adapter, { client.terminate() })
  }

  /// Construct the real (Claude, cross-session) BUSY self-pair adapter (O-8 required leg; O-9 queue-drain).
  /// TWO live Claude sessions in the SAME proof home: the RECIPIENT is launched idle+discoverable, made BUSY
  /// with a pinned per-cell task, then the SENDER delivers via official `SendMessage` — the message QUEUES
  /// while the recipient works and DRAINS at its next tool-call round (the documented safe boundary, O-9).
  /// The busy pass needs the O-7 ack AND a FRESH per-cell DONE (keyed by messageID under the recipient's
  /// ack-drop writable root, CrossBusy; anchored to task-start). Readiness is launch-anchored (the migrated
  /// HookDropSignals seam). The sender uses `SendMessage` as its transport — NOT the cross-sender no-SendMessage
  /// variant (that is for cross-origination senders only). LIVE ONLY; claude-work only.
  ///
  /// LIVE-UNVERIFIED bits to confirm on the canary day (like Gap B/C were): (1) the injected task actually
  /// makes the recipient busy (a running turn) when the sender delivers; (2) the official SendMessage QUEUES
  /// mid-task and DRAINS at the next tool-call round (O-9) rather than being dropped or delivered only at
  /// idle; (3) the recipient acks the drained message WITHOUT abandoning the DONE marker.
  private func makeLiveClaudeCrossSessionBusyAdapter(
    account: MessagingAccount, home: String, messageID: UUID, guardValidator: AccountMatrixGuard,
    env: [String: String]
  ) throws -> (adapter: any RecipientAdapter, teardown: () -> Void) {
    guard account.provider == "claude" else { throw LiveWiringError.unknownProvider(account.provider) }
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let realHome = try Self.req(env, "HOME")
    let label = account.rawValue
    let ackReader = LiveAckDropReader(ackDropDirectory: "\(dropRoot)/ack-drop/\(label)")
    let readySeconds = Double(env["COMMANDOS_READY_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 90)
    let cli = try Self.req(env, "COMMANDOS_CLAUDE_CLI")
    let sha = try Self.req(env, "COMMANDOS_CLAUDE_CLI_SHA256")
    let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"
    let hookDrop = "\(dropRoot)/hook-drop/\(label)/signals.tsv"
    let outbox = "\(dropRoot)/outbox/\(label)"
    let recipientArgv = try Self.jsonArray(env, "COMMANDOS_CLAUDE_RECIPIENT_ARGV")
    let senderPrefix = try Self.jsonArray(env, "COMMANDOS_CLAUDE_SENDER_ARGV_PREFIX")
    let launcher = GuardedSessionLauncher(
      provider: "claude", executablePath: cli, expectedExecutableSHA256: sha,
      configHomeVariable: "CLAUDE_CONFIG_DIR", proofHome: home, realHome: realHome,
      guardValidator: guardValidator)

    // Per-cell busy dir + DONE keyed by messageID under the recipient's ack-drop writable root (CrossBusy).
    // Clean it so a prior run's marker cannot masquerade as this cell's uncancelled-work proof.
    let busyDir = CrossBusy.busyDirectory(dropRoot: dropRoot, recipientLabel: label, messageID: messageID)
    try? FileManager.default.removeItem(atPath: busyDir)
    try FileManager.default.createDirectory(atPath: busyDir, withIntermediateDirectories: true)
    let doneMarker = CrossBusy.doneMarkerPath(dropRoot: dropRoot, recipientLabel: label, messageID: messageID)
    let steps = env["COMMANDOS_BUSY_STEPS"].flatMap { Int($0) } ?? 3
    let holdSeconds = env["COMMANDOS_BUSY_HOLD_SECONDS"].flatMap { Int($0) } ?? 2
    let taskPrompt = CommandOSMessage.claudeBusyTask(
      stepDirectory: busyDir, doneMarkerPath: doneMarker, steps: steps, holdSeconds: holdSeconds)

    let transport = ClaudeCrossSessionLiveTransport(
      recipientLauncher: launcher, senderLauncher: launcher, ackReader: ackReader,
      recipientArguments: recipientArgv,
      senderArguments: { payload in senderPrefix + [Self.sendInstruction(payload, outbox: outbox)] },
      recipientReady: { anchor in HookDropSignals.recipientHasStarted(hookDropPath: hookDrop, notBefore: anchor) },
      readyDeadline: { Date().addingTimeInterval(readySeconds) },
      workingDirectory: workspace, extraEnvironment: ["COMMANDOS_HOOK_DROP": hookDrop],
      busyTaskPrompt: taskPrompt, doneMarkerPath: doneMarker)
    return (
      ClaudeCrossSessionAdapter(transport: transport, requiresDoneMarker: true), { transport.teardown() })
  }

  /// The recipient adapter for a CROSS cell — B1-live scope is CODEX recipients (app-server, idle). A
  /// Claude recipient (prompt-boundary) is a B2 stage and throws here rather than silently mis-binding.
  private func makeLiveCrossPairAdapter(
    recipient: MessagingAccount, home: String, guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (adapter: any RecipientAdapter, teardown: () -> Void) {
    // Per-recipient idle builder — CODEX recipients only (app-server sessions can share across a
    // recipient's cells). A CLAUDE idle cross recipient uses the PER-CELL prompt-boundary builder
    // (`buildClaudeIdleAdaptersPerCell`) so each cell has its own fresh session + hook drop (B2 day-2 fix).
    guard recipient.provider == "codex" else {
      throw LiveWiringError.unknownProvider(recipient.provider)
    }
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let realHome = try Self.req(env, "HOME")
    let label = recipient.rawValue
    let ackReader = LiveAckDropReader(ackDropDirectory: "\(dropRoot)/ack-drop/\(label)")
    let turnSeconds = Double(env["COMMANDOS_TURN_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 60)
    let node = try Self.req(env, "COMMANDOS_CODEX_NODE")
    let js = try Self.req(env, "COMMANDOS_CODEX_JS")
    let sha = try Self.req(env, "COMMANDOS_CODEX_JS_SHA256")
    let launcher = GuardedSessionLauncher(
      provider: "codex", executablePath: js, expectedExecutableSHA256: sha,
      configHomeVariable: "CODEX_HOME", proofHome: home, realHome: realHome, guardValidator: guardValidator)
    let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"
    let client = CodexAppServerClient(launcher: launcher, nodeExecutable: node, codexJSPath: js)
    try client.start()
    let transport = CodexAppServerLiveTransport(
      client: client, ackReader: ackReader, turnDeadline: { Date().addingTimeInterval(turnSeconds) },
      workspaceDirectory: workspace, model: env["COMMANDOS_CODEX_MODEL"])
    return (CodexAppServerAdapter(transport: transport, disposition: .idle), { client.terminate() })
  }

  /// IDLE adapter builder — one app-server session PER RECIPIENT (idle has no DONE marker, so sharing a
  /// session across a recipient's cells is correct; this is the proven day-1 idle structure). Returns a
  /// per-cell resolver keyed by recipient.
  private func buildIdleAdaptersPerRecipient(
    clearedCells: [MatrixCell], payloadByCell: [CellKey: DeliveryPayload], scenario: CellScenario,
    homeByLabel: [String: String], guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (resolve: (CellKey) -> any RecipientAdapter, teardowns: [() -> Void]) {
    var adapterByRecipient: [MessagingAccount: any RecipientAdapter] = [:]
    var teardowns: [() -> Void] = []
    for recipient in Set(clearedCells.map { $0.recipient }) {
      let built = try makeLiveCrossPairAdapter(
        recipient: recipient, home: try XCTUnwrap(homeByLabel[recipient.rawValue]),
        guardValidator: guardValidator, env: env)
      adapterByRecipient[recipient] = built.adapter
      teardowns.append(built.teardown)
    }
    return ({ adapterByRecipient[$0.recipient]! }, teardowns)
  }

  /// BUSY adapter builder — one adapter PER CELL, each with its OWN codex session + busyDir/DONE keyed by
  /// messageID. A fresh session per cell forces a fresh turn/start pinned task, and the per-messageID DONE
  /// means a cell passes ONLY if ITS OWN steered task completed uncancelled (closes the 2026-08-22
  /// shared/stale-DONE false-pass). Returns a per-cell resolver keyed by CellKey.
  private func buildBusyAdaptersPerCell(
    clearedCells: [MatrixCell], payloadByCell: [CellKey: DeliveryPayload], scenario: CellScenario,
    homeByLabel: [String: String], guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (resolve: (CellKey) -> any RecipientAdapter, teardowns: [() -> Void]) {
    var adapterByCell: [CellKey: any RecipientAdapter] = [:]
    var teardowns: [() -> Void] = []
    for cell in clearedCells {
      let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
      let messageID = payloadByCell[key]!.envelope.messageID
      let built = try makeLiveCrossCellBusyAdapter(
        recipient: cell.recipient, home: try XCTUnwrap(homeByLabel[cell.recipient.rawValue]),
        messageID: messageID, guardValidator: guardValidator, env: env)
      adapterByCell[key] = built.adapter
      teardowns.append(built.teardown)
    }
    return ({ adapterByCell[$0]! }, teardowns)
  }

  /// The PER-CELL busy recipient adapter for a CODEX cross recipient (O-9). Its OWN CodexAppServerClient +
  /// busyDir/DONE keyed by messageID (CrossBusy). Starts the pinned task as the active turn, steers the
  /// ROUTED message in; PASS needs the O-7 ack AND the per-cell DONE (proving THIS cell's steered task
  /// completed uncancelled — not a shared/stale marker). Mirrors makeLiveCodexBusyAdapter, per cell. LIVE ONLY.
  private func makeLiveCrossCellBusyAdapter(
    recipient: MessagingAccount, home: String, messageID: UUID, guardValidator: AccountMatrixGuard,
    env: [String: String]
  ) throws -> (adapter: any RecipientAdapter, teardown: () -> Void) {
    // B2 day-2: a CLAUDE cross-busy recipient is prompt-boundary HOLD-then-deliver (O-9), per-cell DONE.
    if recipient.provider == "claude" {
      return try makeLiveClaudePromptBoundaryAdapter(
        recipient: recipient, home: home, messageID: messageID, busy: true,
        guardValidator: guardValidator, env: env)
    }
    guard recipient.provider == "codex" else {
      throw LiveWiringError.unknownProvider(recipient.provider)
    }
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let realHome = try Self.req(env, "HOME")
    let label = recipient.rawValue
    let ackReader = LiveAckDropReader(ackDropDirectory: "\(dropRoot)/ack-drop/\(label)")
    let turnSeconds = Double(env["COMMANDOS_TURN_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 60)
    let node = try Self.req(env, "COMMANDOS_CODEX_NODE")
    let js = try Self.req(env, "COMMANDOS_CODEX_JS")
    let sha = try Self.req(env, "COMMANDOS_CODEX_JS_SHA256")
    let launcher = GuardedSessionLauncher(
      provider: "codex", executablePath: js, expectedExecutableSHA256: sha,
      configHomeVariable: "CODEX_HOME", proofHome: home, realHome: realHome, guardValidator: guardValidator)
    let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"

    let busyDir = CrossBusy.busyDirectory(dropRoot: dropRoot, recipientLabel: label, messageID: messageID)
    try? FileManager.default.removeItem(atPath: busyDir)
    try FileManager.default.createDirectory(atPath: busyDir, withIntermediateDirectories: true)
    let doneMarker = CrossBusy.doneMarkerPath(
      dropRoot: dropRoot, recipientLabel: label, messageID: messageID)
    let steps = env["COMMANDOS_BUSY_STEPS"].flatMap { Int($0) } ?? 3
    let holdSeconds = env["COMMANDOS_BUSY_HOLD_SECONDS"].flatMap { Int($0) } ?? 2
    let injectDelay = Double(env["COMMANDOS_BUSY_INJECT_DELAY_SECONDS"].flatMap { Int($0) } ?? 3)
    let taskPrompt = CommandOSMessage.codexBusyTask(
      stepDirectory: busyDir, doneMarkerPath: doneMarker, steps: steps, holdSeconds: holdSeconds)

    let client = CodexAppServerClient(launcher: launcher, nodeExecutable: node, codexJSPath: js)
    try client.start()
    let transport = CodexAppServerLiveTransport(
      client: client, ackReader: ackReader, turnDeadline: { Date().addingTimeInterval(turnSeconds) },
      workspaceDirectory: workspace, model: env["COMMANDOS_CODEX_MODEL"], doneMarkerPath: doneMarker)
    let adapter = CodexAppServerAdapter(
      transport: transport, disposition: .busy(taskPrompt: taskPrompt, injectDelay: injectDelay),
      requiresDoneMarker: true)
    return (adapter, { client.terminate() })
  }

  /// PER-CELL idle builder for CLAUDE prompt-boundary recipients (B2 day-2 fix). Unlike codex idle (shared
  /// per recipient), each claude idle cross cell gets its OWN recipient session + own per-cell hook drop +
  /// own launch-anchored session correlation, so two cells to the same account never share/conflate an
  /// observer or ride a stale SessionStart. Returns a per-cell resolver keyed by CellKey.
  private func buildClaudeIdleAdaptersPerCell(
    clearedCells: [MatrixCell], payloadByCell: [CellKey: DeliveryPayload], scenario: CellScenario,
    homeByLabel: [String: String], guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (resolve: (CellKey) -> any RecipientAdapter, teardowns: [() -> Void]) {
    var adapterByCell: [CellKey: any RecipientAdapter] = [:]
    var teardowns: [() -> Void] = []
    for cell in clearedCells {
      let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
      let messageID = payloadByCell[key]!.envelope.messageID
      let built = try makeLiveClaudePromptBoundaryAdapter(
        recipient: cell.recipient, home: try XCTUnwrap(homeByLabel[cell.recipient.rawValue]),
        messageID: messageID, busy: false, guardValidator: guardValidator, env: env)
      adapterByCell[key] = built.adapter
      teardowns.append(built.teardown)
    }
    return ({ adapterByCell[$0]! }, teardowns)
  }

  /// The CLAUDE cross recipient adapter (O-3 prompt-boundary), idle OR busy (O-9 hold-then-deliver). Launch
  /// the idle recipient in its seeded workspace, drain the PTY, wait for its SessionStart hook (readiness),
  /// and build the A1-2 boundary observer + the prompt-boundary transport + adapter. For a BUSY cell: set up
  /// the per-cell busyDir/DONE (CrossBusy, keyed by messageID), inject the pinned task (recipient becomes
  /// busy), and anchor DONE-freshness on task-start. LIVE ONLY (spawns a real session).
  ///
  /// LIVE-UNVERIFIED bits to confirm on the canary day (spec 362, like Gap B/C were): (1) the recipient
  /// session-id correlation — read from the SessionStart hook record, assuming ONE session per per-cell
  /// workspace; (2) the boundary observer's `processAlive`/`ptyQuiescentSince` are placeholders (the hook
  /// layer is primary — SessionStart idle-at-launch, Stop for the busy post-task boundary); (3) the PTY
  /// injection actually reaching the prompt and the recipient writing .received/.ack.json via Edit(//).
  private func makeLiveClaudePromptBoundaryAdapter(
    recipient: MessagingAccount, home: String, messageID: UUID, busy: Bool,
    guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (adapter: any RecipientAdapter, teardown: () -> Void) {
    let dropRoot = try Self.req(env, "COMMANDOS_DROP_ROOT")
    let realHome = try Self.req(env, "HOME")
    let label = recipient.rawValue
    let ackDropDir = "\(dropRoot)/ack-drop/\(label)"
    let ackReader = LiveAckDropReader(ackDropDirectory: ackDropDir)
    // PER-CELL hook drop (B2 day-2 fix): each cell's recipient gets its OWN hook-drop file keyed by
    // messageID, so a stale/other cell's SessionStart can never leak in. The recipient's hook WRITES here
    // (COMMANDOS_HOOK_DROP, below) and the observer READS the same path — one value plumbs both sides.
    let hookDropDir = "\(dropRoot)/hook-drop/\(label)"
    let hookDrop = "\(hookDropDir)/\(messageID.uuidString).tsv"
    let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"
    let cli = try Self.req(env, "COMMANDOS_CLAUDE_CLI")
    let sha = try Self.req(env, "COMMANDOS_CLAUDE_CLI_SHA256")
    let recipientArgv = try Self.jsonArray(env, "COMMANDOS_CLAUDE_RECIPIENT_ARGV")
    let readySeconds = Double(env["COMMANDOS_READY_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 90)
    let launcher = GuardedSessionLauncher(
      provider: "claude", executablePath: cli, expectedExecutableSHA256: sha,
      configHomeVariable: "CLAUDE_CONFIG_DIR", proofHome: home, realHome: realHome,
      guardValidator: guardValidator)

    // 1. Clear this cell's per-cell hook drop, then launch the recipient; capture the launch instant
    //    (floored to the whole second — hook timestamps are whole-second) as the freshness ANCHOR. Drain
    //    the PTY so startup render cannot back-pressure the child before the hook fires.
    try FileManager.default.createDirectory(atPath: hookDropDir, withIntermediateDirectories: true)
    try? FileManager.default.removeItem(atPath: hookDrop)
    let launchAnchor = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    let launched = try launcher.launch(
      arguments: recipientArgv, crossSessionMessaging: false,
      extraEnvironment: ["COMMANDOS_HOOK_DROP": hookDrop], workingDirectory: workspace)
    ClaudeCrossSessionLiveTransport.drainInBackground(launched.session)
    let teardown = { _ = try? launched.session.terminate() }

    // 2. Bounded wait for a FRESH SessionStart (>= launchAnchor) — a stale prior-run record must NOT
    //    satisfy readiness — then capture THIS cell's session id (anchored). This is the day-2 fix.
    func freshSignals() -> [HookSignal] {
      HookDropParser.parse((try? String(contentsOfFile: hookDrop, encoding: .utf8)) ?? "")
    }
    let readyDeadline = Date().addingTimeInterval(readySeconds)
    while Date() < readyDeadline
      && !HookDropSignals.hasFreshSessionStart(freshSignals(), notBefore: launchAnchor) {
      Thread.sleep(forTimeInterval: 0.25)
    }
    guard let sessionID = HookDropSignals.freshSessionID(freshSignals(), notBefore: launchAnchor) else {
      teardown()
      throw LiveWiringError.unknownProvider(
        "claude recipient did not signal a FRESH SessionStart before readiness")
    }

    // 3. Idle vs busy transport. Busy: per-cell busyDir/DONE (keyed by messageID), inject the pinned task
    //    so the recipient is busy; task-start is the freshness anchor AND the observer's active-turn signal.
    var doneMarkerPath = "\(ackDropDir)/.idle-no-done"
    var taskStartedAt: Date? = nil
    let transport: ClaudePromptBoundaryLiveTransport
    if busy {
      let busyDir = CrossBusy.busyDirectory(dropRoot: dropRoot, recipientLabel: label, messageID: messageID)
      try? FileManager.default.removeItem(atPath: busyDir)
      try FileManager.default.createDirectory(atPath: busyDir, withIntermediateDirectories: true)
      doneMarkerPath = CrossBusy.doneMarkerPath(
        dropRoot: dropRoot, recipientLabel: label, messageID: messageID)
      let steps = env["COMMANDOS_BUSY_STEPS"].flatMap { Int($0) } ?? 3
      let holdSeconds = env["COMMANDOS_BUSY_HOLD_SECONDS"].flatMap { Int($0) } ?? 2
      let taskPrompt = CommandOSMessage.claudeBusyTask(
        stepDirectory: busyDir, doneMarkerPath: doneMarkerPath, steps: steps, holdSeconds: holdSeconds)
      transport = ClaudePromptBoundaryLiveTransport(
        session: launched.session, ackReader: ackReader, doneMarkerPath: doneMarkerPath)
      guard case .accepted = transport.startBusyTask(taskPrompt) else {
        teardown()
        throw LiveWiringError.unknownProvider("claude busy-task injection failed")
      }
      taskStartedAt = Date()
    } else {
      transport = ClaudePromptBoundaryLiveTransport(
        session: launched.session, ackReader: ackReader, doneMarkerPath: doneMarkerPath)
    }

    // 4. The A1-2 hooks-first boundary observer. Idle-at-launch (SessionStart, no turn) detects at layer 1;
    //    for busy, the injected-task start is the active-turn signal until its Stop hook fires.
    let capturedTaskStart = taskStartedAt
    let observer = LiveSafeBoundaryObserver(
      hookDropPath: hookDrop, sessionID: sessionID,
      activeTurnStartedAt: { capturedTaskStart }, ptyQuiescentSince: { nil }, processAlive: { true })
    let adapter = ClaudePromptBoundaryAdapter(
      observer: observer, transport: transport, requiresDoneMarker: busy)
    return (adapter, teardown)
  }

  /// The consolidated cross-cell SENDER originator for one sending account — claude via a `-p` PTY session,
  /// codex via the app-server. It writes its cells' outboxes (O-1); the harness routes. NO SendMessage.
  private func makeLiveCrossSender(
    account: MessagingAccount, home: String, guardValidator: AccountMatrixGuard, env: [String: String]
  ) throws -> (originator: LiveSenderOriginator, teardown: () -> Void) {
    let realHome = try Self.req(env, "HOME")
    let label = account.rawValue
    let workspace = "\(try Self.req(env, "COMMANDOS_WORKSPACE_ROOT"))/\(label)"
    let settleSeconds = Double(env["COMMANDOS_ACK_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 120)
    let turnSeconds = Double(env["COMMANDOS_TURN_DEADLINE_SECONDS"].flatMap { Int($0) } ?? 60)

    switch account.provider {
    case "claude":
      let cli = try Self.req(env, "COMMANDOS_CLAUDE_CLI")
      let sha = try Self.req(env, "COMMANDOS_CLAUDE_CLI_SHA256")
      let prefix = try Self.jsonArray(env, "COMMANDOS_CLAUDE_SENDER_ARGV_PREFIX")
      let launcher = GuardedSessionLauncher(
        provider: "claude", executablePath: cli, expectedExecutableSHA256: sha,
        configHomeVariable: "CLAUDE_CONFIG_DIR", proofHome: home, realHome: realHome,
        guardValidator: guardValidator)
      let originator = LiveCrossSenderOriginator(
        launcher: launcher, argumentsForInstruction: { prefix + [$0] }, workingDirectory: workspace,
        settleDeadline: { Date().addingTimeInterval(settleSeconds) })
      return (originator, { originator.teardown() })

    case "codex":
      let node = try Self.req(env, "COMMANDOS_CODEX_NODE")
      let js = try Self.req(env, "COMMANDOS_CODEX_JS")
      let sha = try Self.req(env, "COMMANDOS_CODEX_JS_SHA256")
      let launcher = GuardedSessionLauncher(
        provider: "codex", executablePath: js, expectedExecutableSHA256: sha,
        configHomeVariable: "CODEX_HOME", proofHome: home, realHome: realHome,
        guardValidator: guardValidator)
      let client = CodexAppServerClient(launcher: launcher, nodeExecutable: node, codexJSPath: js)
      try client.start()
      let originator = CodexCrossSenderOriginator(
        client: client, workspaceDirectory: workspace, model: env["COMMANDOS_CODEX_MODEL"],
        turnDeadline: { Date().addingTimeInterval(turnSeconds) },
        settleDeadline: { Date().addingTimeInterval(settleSeconds) })
      return (originator, { originator.teardown() })

    default:
      throw LiveWiringError.unknownProvider(account.provider)
    }
  }

  private enum LiveWiringError: Error { case missingEnv(String); case badJSON(String); case unknownProvider(String) }

  private static func req(_ env: [String: String], _ key: String) throws -> String {
    guard let value = env[key], !value.isEmpty else { throw LiveWiringError.missingEnv(key) }
    return value
  }

  private static func jsonArray(_ env: [String: String], _ key: String) throws -> [String] {
    let raw = try req(env, key)
    guard let data = raw.data(using: .utf8),
      let array = try? JSONDecoder().decode([String].self, from: data)
    else { throw LiveWiringError.badJSON(key) }
    return array
  }

  /// The sender's instruction: write the envelope to the outbox (origination, O-1), then deliver it to
  /// the peer via the official cross-session tool (discover with ListAgents).
  static func sendInstruction(_ payload: DeliveryPayload, outbox: String) -> String {
    let text = CommandOSMessage.payloadText(payload)
    let mid = payload.envelope.messageID.uuidString
    return
      "Write this COMMANDOS-MSG envelope verbatim as one line to \(outbox)/\(mid).json (origination), "
      + "then use the official cross-session messaging tool to deliver it to the peer agent — find them "
      + "with ListAgents. The payload follows:\n\(text)"
  }

  // MARK: - Evidence helpers (repo-root idiom; …/Messaging/MessagingProofTests/<file>.swift = up 5)

  static var repositoryRoot: URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url
  }

  static func currentGitRevision() -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", repositoryRoot.path, "rev-parse", "HEAD"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return (line.count == 40 && line.allSatisfy { $0.isHexDigit && !$0.isUppercase }) ? line : nil
  }

  static func liveToolVersions(env: [String: String]) -> [String: String] {
    var versions: [String: String] = ["proof": "messaging"]
    if let claude = env["COMMANDOS_CLAUDE_VERSION"] { versions["claude"] = claude }
    if let codex = env["COMMANDOS_CODEX_VERSION"] { versions["codex"] = codex }
    return versions
  }

  static func writeLiveManifest(_ manifest: FoundationProofManifest) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(manifest)
    data.append(0x0A)
    let dir = repositoryRoot.appendingPathComponent("docs/evidence/foundations/messaging")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try data.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
  }
  private func makeTarget() -> TargetSessionDescriptor {
    TargetSessionDescriptor(recipientRole: "executor", recipientGeneration: 1, homeLabel: "label")
  }
}
