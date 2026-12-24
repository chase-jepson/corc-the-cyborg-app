import Foundation

// Sub-task 5c / bulk (B1) — cross-pair foundation + O-1 live-sender origination (offline model).
//
// The canary proved SELF-pairs (sender == recipient). The bulk proves the CROSS directions
// (sender != recipient). Two pieces live here, both PURE / file-backed so the offline battery proves
// them against fakes with ZERO provider usage:
//   1. Cross-pair enumeration + the per-recipient mechanism selection (O-1: cross-session is same-home
//      ONLY, so a CROSS cell's Claude recipient is carried by safePointPromptInjection, never
//      cross-session; Codex recipients by the app-server / providerDirect).
//   2. O-1 live-sender origination: a sending account's LIVE session writes each envelope VERBATIM to
//      its PER-SENDER outbox; the harness then reads that outbox, ATTRIBUTES each envelope to the
//      sending account BY ITS PATH (never the envelope body), and routes it through the recipient
//      adapter. For cross cells the harness routes (no sender-native SendMessage — that exists only
//      same-home). Consolidation: ONE sender session originates all of an account's cells for a run day
//      in a single launch, with per-cell messageID / nonce / attribution kept distinct.
// The LIVE originator (a real `-p` session that performs the writes) is a separate seam
// (`LiveSenderOriginator`), exercised only by a designated live run; the offline tests inject a fake.

// MARK: - Cross-pair enumeration + mechanism selection

public enum BulkMatrix {
  /// The ordered cross directions (sender != recipient) among `accounts`. Self-pairs are EXCLUDED — they
  /// are canaries, run separately; a bulk cross run must never re-run one (double-spend + wrong scope).
  /// Deterministic order: `accounts` × `accounts`, skipping the diagonal.
  public static func crossDirections(among accounts: [MessagingAccount]) -> [MatrixCell] {
    var cells: [MatrixCell] = []
    for sender in accounts {
      for recipient in accounts where sender != recipient {
        // MUTATION POINT (B1-crosspair): the `sender != recipient` guard keeps self-pairs OUT of the
        // bulk. Dropping it re-admits the canary self-pairs — double-spend and out-of-scope.
        cells.append(MatrixCell(sender: sender, recipient: recipient))
      }
    }
    return cells
  }

  /// The delivery mechanism a CROSS cell uses, dictated by the RECIPIENT's provider. Switches on the
  /// account enum EXHAUSTIVELY (no `default` arm that could silently misclassify a future provider).
  /// Note `.providerDirect` is shared by TWO paths — the Codex app-server AND the same-home Claude
  /// cross-session adapter (`ClaudeCrossSessionAdapter.mechanism == .providerDirect`); a CROSS Claude
  /// recipient uses NEITHER, because cross-session is same-home only (O-1) — it is carried by
  /// prompt-boundary injection (O-3).
  public static func crossMechanism(recipient: MessagingAccount) -> DeliveryMechanism {
    switch recipient {
    case .claudePersonal, .claudeWork:
      // MUTATION POINT (B1-mechanism): a CROSS Claude recipient is prompt-boundary
      // (`.safePointPromptInjection`). Returning `.providerDirect` would misclassify it as a Codex /
      // same-home direction, and the live mechanism→adapter binding would then route it down a
      // transport that cannot reach a cross-home Claude session.
      return .safePointPromptInjection
    case .codexPersonal, .codexWork:
      return .providerDirect
    }
  }
}

// MARK: - O-1 per-sender durable outbox (file-backed)

/// One sending account's durable outbox directory (O-1): `<dropRoot>/outbox/<senderLabel>/`. The path is
/// PER-SENDER — that is the attribution trust boundary. An envelope's file lives at `<messageID>.json`,
/// one file per logical message, so a consolidated launch that writes many cells never collides.
public struct SenderOutbox: Sendable, Equatable {
  public let dropRoot: String
  public let senderLabel: String

  public init(dropRoot: String, senderLabel: String) {
    self.dropRoot = dropRoot
    self.senderLabel = senderLabel
  }

  public var directory: String { "\(dropRoot)/outbox/\(senderLabel)" }

  /// One file per logical message, keyed by messageID.
  public func path(for messageID: UUID) -> String {
    // MUTATION POINT (B1-pathid): the outbox file is keyed by messageID, so a consolidated sender that
    // writes N distinct cells produces N distinct files. A fixed filename would make each write clobber
    // the last — consolidation would collapse to one surviving envelope.
    "\(directory)/\(messageID.uuidString).json"
  }
}

/// The verbatim outbox file (O-1 "envelope VERBATIM, nonce included"). Codable so a live `-p` sender can
/// serialize it with the documented tooling and the harness can read it back byte-faithfully.
public struct OutboxEnvelopeFile: Codable, Sendable, Equatable {
  public let envelope: MessageEnvelope
  public let nonce: UUID

  public init(envelope: MessageEnvelope, nonce: UUID) {
    self.envelope = envelope
    self.nonce = nonce
  }

  public init(payload: DeliveryPayload) {
    self.init(envelope: payload.envelope, nonce: payload.nonce)
  }

  public var payload: DeliveryPayload { DeliveryPayload(envelope: envelope, nonce: nonce) }
}

/// An envelope read back from an outbox, with the sending account ATTRIBUTED FROM ITS PATH — never from
/// the envelope body. A sender that writes an envelope claiming a different `senderRole` is still
/// attributed to the outbox it wrote into (the path is per-sender; the body is untrusted).
public struct OriginatedEnvelope: Sendable, Equatable {
  public let payload: DeliveryPayload
  public let attributedSenderLabel: String

  public init(payload: DeliveryPayload, attributedSenderLabel: String) {
    self.payload = payload
    self.attributedSenderLabel = attributedSenderLabel
  }
}

public enum OutboxIO {
  public enum OutboxError: Error, Equatable {
    case encodingFailed
    case decodingFailed(String)
  }

  private static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }

  private static var decoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }

  /// Write one payload VERBATIM into the sender's outbox (the live `-p` sender performs this; the offline
  /// fake writes it directly). Creates the per-sender directory if absent; the write is atomic. The file
  /// is keyed by messageID, so re-writing the same logical message CLOBBERS the prior file — origination
  /// is idempotent, and the outbox holds at most one envelope per messageID.
  public static func write(_ payload: DeliveryPayload, to outbox: SenderOutbox) throws {
    try FileManager.default.createDirectory(
      atPath: outbox.directory, withIntermediateDirectories: true)
    let data = try encoder.encode(OutboxEnvelopeFile(payload: payload))
    try data.write(to: URL(fileURLWithPath: outbox.path(for: payload.envelope.messageID)), options: .atomic)
  }

  /// Re-serialize a payload through the outbox codec and back, so a comparison against a decoded outbox
  /// envelope is at the SAME timestamp precision. `.iso8601` encodes whole seconds (no fractional part),
  /// so a live `Date()` truncates on the round-trip. Comparing two round-tripped payloads keeps the
  /// origination guard robust to that truncation while STILL verifying every field — identity
  /// (messageID + nonce), the body, and the timestamps at serialization precision. (Adversarial-review
  /// finding, B1a: raw `DeliveryPayload` equality against a freshly decoded envelope falsely blocks a
  /// legitimately-originated cell whose envelope was built with `Date()`.)
  public static func normalized(_ payload: DeliveryPayload) -> DeliveryPayload? {
    guard let data = try? encoder.encode(OutboxEnvelopeFile(payload: payload)),
      let file = try? decoder.decode(OutboxEnvelopeFile.self, from: data)
    else { return nil }
    return file.payload
  }

  /// The exact JSON string an outbox file holds for `payload` — the bytes a live sender is instructed to
  /// write. `read` decodes this back to the same payload, so `normalized(payload)` and a faithfully
  /// written file agree field-for-field. Returns nil if the payload cannot be encoded.
  public static func encodedString(_ payload: DeliveryPayload) -> String? {
    guard let data = try? encoder.encode(OutboxEnvelopeFile(payload: payload)) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// Read one expected message from the sender's outbox, or nil if the sender did NOT originate it (a
  /// partial write / never launched) OR the file is unreadable/malformed. Attribution comes from the
  /// OUTBOX (its per-sender path), never the body. Nil is FAIL-CLOSED: the router blocks the cell — a
  /// missing or corrupt envelope is never routed. (Contrast `readAll`, which THROWS on a malformed
  /// file: a per-cell lookup degrades to blocked, but a full-outbox sweep treats corruption as a hard
  /// error.)
  public static func read(messageID: UUID, from outbox: SenderOutbox) -> OriginatedEnvelope? {
    let path = outbox.path(for: messageID)
    guard let data = FileManager.default.contents(atPath: path),
      let file = try? decoder.decode(OutboxEnvelopeFile.self, from: data)
    else { return nil }
    // MUTATION POINT (B1-attribution): the sending account is the OUTBOX owner (`senderLabel`) — the
    // per-sender path is the trust boundary. Attributing from `file.envelope.senderRole` would trust a
    // sender's self-declared role and let one account's outbox masquerade as another's.
    return OriginatedEnvelope(payload: file.payload, attributedSenderLabel: outbox.senderLabel)
  }

  /// Read every envelope present in the sender's outbox, attributed to the outbox owner. THROWS on a
  /// malformed file (deliberately asymmetric with `read`, which returns nil): a full-outbox sweep treats
  /// a corrupt envelope as a hard error rather than silently under-reporting the set.
  public static func readAll(from outbox: SenderOutbox) throws -> [OriginatedEnvelope] {
    let fileManager = FileManager.default
    guard let names = try? fileManager.contentsOfDirectory(atPath: outbox.directory) else { return [] }
    var originated: [OriginatedEnvelope] = []
    for name in names.sorted() where name.hasSuffix(".json") {
      let data = fileManager.contents(atPath: "\(outbox.directory)/\(name)")
      guard let data, let file = try? decoder.decode(OutboxEnvelopeFile.self, from: data) else {
        throw OutboxError.decodingFailed(name)
      }
      originated.append(
        OriginatedEnvelope(payload: file.payload, attributedSenderLabel: outbox.senderLabel))
    }
    return originated
  }
}

// MARK: - Live sender originator seam (LIVE conformer spends usage; offline injects a fake)

/// A live sending session that ORIGINATES (writes its outbox). The LIVE conformer launches ONE real `-p`
/// session under the sending account that writes each payload's file; the offline fake writes them
/// directly. Consolidation is expressed by the array: one `originate` call carries all of an account's
/// cells for a run day. A launch may PARTIALLY complete (write a subset, then die) — the harness treats
/// a cell whose file is absent as not-originated (blocked), never fabricating it.
public protocol LiveSenderOriginator: Sendable {
  func originate(_ payloads: [DeliveryPayload], to outbox: SenderOutbox) throws
}

/// Builds the instruction a consolidated cross-cell sender `-p` session runs. It writes each envelope's
/// EXACT outbox JSON to its per-message path and does NOTHING ELSE — for a CROSS cell the HARNESS routes
/// to the recipient, so the sender must NOT use ListAgents / SendMessage / any cross-session messaging
/// tool (that path exists only for same-home Claude pairs). Pure — offline-testable; carries only the
/// envelope JSON + outbox paths, never a credential.
public enum CrossOrigination {
  public static func instruction(for payloads: [DeliveryPayload], outbox: SenderOutbox) -> String? {
    var items: [String] = []
    for (index, payload) in payloads.enumerated() {
      guard let json = OutboxIO.encodedString(payload) else { return nil }
      let path = outbox.path(for: payload.envelope.messageID)
      items.append("Item \(index + 1) — write these EXACT bytes as the file \(path):\n\(json)")
    }
    // MUTATION POINT (B1-no-sendmessage): the "write ONLY these files, do NOT use any messaging tool"
    // contract is what keeps a CROSS sender to pure origination — the harness routes. Dropping it would
    // let a sender self-deliver (same-home semantics) on a cross cell, double-pathing the delivery.
    let header =
      "You are ORIGINATING CommandOS messages (O-1). Create each file listed below with EXACTLY the JSON "
      + "shown as its contents. Write ONLY these files. Do NOT use ListAgents, SendMessage, or any "
      + "cross-session messaging tool — the harness delivers these messages; your ONLY task is to write "
      + "the files."
    return ([header] + items).joined(separator: "\n\n") + "\n"
  }
}

// MARK: - Harness routing from the outbox (cross cells: harness routes, no SendMessage)

/// One planned cross cell to originate + route: its key, the payload the sender must originate, the
/// recipient target, and the recipient adapter (selected by `BulkMatrix.crossMechanism` upstream).
public struct CrossCellPlan: Sendable {
  public let key: CellKey
  public let payload: DeliveryPayload
  public let target: TargetSessionDescriptor
  public let adapter: any RecipientAdapter

  public init(
    key: CellKey, payload: DeliveryPayload, target: TargetSessionDescriptor,
    adapter: any RecipientAdapter
  ) {
    self.key = key
    self.payload = payload
    self.target = target
    self.adapter = adapter
  }
}

public enum SenderOriginationRouter {
  /// The delivery OUTCOME for ONE cross cell — the SHARED path the offline `route` and the LIVE driver
  /// both call, so the mechanism-binding + origination-fidelity guards are byte-identical in both (the
  /// live path can never drift from the reviewed offline logic). Returns `.blocked` for a binding
  /// violation or an un-/mis-originated cell (NEVER routed with a harness-built envelope), else the
  /// recipient adapter's typed outcome.
  public static func deliverOutcome(
    plan: CrossCellPlan, outbox: SenderOutbox, deadline: Date, now: @escaping () -> Date
  ) -> AdapterOutcome {
    // Mechanism→adapter BINDING (B1-live safety seam): the plan's adapter MUST carry the mechanism the
    // recipient requires. A CROSS Claude recipient can be reached ONLY by prompt-boundary injection
    // (`.safePointPromptInjection`); handing it a `.providerDirect` adapter (the Codex app-server, or a
    // same-home cross-session adapter) would route it down a transport that cannot reach a cross-home
    // Claude session. Reject a mismatch as blocked BEFORE any delivery — no live send on a bad binding.
    let expectedMechanism = BulkMatrix.crossMechanism(recipient: plan.key.recipient)
    guard plan.adapter.mechanism == expectedMechanism else {
      // MUTATION POINT (B1-binding): dropping this lets a Claude recipient be handed the Codex app-server
      // transport — the exact cross-provider misroute this guard exists to make impossible.
      return .blocked(
        reason:
          "mechanism binding violation: \(plan.key.recipient.rawValue) requires \(expectedMechanism), "
          + "got \(plan.adapter.mechanism)")
    }
    // Origination fidelity, all fail-closed:
    //  - the sender actually wrote this messageID's file (identity keyed on messageID);
    //  - attribution is BY PATH — the file lives in THIS sender's per-sender outbox (MUTATION POINT
    //    B1-attribution guards this in `read`; the clause below rejects a plan/outbox owner mismatch);
    //  - BODY + nonce integrity via `normalized` equality (MUTATION POINT B1-timestamp): compare the
    //    decoded outbox envelope against the plan round-tripped through the SAME codec, so a live
    //    `Date()` whole-second truncation never falsely blocks, while every field is still verified.
    guard let originated = OutboxIO.read(messageID: plan.payload.envelope.messageID, from: outbox),
      originated.attributedSenderLabel == plan.key.sender.rawValue,
      let normalizedPlan = OutboxIO.normalized(plan.payload),
      originated.payload == normalizedPlan
    else {
      // MUTATION POINT (B1-partial): a cell the sender did not originate — or one whose outbox envelope
      // is attributed to a different account or does not match the plan — is blocked (O-2). Routing it
      // with a harness-built envelope would fake the sending account's live origination.
      return .blocked(reason: "sender did not originate its outbox envelope faithfully (O-1)")
    }
    return plan.adapter.deliver(originated.payload, to: plan.target, deadline: deadline, now: now)
  }

  /// Route each planned cell and fold to the three-valued cell verdict (O-2). The offline entry point;
  /// the live driver folds `deliverOutcome` through the same `CellVerdictFold` via `LiveCanaryRunner`.
  public static func route(
    plans: [CrossCellPlan], outbox: SenderOutbox, deadline: Date, now: @escaping () -> Date
  ) -> [CellRecord] {
    plans.map { plan in
      let outcome = deliverOutcome(plan: plan, outbox: outbox, deadline: deadline, now: now)
      let (verdict, note) = CellVerdictFold.classify(outcome, envelope: plan.payload.envelope, now: now())
      return CellRecord(key: plan.key, verdict: verdict, note: note)
    }
  }
}

/// Pre-charges each sending account's CONSOLIDATED origination turns to the R2 ledger BEFORE any sender
/// session is spawned, so origination spend is caught by the SAME cap-abort mechanism as delivery — not
/// merely bounded by the pre-run plan. A sender whose origination would breach its cap is WITHHELD: its
/// cells are blocked (fail-closed, abort-not-break) and NO session launches. Pure — offline-proven; the
/// live driver spawns ONLY `clearedSenders` and prepends `blockedRecords` to its results.
public enum OriginationPrecharge {
  public struct Plan: Sendable, Equatable {
    public let ledger: TurnLedger
    public let clearedSenders: Set<MessagingAccount>
    public let blockedRecords: [CellRecord]
    public init(
      ledger: TurnLedger, clearedSenders: Set<MessagingAccount>, blockedRecords: [CellRecord]
    ) {
      self.ledger = ledger
      self.clearedSenders = clearedSenders
      self.blockedRecords = blockedRecords
    }
  }

  /// - Parameter senderTurnsPerCell: the per-cell origination estimate (e.g. `TurnCost.idleSender`). One
  ///   consolidated launch writes ALL of a sender's cells, so the charge is `cells * senderTurnsPerCell`
  ///   — a conservative over-estimate (a real launch is ~1 turn); the first-live-run reconcile trues it
  ///   up. Senders are charged in a deterministic `allCases` order.
  public static func precharge(
    cells: [MatrixCell], scenario: CellScenario, senderTurnsPerCell: Int, ledger initial: TurnLedger
  ) -> Plan {
    var ledger = initial
    var cleared: Set<MessagingAccount> = []
    var blocked: [CellRecord] = []
    let senders = MessagingAccount.allCases.filter { sender in cells.contains { $0.sender == sender } }
    for sender in senders {
      let senderCells = cells.filter { $0.sender == sender }
      let turns = senderCells.count * senderTurnsPerCell
      switch ledger.charge(turns, to: sender) {
      case .charged(let next):
        ledger = next
        cleared.insert(sender)
      case .wouldExceedCap(let account, let used, let cap, let requested):
        // MUTATION POINT (B1-precharge): a sender whose origination would breach its cap is WITHHELD —
        // its cells blocked, NO launch. Clearing it here would spawn a sender that overspends R2.
        for cell in senderCells {
          blocked.append(
            CellRecord(
              key: CellKey(sender: cell.sender, recipient: cell.recipient, scenario: scenario),
              verdict: .blocked,
              note:
                "R2 cap: origination withheld — \(account.rawValue) used \(used)+\(requested) > cap \(cap)"))
        }
      }
    }
    return Plan(ledger: ledger, clearedSenders: cleared, blockedRecords: blocked)
  }
}

/// Cross-busy recipient paths (O-9). The recipient runs a pinned multi-step task and the harness steers
/// the routed message into that active turn; the DONE marker proves the work completed uncancelled. The
/// marker + step files MUST live under the recipient's ack-drop — the codex sandbox `writable_roots`
/// include ack-drop, so the recipient can create them; a path outside would be sandbox-denied.
///
/// The paths are PER-CELL, keyed by `messageID`: `<ack-drop>/<label>/busy/<messageID>/DONE`. A recipient
/// that handles MORE THAN ONE cross-busy cell would, with a per-recipient shared marker, let the 2nd cell
/// pass on the 1st cell's STALE DONE (a green pass that guards nothing — observed live 2026-08-22:
/// codex-personal cell-4 rode cell-1's marker). Keying by messageID means a cell passes ONLY when ITS OWN
/// steered task wrote ITS OWN DONE. Pure — offline-testable.
public enum CrossBusy {
  public static func busyDirectory(dropRoot: String, recipientLabel: String, messageID: UUID) -> String {
    "\(dropRoot)/ack-drop/\(recipientLabel)/busy/\(messageID.uuidString)"
  }

  public static func doneMarkerPath(dropRoot: String, recipientLabel: String, messageID: UUID) -> String {
    // MUTATION POINT (B1-busy-donepath): the DONE marker MUST be PER-CELL (keyed by messageID) AND under
    // the recipient's ack-drop writable root. Dropping the messageID reverts to a per-recipient shared
    // marker — the 2nd cell to a recipient then passes on the 1st cell's STALE DONE (proof theater); a
    // path outside ack-drop is unwritable by the sandboxed recipient.
    "\(busyDirectory(dropRoot: dropRoot, recipientLabel: recipientLabel, messageID: messageID))/DONE"
  }
}

/// A busy DONE marker counts as THIS cell's uncancelled-work proof (spec 393) ONLY if it is FRESH — it
/// post-dates the moment this cell's busy task was STARTED. Per-cell messageID-keyed paths (`CrossBusy`) +
/// a cleaned busy dir are the PRIMARY staleness guard (they stop a cell inheriting another cell's marker);
/// this mtime check is the BACKSTOP against a stale same-path DONE from a prior run.
///
/// ANCHOR = TASK-START, not the O-7 `received` (message-delivery) marker — because the two busy mechanisms
/// order DONE and `received` OPPOSITELY:
///   - codex steer-into-active-turn: the message is steered MID-task, so `received` < DONE;
///   - claude prompt-boundary HOLD-then-deliver (O-9): the message is delivered at the post-task idle
///     boundary, AFTER the task finished, so DONE < `received`.
/// Anchoring on `received` (an earlier draft) would falsely block EVERY claude-busy cell. Anchoring on
/// task-start is correct for BOTH: the task always starts before it writes DONE. A missing DONE (task not
/// finished) → NOT fresh (fail-closed). Pure — offline-provable against real temp files with controlled
/// modification dates.
public enum BusyDoneFreshness {
  public static func isFresh(doneMarkerPath: String, taskStartedAt: Date) -> Bool {
    guard let doneDate = modificationDate(FileManager.default, doneMarkerPath) else {
      // Fail-closed: a missing DONE (task not finished) is never a fresh proof.
      return false
    }
    // MUTATION POINT (5c-4b busy-freshness): DONE must post-date THIS cell's task start. Dropping the
    // comparison accepts a STALE DONE — a prior run's / prior cell's marker at the same path — as this
    // cell's uncancelled-work proof (a green busy pass that guards nothing). Anchoring on `received`
    // instead would falsely block every claude hold-then-deliver cell (DONE < received there).
    return doneDate > taskStartedAt
  }

  private static func modificationDate(_ fm: FileManager, _ path: String) -> Date? {
    (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
  }
}

// MARK: - Cross-sender permission variant (B2 gate i)

/// Validates a CROSS-origination sender's seeded workspace `settings.json` (ruling O-5 + B2 gate i).
///
/// A cross cell's sender ORIGINATES ONLY — it writes each envelope to its per-sender outbox (O-1) and the
/// HARNESS routes to the recipient. Cross-session `SendMessage`/`ListAgents` are SAME-HOME transports a
/// cross sender must never use (`CrossOrigination.instruction` forbids them by INSTRUCTION, and the
/// launcher passes `crossSessionMessaging: false` to set the disable-traffic env flag). This adds the
/// PERMISSION layer: the seeded cross-sender workspace runs `dontAsk` with an allow-list ONLY, so any tool
/// not listed is auto-denied. Omitting `SendMessage`/`ListAgents` from that list makes the sender
/// outbox-only by PERMISSION, not merely by instruction + env flag (defence in depth). The (A) same-home
/// self-pair sender is a DISTINCT workspace that DOES allow `SendMessage` (its transport), so the two
/// templates must stay genuinely different. This validator is an ALLOWLIST assertion: the cross-sender
/// allow-list must contain the outbox write rule and NOTHING ELSE. It REFUSES any workspace that cannot
/// write its outbox (a sender that cannot originate is useless — fail-closed) AND any that grants
/// anything beyond it — a named messaging tool (the precise `forbiddenToolAllowed` case), or an
/// over-grant that never names one: a wildcard `"*"`, a broad write-anywhere `Edit(//**)`, a Read/Bash
/// rule. A denylist would miss the wildcard/broad-rule cases (a `"*"` silently grants the messaging
/// tools). Pure — offline-provable against the committed templates; the LIVE cross-sender launcher calls
/// it before any spawn, so a mis-seeded or tampered workspace never launches.
public enum CrossSenderSettings {
  /// The cross-session messaging tools a cross-origination sender must NOT be able to use.
  public static let forbiddenTools: [String] = ["ListAgents", "SendMessage"]

  public enum ValidationError: Error, Equatable, Sendable {
    case malformedSettings
    case forbiddenToolAllowed(String)  // a messaging tool is in the allow-list — outbox-only is broken
    case outboxWriteMissing            // no Edit(...outbox...) rule — the sender cannot originate
    case unexpectedGrant(String)       // an over-grant beyond the outbox rule (wildcard, broad Edit, …)
  }

  /// The `permissions.allow` entries in a settings.json, or nil if the JSON is malformed or has no allow.
  public static func allowList(inSettingsJSON data: Data) -> [String]? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let permissions = object["permissions"] as? [String: Any],
      let allow = permissions["allow"] as? [String]
    else { return nil }
    return allow
  }

  /// True if one allow entry grants `tool` — either the bare tool name (`"SendMessage"`) or a scoped form
  /// (`"SendMessage(...)"`). Matching the scoped form too means a future `SendMessage(peer)`-style rule
  /// cannot slip a messaging tool past the guard.
  static func entry(_ entry: String, grantsTool tool: String) -> Bool {
    entry == tool || entry.hasPrefix("\(tool)(")
  }

  /// True if an allow entry is an `Edit(...)` write rule whose path contains `outboxPathFragment`. Callers
  /// pass the placeholder token (`"COMMANDOS_OUTBOX"`) for the committed template, or the absolute outbox
  /// directory for a live seeded workspace — the same rule matches both.
  static func isOutboxWriteRule(_ entry: String, outboxPathFragment: String) -> Bool {
    entry.hasPrefix("Edit(") && entry.contains(outboxPathFragment)
  }

  /// Validate a cross-origination sender's `settings.json`. Throws on a malformed file, on any
  /// cross-session messaging tool being allowed, or on the outbox write rule being absent.
  /// - Parameter outboxPathFragment: a substring the outbox `Edit(...)` rule must contain — the
  ///   `"COMMANDOS_OUTBOX"` placeholder for the committed template, or the absolute outbox path live.
  public static func validate(settingsJSON data: Data, outboxPathFragment: String) throws {
    guard let allow = allowList(inSettingsJSON: data) else {
      throw ValidationError.malformedSettings
    }
    // MUTATION POINT (B2-i-forbid): a cross sender's workspace must NOT allow any cross-session messaging
    // tool. Dropping this check lets a mis-seeded or tampered settings that still grants SendMessage /
    // ListAgents launch — re-opening the same-home self-delivery path a cross cell must never use (the
    // harness routes cross cells; a self-delivering sender would double-path the message).
    for tool in forbiddenTools where allow.contains(where: { entry($0, grantsTool: tool) }) {
      throw ValidationError.forbiddenToolAllowed(tool)
    }
    // MUTATION POINT (B2-i-outbox): a cross sender MUST be able to write its outbox (an Edit rule on the
    // outbox path) — otherwise it cannot originate and every one of its cells silently blocks. Dropping
    // this admits a workspace that denies the sender its one legitimate capability.
    guard allow.contains(where: { isOutboxWriteRule($0, outboxPathFragment: outboxPathFragment) }) else {
      throw ValidationError.outboxWriteMissing
    }
    // MUTATION POINT (B2-i-allowlist): a pure originator needs EXACTLY the outbox Edit rule and NOTHING
    // else — this is an ALLOWLIST assertion, not a denylist. Any entry that is not the outbox write rule
    // is an OVER-GRANT and is rejected, even when it never NAMES a messaging tool: a wildcard `"*"`, a
    // broader write-anywhere `Edit(//**)`, a `Read(...)` / `Bash(...)` grant, or a future tool. A denylist
    // (reject only the named SendMessage/ListAgents) would let a wildcard silently grant the very
    // messaging tools this fence exists to deny (adversarial-review finding, 2026-08-22).
    for entry in allow where !isOutboxWriteRule(entry, outboxPathFragment: outboxPathFragment) {
      throw ValidationError.unexpectedGrant(entry)
    }
  }
}
