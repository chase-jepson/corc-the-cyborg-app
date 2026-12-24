import Foundation

/// Drives the canary self-pair cells (structural decision 7): for each cell it charges the R2 turn
/// ledger, delivers through the cell's adapter, folds the outcome into a cell verdict (`CellVerdictFold`),
/// retries EXACTLY ONCE on a retryable outcome, and records the cell. It NEVER breaks the R2 cap: a
/// charge that would exceed the cap ABORTS the run — the offending cell and every remaining cell become
/// blocked-class (O-2), and the delivery closure is not called for them (no usage spent). The delivery
/// itself is injected as a closure, so the ORCHESTRATION (ledger abort, retry budget, fold, record) is
/// proven OFFLINE against scripted outcomes while the live run injects the real-transport adapters.
public enum LiveCanaryRunner {

  /// One cell to run, with its envelope and the per-account turn charges (base + one retry).
  public struct Cell: Sendable {
    public let key: CellKey
    public let envelope: MessageEnvelope
    public let sender: MessagingAccount
    public let recipient: MessagingAccount
    public let baseSenderTurns: Int
    public let baseRecipientTurns: Int
    public let retrySenderTurns: Int
    public let retryRecipientTurns: Int

    public init(
      key: CellKey, envelope: MessageEnvelope, sender: MessagingAccount, recipient: MessagingAccount,
      baseSenderTurns: Int, baseRecipientTurns: Int, retrySenderTurns: Int, retryRecipientTurns: Int
    ) {
      self.key = key
      self.envelope = envelope
      self.sender = sender
      self.recipient = recipient
      self.baseSenderTurns = baseSenderTurns
      self.baseRecipientTurns = baseRecipientTurns
      self.retrySenderTurns = retrySenderTurns
      self.retryRecipientTurns = retryRecipientTurns
    }
  }

  public struct Result: Sendable, Equatable {
    public let records: [CellRecord]
    public let ledger: TurnLedger
    /// True if a cell hit the R2 cap and the run aborted early (remaining cells blocked-class).
    public let aborted: Bool
  }

  /// Retry ONLY a genuinely retryable live outcome — a transport-accepted no-ack or a retryable failure.
  /// A `blocked` prerequisite (CLI absent, dead endpoint) stays blocked and is NEVER retried (retrying an
  /// unavailable prerequisite spends nothing useful and O-2 keeps it blocked, not failed).
  static func isRetryable(_ outcome: AdapterOutcome) -> Bool {
    switch outcome {
    case .acceptedNoAck, .retryableFailure: return true
    case .acknowledged, .blocked, .degraded, .held: return false
    }
  }

  /// - Parameter deliver: performs ONE delivery attempt for a cell (attempt 1 = base, 2 = the retry) and
  ///   returns the adapter's typed outcome. In the live run this calls `adapter.deliver` over a real
  ///   transport; offline tests inject scripted outcomes. A retry uses a FRESH nonce (per O-1), which the
  ///   closure supplies — the runner passes the attempt index so the closure can vary the nonce.
  public static func run(
    cells: [Cell], now: Date, ledger initialLedger: TurnLedger,
    deliver: (Cell, _ attempt: Int) -> AdapterOutcome
  ) -> Result {
    var records: [CellRecord] = []
    var ledger = initialLedger
    var aborted = false

    for cell in cells {
      if aborted {
        records.append(
          CellRecord(key: cell.key, verdict: .blocked, note: "R2 abort: a prior cell hit the cap (O-2)"))
        continue
      }

      // Charge the base turns; a cap breach aborts the whole run (never overspends).
      switch chargeBoth(ledger, cell.baseSenderTurns, cell.sender, cell.baseRecipientTurns, cell.recipient) {
      case .exceeded(let note):
        records.append(CellRecord(key: cell.key, verdict: .blocked, note: "R2 cap: \(note)"))
        aborted = true
        continue
      case .charged(let updated):
        ledger = updated
      }

      let outcome = deliver(cell, 1)
      var (verdict, note) = CellVerdictFold.classify(outcome, envelope: cell.envelope, now: now)

      // Exactly one retry, on a retryable outcome only.
      if verdict != .accepted, isRetryable(outcome) {
        switch chargeBoth(
          ledger, cell.retrySenderTurns, cell.sender, cell.retryRecipientTurns, cell.recipient)
        {
        case .exceeded(let capNote):
          records.append(
            CellRecord(
              key: cell.key, verdict: .blocked,
              note: "\(note); retry withheld — would break R2 cap: \(capNote)"))
          aborted = true
          continue
        case .charged(let updated):
          ledger = updated
          let retryOutcome = deliver(cell, 2)
          (verdict, note) = CellVerdictFold.classify(retryOutcome, envelope: cell.envelope, now: now)
          note += " (after 1 retry)"
        }
      }

      records.append(CellRecord(key: cell.key, verdict: verdict, note: note))
    }

    return Result(records: records, ledger: ledger, aborted: aborted)
  }

  private enum ChargeResult { case charged(TurnLedger); case exceeded(String) }

  /// Charge two accounts (sender then recipient), threading the ledger. A self-pair charges the same
  /// account twice. Either breach aborts.
  private static func chargeBoth(
    _ ledger: TurnLedger, _ senderTurns: Int, _ sender: MessagingAccount,
    _ recipientTurns: Int, _ recipient: MessagingAccount
  ) -> ChargeResult {
    var current = ledger
    switch current.charge(senderTurns, to: sender) {
    case .wouldExceedCap(let account, let used, let cap, let requested):
      return .exceeded("\(account.rawValue) used \(used)+\(requested) > cap \(cap)")
    case .charged(let next):
      current = next
    }
    switch current.charge(recipientTurns, to: recipient) {
    case .wouldExceedCap(let account, let used, let cap, let requested):
      return .exceeded("\(account.rawValue) used \(used)+\(requested) > cap \(cap)")
    case .charged(let next):
      return .charged(next)
    }
  }
}
