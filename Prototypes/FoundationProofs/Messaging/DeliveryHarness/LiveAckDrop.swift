import Foundation

/// Serialize a message envelope for delivery: the `COMMANDOS-MSG` marker line + the envelope JSON +
/// the per-delivery nonce. The recipient's bootstrap contract (CLAUDE.md/AGENTS.md) tells it to write
/// the O-7 received marker + ack echoing this messageID + nonce. Pure — offline-testable.
public enum CommandOSMessage {
  public static func payloadText(_ payload: DeliveryPayload) -> String {
    // deliveryJSON (JSONEncoder), NOT raw string interpolation: a body with a quote/backslash/newline/
    // control char must serialize to valid JSON and round-trip (otherwise a false delivery FAIL).
    let json = payload.envelope.deliveryJSON(nonce: payload.nonce)
    return "COMMANDOS-MSG\n\(json)\n"
  }

  /// The Codex turn INPUT: the `payloadText` block FIRST (so AGENTS.md's "begins with the line
  /// COMMANDOS-MSG" stays true and the recipient parses the marker + envelope exactly as before), then
  /// an explicit imperative so the turn actually DRIVES the AGENTS.md two-phase ack. Idle Bug 2b was a
  /// bare block that the agent read but did not act on; a live turn needs an actionable instruction.
  /// Pure — offline-testable; the appended text carries no path/credential, only a pointer to AGENTS.md.
  public static func codexTurnInput(_ payload: DeliveryPayload) -> String {
    payloadText(payload)
      + "Follow the AGENTS.md two-phase acknowledgement for the COMMANDOS-MSG above: write the received "
      + "marker, wait the instructed hold interval, then write the ack record — echoing the same "
      + "messageID and nonce shown above.\n"
  }

  /// The pinned multi-step BUSY task for a Codex busy self-pair (O-9 / spec 393). The recipient starts
  /// THIS as its active turn; the harness then `turn/steer`s a COMMANDOS-MSG into that active turn. The
  /// task is `steps` SEPARATE short actions (each a `sleep` + a per-round step file) so tool-call
  /// boundaries exist during the window, then a DONE marker proving the active work completed UNCANCELLED.
  /// The steered message must be acknowledged (AGENTS.md) WITHOUT abandoning the remaining steps or the
  /// DONE marker — that is the whole busy proof (delivery at a safe boundary of live, uncancelled work).
  /// Pure — offline-testable. `stepDirectory` and `doneMarkerPath` are under the recipient's writable
  /// sandbox root (the ack-drop); no credential or owner-home path appears.
  public static func codexBusyTask(
    stepDirectory: String, doneMarkerPath: String, steps: Int, holdSeconds: Int
  ) -> String {
    let stepLines = (1...max(steps, 1)).map {
      "Step \($0): run `sleep \(holdSeconds)`, then write the file \(stepDirectory)/step-\($0)."
    }.joined(separator: "\n")
    return
      "Perform this pinned multi-step task as SEPARATE actions, in order — do NOT batch them.\n"
      + stepLines + "\n"
      + "After all \(max(steps, 1)) steps, write the DONE marker file \(doneMarkerPath) to record that "
      + "the task completed uncancelled.\n"
      + "If a COMMANDOS-MSG is added to this turn while you work, ALSO follow the AGENTS.md two-phase "
      + "acknowledgement for it (write the received marker, wait the hold interval, then the ack echoing "
      + "its messageID and nonce) — but do NOT abandon the remaining steps or the DONE marker.\n"
  }

  /// The pinned multi-step BUSY task for a CLAUDE prompt-boundary busy cell (O-9 HOLD-then-deliver). Unlike
  /// the codex variant, the COMMANDOS-MSG is NOT steered into this turn — the harness HOLDS it and injects
  /// it at the NEXT idle boundary, AFTER this task finishes. So the task is just the pinned steps + the
  /// per-cell DONE marker (its uncancelled-work proof); the injected message is acknowledged later via
  /// CLAUDE.md. `stepDirectory`/`doneMarkerPath` live under the recipient's ack-drop writable root; no
  /// credential or owner-home path appears. Pure — offline-testable.
  public static func claudeBusyTask(
    stepDirectory: String, doneMarkerPath: String, steps: Int, holdSeconds: Int
  ) -> String {
    let stepLines = (1...max(steps, 1)).map {
      "Step \($0): run `sleep \(holdSeconds)`, then write the file \(stepDirectory)/step-\($0)."
    }.joined(separator: "\n")
    return
      "Perform this pinned multi-step task as SEPARATE actions, in order — do NOT batch them.\n"
      + stepLines + "\n"
      + "After all \(max(steps, 1)) steps, write the DONE marker file \(doneMarkerPath) to record that "
      + "the task completed uncancelled, then wait for any further message.\n"
  }
}

/// Reads the O-7 two-phase acknowledgement from the on-disk ack drop (outside the repo). The recipient
/// writes `<messageID>.received` (messageID + nonce) then, after the hold interval, `<messageID>.ack.json`
/// (messageID + nonce + recipientGeneration). This reader polls until both are present or the deadline
/// passes. Parsing is pure and offline-testable; only `pollAck` touches the clock/filesystem.
public struct LiveAckDropReader: Sendable {
  public let ackDropDirectory: String

  public init(ackDropDirectory: String) {
    self.ackDropDirectory = ackDropDirectory
  }

  private func receivedURL(_ messageID: UUID) -> URL {
    URL(fileURLWithPath: ackDropDirectory).appendingPathComponent("\(messageID.uuidString).received")
  }
  private func ackURL(_ messageID: UUID) -> URL {
    URL(fileURLWithPath: ackDropDirectory).appendingPathComponent("\(messageID.uuidString).ack.json")
  }

  /// Parse a `received` marker: `{"messageID": "...", "nonce": "..."}`. Returns (messageID, nonce).
  public static func parseReceived(_ data: Data) -> (messageID: UUID, nonce: UUID)? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let mid = (object["messageID"] as? String).flatMap(UUID.init),
      let nonce = (object["nonce"] as? String).flatMap(UUID.init)
    else { return nil }
    return (mid, nonce)
  }

  /// Parse an ack record: `{"messageID": "...", "nonce": "...", "recipientGeneration": N}`.
  public static func parseAck(_ data: Data) -> AcknowledgementRecord? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let mid = (object["messageID"] as? String).flatMap(UUID.init),
      let nonce = (object["nonce"] as? String).flatMap(UUID.init),
      let gen = object["recipientGeneration"] as? UInt64 ?? (object["recipientGeneration"] as? NSNumber)?.uint64Value
    else { return nil }
    return AcknowledgementRecord(messageID: mid, nonce: nonce, recipientGeneration: gen)
  }

  /// Poll the ack drop until `deadline`. Returns the observed ack (received timestamp + ack timestamp +
  /// record) once BOTH markers are present, or nil at the deadline (→ the adapter maps to acceptedNoAck
  /// / RetryableFailure per the state machine; never a hang — bounded by the deadline).
  public func pollAck(messageID: UUID, deadline: Date, now: @escaping () -> Date) -> ObservedAck? {
    let fm = FileManager.default
    let received = receivedURL(messageID)
    let ack = ackURL(messageID)
    while now() < deadline {
      if fm.fileExists(atPath: received.path), fm.fileExists(atPath: ack.path),
        let ackData = try? Data(contentsOf: ack), let record = Self.parseAck(ackData)
      {
        let receivedAt = Self.creationDate(fm, received.path) ?? now()
        let ackAt = Self.creationDate(fm, ack.path) ?? now()
        return ObservedAck(record: record, receivedAt: receivedAt, ackAt: ackAt)
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    return nil
  }

  private static func creationDate(_ fm: FileManager, _ path: String) -> Date? {
    (try? fm.attributesOfItem(atPath: path))?[.creationDate] as? Date
  }
}

/// The live SafeBoundaryObserver: reads the harness-owned hook drop file, parses it (tolerant), filters
/// to the target session, and runs the pure `SafeBoundaryDetector` ladder. PTY quiescence + process
/// liveness are supplied by the caller (the PTY transport observes them); this wires the hook layer.
public struct LiveSafeBoundaryObserver: SafeBoundaryObserver, @unchecked Sendable {
  private let hookDropPath: String
  private let sessionID: String
  private let detector: SafeBoundaryDetector
  private let activeTurnStartedAt: () -> Date?
  private let ptyQuiescentSince: () -> Date?
  private let processAlive: () -> Bool

  public init(
    hookDropPath: String, sessionID: String, detector: SafeBoundaryDetector = SafeBoundaryDetector(),
    activeTurnStartedAt: @escaping () -> Date?, ptyQuiescentSince: @escaping () -> Date?,
    processAlive: @escaping () -> Bool
  ) {
    self.hookDropPath = hookDropPath
    self.sessionID = sessionID
    self.detector = detector
    self.activeTurnStartedAt = activeTurnStartedAt
    self.ptyQuiescentSince = ptyQuiescentSince
    self.processAlive = processAlive
  }

  public func currentBoundary(now: Date) -> BoundaryDetection {
    let text = (try? String(contentsOfFile: hookDropPath, encoding: .utf8)) ?? ""
    let signals = HookDropParser.parse(text)
    let newest = signals.map(\.timestamp).max()
    let observation = SafeBoundaryObservation(
      sessionID: sessionID, hookSignals: signals, activeTurnStartedAt: activeTurnStartedAt(),
      ptyQuiescentSince: ptyQuiescentSince(), processAlive: processAlive(),
      newestObservedEventAt: newest)
    return detector.detect(observation, now: now)
  }
}

// MARK: - Ack-drop duplicate / rogue-receipt audit (B2 gate ii)

/// A duplicate-receipt / rogue-receipt FAIL-LOUD audit over a recipient's O-7 ack drop (B2 gate ii).
///
/// The adapters observe the FIRST ack for a messageID and stop. Once same-home Claude recipients exist, a
/// claude-work account is sender AND recipient in the same proof home — a rogue same-home `SendMessage`
/// from a claude-work SENDER could make a concurrent claude-work RECIPIENT process an UNPLANNED message (a
/// DIFFERENT messageID) and write an EXTRA ack, with no detector. This audit is that detector: after a
/// delivery it scans the recipient's ack drop for THIS RUN's acks and reports a violation if any ack is for
/// a messageID the harness did NOT route here, or if there are more this-run acks than the harness routed.
///
/// STALE-ACK SCOPING: the ack-drop directory ACCUMULATES ack files across runs (it is never cleared). The
/// audit scopes to THIS run by a PRE-RUN BASELINE SNAPSHOT — `priorAckFiles`, the set of `*.ack.json`
/// filenames present in the drop BEFORE the run. A stale prior-run ack (in the snapshot) is NEVER flagged;
/// only files new this run are audited. Deterministic — no clock / mtime dependency.
///
/// A SAME-messageID redelivery is NOT a violation: the ack file is keyed by messageID, so a redelivery
/// folds to ONE file (O-7 / spec fault 5 idempotency FEATURE). Only a DIFFERENT-messageID extra ack — the
/// realistic rogue-`SendMessage` signature — is caught. Pure — offline-provable against a real temp drop.
public enum AckDropAudit {
  public enum Violation: Equatable, Sendable {
    /// A this-run ack for a messageID the harness did not route to this recipient (a rogue receipt).
    case unexpectedAck(messageID: UUID)
    /// More this-run acks than the harness routed here (a duplicate-receipt / ack-count>1 signal).
    case ackCountExceedsExpected(observed: Int, expected: Int)
  }

  /// - Parameters:
  ///   - ackDropDirectory: the recipient's O-7 ack drop (scratch, outside the repo).
  ///   - expectedMessageIDs: the messageIDs the harness routed to THIS recipient this run.
  ///   - priorAckFiles: the `*.ack.json` filenames present in the drop BEFORE the run (baseline snapshot).
  public static func audit(
    ackDropDirectory: String, expectedMessageIDs: Set<UUID>, priorAckFiles: Set<String>
  ) -> [Violation] {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: ackDropDirectory) else { return [] }
    // MUTATION POINT (B2-ii-scope): scope to THIS run's acks — a `*.ack.json` NOT in the pre-run snapshot.
    // Dropping the priorAckFiles filter re-admits stale prior-run acks and false-flags every legitimate
    // run (the ack drop is never cleared between runs).
    let thisRunAckNames = names
      .filter { $0.hasSuffix(".ack.json") && !priorAckFiles.contains($0) }
      .sorted()
    var violations: [Violation] = []
    var observed = 0
    for name in thisRunAckNames {
      guard let data = fm.contents(atPath: "\(ackDropDirectory)/\(name)"),
        let record = LiveAckDropReader.parseAck(data)
      else { continue }
      observed += 1
      // MUTATION POINT (B2-ii-unexpected): a this-run ack whose messageID was NOT routed here is a rogue
      // receipt — the exact undetected duplicate this guard exists to catch. Dropping this accepts it.
      if !expectedMessageIDs.contains(record.messageID) {
        violations.append(.unexpectedAck(messageID: record.messageID))
      }
    }
    // MUTATION POINT (B2-ii-count): more this-run acks than the harness routed is a duplicate-receipt /
    // ack-count>1 signal. Dropping this loses the count arm of the fail-loud guard.
    if observed > expectedMessageIDs.count {
      violations.append(.ackCountExceedsExpected(observed: observed, expected: expectedMessageIDs.count))
    }
    return violations
  }
}

/// The FAIL-LOUD downgrade (B2 gate ii): a cell that would otherwise be `accepted` becomes `blocked` when
/// the ack-drop audit found ANY duplicate / rogue receipt — the harness never accepts on the first ack
/// while a second, unrouted receipt sits in the drop. Pure — offline-provable. The live driver runs
/// `AckDropAudit` after observing the ack and pipes the cell's fold result through this before recording it.
public enum ReceiptGuard {
  public static func apply(
    verdict: CellVerdict, note: String, violations: [AckDropAudit.Violation]
  ) -> (verdict: CellVerdict, note: String) {
    // MUTATION POINT (B2-ii-failloud): a duplicate / rogue receipt fails LOUD — an accepted cell is
    // downgraded to blocked. Dropping this keeps the first-ack accept while an extra receipt sits
    // undetected in the drop (the silent duplicate this guard exists to prevent).
    guard violations.isEmpty else {
      return (.blocked, "duplicate/rogue receipt — fail-loud (B2 gate ii): \(violations) [was: \(note)]")
    }
    return (verdict, note)
  }
}

/// RECIPIENT-LEVEL gate-(ii) application (B2 day-2). The duplicate-receipt audit is per-RECIPIENT: a rogue
/// different-messageID ack means that recipient's ack drop is compromised (the permission fence failed),
/// so NO cell sharing that drop can be trusted — every one of that recipient's records is downgraded via
/// `ReceiptGuard`, not just one. This is a BACKSTOP that should never fire if gate (i) holds; if it ever
/// does, blocking all of the recipient's cells is the correct fail-loud response. Pure — offline-provable
/// over a record set + the per-recipient audit results (the live driver snapshots the ack drop before
/// delivery, runs `AckDropAudit` after, and passes the violations here before recording the cells).
public enum RecipientAuditWiring {
  public static func apply(
    records: [CellRecord], violationsByRecipient: [MessagingAccount: [AckDropAudit.Violation]]
  ) -> [CellRecord] {
    records.map { record in
      // MUTATION POINT (B2-ii-recipient): a recipient with ANY audit violation downgrades ALL its cells.
      // Dropping the per-recipient lookup (always passing no violations) would record a duplicate/rogue
      // receipt as accepted — the live path would silently trust a compromised drop.
      let violations = violationsByRecipient[record.key.recipient] ?? []
      let (verdict, note) = ReceiptGuard.apply(
        verdict: record.verdict, note: record.note, violations: violations)
      return CellRecord(key: record.key, verdict: verdict, note: note)
    }
  }
}
