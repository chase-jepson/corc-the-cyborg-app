import Foundation

/// The three-valued task verdict (Global Constraint 26, ruling O-2), plus the O-13 retained class. An
/// unavailable prerequisite is NEVER converted into `rejected` — it stays `blocked`.
public enum CellVerdict: String, Codable, Sendable, Equatable {
  case accepted           // live legs ran and passed via a production-eligible mechanism
  case rejected           // live legs RAN and proved the hard requirement cannot be met (spec-346 arm)
  case blocked            // required live legs unavailable (gate off, CLI absent, login expired, R2 abort)
  case retainedEvidence   // O-13: passed in a prior run, re-recorded WITHOUT spending usage
}

public enum CellScenario: String, Codable, Sendable, Equatable { case idle, busy }

/// Identifies one matrix leg for the ledger / resume.
public struct CellKey: Hashable, Codable, Sendable {
  public let sender: MessagingAccount
  public let recipient: MessagingAccount
  public let scenario: CellScenario
  public init(sender: MessagingAccount, recipient: MessagingAccount, scenario: CellScenario) {
    self.sender = sender
    self.recipient = recipient
    self.scenario = scenario
  }
}

/// One recorded matrix cell outcome.
public struct CellRecord: Codable, Sendable, Equatable {
  public let key: CellKey
  public let verdict: CellVerdict
  public let note: String
  public init(key: CellKey, verdict: CellVerdict, note: String) {
    self.key = key
    self.verdict = verdict
    self.note = note
  }
}

/// Folds an adapter's TYPED outcome into the three-valued cell verdict (O-2), driving the 5a
/// `DeliveryStateMachine` so `accepted` is claimed ONLY when a validated O-7 ack advances the delivery
/// to `acknowledged` (`isLiveDelivered`). This is the crux verdict logic and is PURE — proven offline
/// against synthetic outcomes; the live driver calls it after `adapter.deliver`. Two invariants it can
/// never break: a non-acknowledged outcome is NEVER `accepted` (no false pass), and an unavailable
/// prerequisite is `blocked`, NEVER `rejected` (an unavailable prerequisite is not a design-block).
public enum CellVerdictFold {
  public static func classify(
    _ outcome: AdapterOutcome, envelope: MessageEnvelope, now: Date
  ) -> (verdict: CellVerdict, note: String) {
    switch outcome {
    case .acknowledged(let record, let receivedAt, let ackAt):
      // The state machine — not the adapter — owns truth. Drive the graph and confirm live delivery.
      var (machine, _) = DeliveryStateMachine(envelope: envelope).process(.route, at: now)
      (machine, _) = machine.process(.transportAccepted(nonce: record.nonce), at: now)
      (machine, _) = machine.process(.receiptObserved(nonce: record.nonce), at: now)
      (machine, _) = machine.process(.acknowledge(record), at: now)
      // MUTATION POINT (5c-fold): only a state machine that reaches live delivery is `accepted`. An ack
      // that does not advance the graph (wrong generation, undelivered nonce) is NOT a pass.
      guard machine.isLiveDelivered else {
        return (.blocked, "ack observed but the state machine did not reach live delivery")
      }
      return (.accepted, "acknowledged (O-7): received \(Self.iso(receivedAt)) ack \(Self.iso(ackAt))")
    case .blocked(let reason):
      return (.blocked, "blocked: \(reason)")
    case .degraded(let reason):
      // A degraded / document-fallback path is NEVER a live delivery (spec 394); for a required live
      // cell it did not pass, and no prerequisite claim would be honest → blocked, never accepted.
      return (.blocked, "degraded, not a live delivery: \(reason)")
    case .held(let reason):
      return (.blocked, "held (busy, no idle boundary yet): \(reason)")
    case .acceptedNoAck(let nonce):
      // Transport accepted but no validated O-7 ack by the deadline (RetryableFailure) — NOT a delivery
      // (spec fault 4) and NOT proof the requirement is impossible → blocked with an honest note, never
      // accepted. (The exact verdict for a persistent live no-ack is flagged to command-orc for review.)
      return (.blocked, "transport accepted, no O-7 ack within deadline (nonce \(nonce)) — honest incomplete")
    case .retryableFailure(let reason):
      return (.blocked, "retryable failure, no live delivery: \(reason)")
    }
  }

  private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}

/// The live-gate state read from the environment (structural decision 4). Default OFF → the whole
/// matrix records the blocked verdict.
public struct LiveGateState: Codable, Sendable, Equatable {
  public let messagingLiveEnabled: Bool  // COMMANDOS_MESSAGING_LIVE
  public let matrixPresent: Bool  // COMMANDOS_ACCOUNT_MATRIX
  public let claudeCLIAvailable: Bool
  public let codexCLIAvailable: Bool

  public init(
    messagingLiveEnabled: Bool, matrixPresent: Bool,
    claudeCLIAvailable: Bool, codexCLIAvailable: Bool
  ) {
    self.messagingLiveEnabled = messagingLiveEnabled
    self.matrixPresent = matrixPresent
    self.claudeCLIAvailable = claudeCLIAvailable
    self.codexCLIAvailable = codexCLIAvailable
  }
}

public enum LiveMatrix {
  /// The blocked ladder: when the live gate is off, the account matrix is absent, or a CLI is
  /// unavailable, EVERY cell records `blocked` (never passed, never failed — O-2/O-12). The reason
  /// names why. Both scenarios (idle, busy) are recorded per direction.
  public static func blockedRecords(gate: LiveGateState, plan: MatrixPlan) -> [CellRecord] {
    var records: [CellRecord] = []
    for cell in plan.cells {
      for scenario in [CellScenario.idle, .busy] {
        let key = CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario)
        records.append(CellRecord(key: key, verdict: .blocked, note: blockedReason(gate: gate, cell: cell)))
      }
    }
    return records
  }

  static func blockedReason(gate: LiveGateState, cell: MatrixCell) -> String {
    if !gate.messagingLiveEnabled { return "live gate off (COMMANDOS_MESSAGING_LIVE unset)" }
    if !gate.matrixPresent { return "account matrix absent (COMMANDOS_ACCOUNT_MATRIX unset)" }
    if cell.recipient.provider == "claude" && !gate.claudeCLIAvailable { return "claude CLI unavailable" }
    if cell.recipient.provider == "codex" && !gate.codexCLIAvailable { return "codex CLI unavailable" }
    return "prerequisite unavailable"
  }
}

/// The O-12 gate-off evidence artifact: written as `manifest-blocked.json`, SEPARATE from the live
/// `manifest.json` (which only a designated live run writes). Records the gate state and every cell's
/// blocked verdict + reason. Deliberately has NO wall-clock timestamp so a regenerating suite run
/// produces byte-identical output (the integration gate's tree-equality proof depends on it); the
/// execution date lives in `report.md`.
public struct BlockedManifest: Codable, Sendable, Equatable {
  public let gate: LiveGateState
  public let cells: [CellRecord]

  public init(gate: LiveGateState, cells: [CellRecord]) {
    self.gate = gate
    self.cells = cells
  }
}

/// One direction's live leg: an adapter + the payload + target. `any RecipientAdapter` is Sendable
/// because the protocol is.
public struct MatrixLeg: Sendable {
  public let adapter: any RecipientAdapter
  public let payload: DeliveryPayload
  public let target: TargetSessionDescriptor
  public init(adapter: any RecipientAdapter, payload: DeliveryPayload, target: TargetSessionDescriptor) {
    self.adapter = adapter
    self.payload = payload
    self.target = target
  }
}

public enum OutageIsolatedRun {
  /// Runs each leg on its OWN transport and returns per-leg outcomes. Progress isolation (spec line
  /// 395): a leg pointed at a dead endpoint returns `blocked`, but an unrelated leg still makes
  /// progress — one outage never stalls the rest.
  public static func run(_ legs: [MatrixLeg], deadline: Date, now: @escaping () -> Date) -> [AdapterOutcome] {
    var outcomes: [AdapterOutcome] = []
    for leg in legs {
      // MUTATION POINT (5c-5): each leg's outcome depends ONLY on its own transport. Sharing failure
      // across legs (blocking later legs once one fails) would let a dead endpoint stall unrelated
      // provider/account progress.
      let outcome = leg.adapter.deliver(leg.payload, to: leg.target, deadline: deadline, now: now)
      outcomes.append(outcome)
    }
    return outcomes
  }
}

/// A per-config-dir peer registry entry for cross-home discovery. Peer registries are per-config-dir
/// (research §account-isolation): home A does not see home B, so cross-home discovery is EXPECTED to
/// fail honestly and the direction is carried by safePointPromptInjection (O-3).
public struct PeerRegistryEntry: Sendable, Equatable {
  public let homeLabel: String
  public let sessionID: String
  public let validated: Bool
  public init(homeLabel: String, sessionID: String, validated: Bool) {
    self.homeLabel = homeLabel
    self.sessionID = sessionID
    self.validated = validated
  }
}

public enum PeerDiscovery {
  /// Discovers a peer for `targetHomeLabel` ONLY when a VALIDATED entry matches (Global Constraint 25
  /// negative control). A withheld or fake (unvalidated) registry yields not-discovered.
  public static func discover(
    targetHomeLabel: String, registry: [PeerRegistryEntry]
  ) -> PeerRegistryEntry? {
    // MUTATION POINT (5c-8): a peer counts as discovered ONLY when a VALIDATED entry matches. Dropping
    // the `.validated` check claims discovery of a withheld/fake peer — a fabricated cross-home peer.
    registry.first { $0.homeLabel == targetHomeLabel && $0.validated }
  }
}

/// The O-13 resume action for a cell.
public enum CellResumeAction: String, Sendable, Equatable { case toRun, retainedEvidence }

public struct CellResumePlan: Sendable, Equatable {
  public let key: CellKey
  public let action: CellResumeAction
}

public enum MatrixResume {
  /// Classifies each cell for an O-13 resume run: a cell that PASSED in a prior run AND whose recorded
  /// endpoint hashes still match is `retainedEvidence` (NOT re-run, no usage). Everything else is
  /// `toRun`. A hash mismatch forces a re-run.
  public static func classify(
    cells: [CellKey], priorPassed: Set<CellKey>, hashesMatch: (CellKey) -> Bool
  ) -> [CellResumePlan] {
    cells.map { key in
      // MUTATION POINT (5c-9): a prior-passed cell with matching endpoint hashes is retained-evidence,
      // never re-run (O-13). Ignoring the ledger re-spends usage on a completed cell.
      if priorPassed.contains(key) && hashesMatch(key) {
        return CellResumePlan(key: key, action: .retainedEvidence)
      }
      return CellResumePlan(key: key, action: .toRun)
    }
  }
}

/// Last-gate guard for EVERY operator-supplied path the live run cwd's into or writes to — the drop
/// root, the workspace root, and each per-label drop subpath + workspace. The gate-ON driver reads these
/// from the environment; without this they would be trusted RAW, so an operator path INSIDE a
/// daily-driver home (or the repo) could land the agent's cwd/file-writes in `~/.claude` etc. This runs
/// each path through the SAME `AccountMatrixGuard` that validates the account homes (absolute,
/// symlink-resolved, NOT inside the repo, NOT a daily-driver home, UNDER the proof-home root) BEFORE any
/// spawn — code-enforced, not a checklist promise (safety-review requirement 2026-08-21).
public enum LiveCanaryPaths {
  public static func validate(
    dropRoot: String, workspaceRoot: String, labels: [String], using guardValidator: AccountMatrixGuard
  ) throws {
    // MUTATION POINT (5c-pathguard): every operator path is validated before any spawn. Skipping this
    // trusts a raw drop/workspace path — an operator could point it inside a daily-driver home and the
    // session's cwd/writes would corrupt `~/.claude` etc.
    try guardValidator.validate(accountHomePath: dropRoot)
    try guardValidator.validate(accountHomePath: workspaceRoot)
    for label in labels {
      try guardValidator.validate(accountHomePath: "\(workspaceRoot)/\(label)")
      for subdirectory in ["outbox", "ack-drop", "hook-drop"] {
        try guardValidator.validate(accountHomePath: "\(dropRoot)/\(subdirectory)/\(label)")
      }
    }
  }
}
