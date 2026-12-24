import Foundation

/// The four subscription identities under test. Labels are OPAQUE — no account identifier or home path.
/// Claude Work (Max 5x) has the smallest 5-hour window and is the binding R2 constraint (structural
/// decision 6). The window sizes are RECORDED ASSUMPTIONS for the offline budget arithmetic; live
/// enforcement is the per-account turn ledger (Claude) and `account/rateLimits/read` (Codex).
public enum MessagingAccount: String, Codable, Sendable, Equatable, CaseIterable {
  case claudePersonal = "claude-personal"
  case claudeWork = "claude-work"
  case codexPersonal = "codex-personal"
  case codexWork = "codex-work"

  public var provider: String {
    switch self {
    case .claudePersonal, .claudeWork: return "claude"
    case .codexPersonal, .codexWork: return "codex"
    }
  }

  /// The recorded (assumed) 5-hour session-window turn capacity.
  public var fiveHourWindowTurns: Int {
    switch self {
    case .claudePersonal: return 400  // Max 20x
    case .claudeWork: return 120  // Max 5x — the binding constraint
    case .codexPersonal, .codexWork: return 250
    }
  }
}

/// The pre-declared day split (structural decision 6): day 1 = canaries + all Codex-recipient cells
/// (rate-limit read observable); day 2 = Claude-recipient cells; day 3 = semantics + degraded/outage.
public enum RunDay: Int, Sendable, Equatable { case day1 = 1, day2 = 2, day3 = 3 }

/// One direction in the 4×4 matrix. A self-pair is a canary (run first, cheapest, gates the day).
public struct MatrixCell: Sendable, Equatable {
  public let sender: MessagingAccount
  public let recipient: MessagingAccount
  public var isCanary: Bool { sender == recipient }

  /// The day this cell runs. Self-pairs (canaries) run day 1; other Codex-recipient cells run day 1;
  /// Claude-recipient cross cells run day 2.
  public var day: RunDay {
    if isCanary { return .day1 }
    switch recipient {
    case .codexPersonal, .codexWork: return .day1
    case .claudePersonal, .claudeWork: return .day2
    }
  }
}

/// The turn-cost model (structural decision 6): each cell runs idle AND busy; one retry is budgeted per
/// cell. Turns are charged per side (sender/recipient) so the per-account ledger is meaningful.
public enum TurnCost {
  public static let idleSender = 1, idleRecipient = 1
  public static let busySender = 1, busyRecipient = 2
  public static let retrySender = 1, retryRecipient = 1  // one retry per cell, worst case

  public static var senderTurnsPerCell: Int { idleSender + busySender + retrySender }
  public static var recipientTurnsPerCell: Int { idleRecipient + busyRecipient + retryRecipient }
}

/// The full 4×4 matrix plan: the 16 directions, their day assignment, and the per-account/per-day turn
/// table measured against the R2 cap (≤25% of each account's 5-hour window per run day).
public struct MatrixPlan: Sendable, Equatable {
  public static let r2CapFraction = 0.25

  public let cells: [MatrixCell]
  private let windowOverride: [MessagingAccount: Int]

  /// - Parameter windowOverride: optional per-account 5-hour window (turns) override, for modeling a
  ///   tighter-budget account (a what-if, or a test that must exercise the cap-not-cleared gate path).
  ///   Defaults to each account's recorded window.
  public init(windowOverride: [MessagingAccount: Int] = [:]) {
    self.windowOverride = windowOverride
    var cells: [MatrixCell] = []
    for sender in MessagingAccount.allCases {
      for recipient in MessagingAccount.allCases {
        cells.append(MatrixCell(sender: sender, recipient: recipient))
      }
    }
    self.cells = cells
  }

  /// The account's 5-hour window in turns (override if supplied, else the recorded window).
  public func windowTurns(for account: MessagingAccount) -> Int {
    windowOverride[account] ?? account.fiveHourWindowTurns
  }

  public func cells(on day: RunDay) -> [MatrixCell] { cells.filter { $0.day == day } }

  /// Planned turns for `account` on `day`, summed over the cells where it sends (sender turns) and the
  /// cells where it receives (recipient turns) — retry allowance included.
  public func plannedTurns(for account: MessagingAccount, on day: RunDay) -> Int {
    var turns = 0
    for cell in cells(on: day) {
      if cell.sender == account { turns += TurnCost.senderTurnsPerCell }
      if cell.recipient == account { turns += TurnCost.recipientTurnsPerCell }
    }
    return turns
  }

  /// The R2 per-day cap for an account: 25% of its 5-hour window (integer floor).
  public func r2Cap(for account: MessagingAccount) -> Int {
    Int(Double(windowTurns(for: account)) * Self.r2CapFraction)
  }

  /// True when every account's planned turns on every day clear its R2 cap (retry allowance included).
  public func clearsR2Cap() -> Bool {
    for account in MessagingAccount.allCases {
      for day in [RunDay.day1, .day2, .day3] where plannedTurns(for: account, on: day) > r2Cap(for: account) {
        return false
      }
    }
    return true
  }
}

/// Phase 2 (2026-08-22): the env-gated canary-label allowlist. It scopes a live canary run to a DESIGNATED
/// subset of accounts. UNSET or blank → the full matrix, behavior UNCHANGED (backward-compatible). Present →
/// ONLY the named labels are selected, so an omitted account — e.g. `claude-personal` near its weekly cap —
/// is neither constructed nor launched nor path-validated by the live idle loop that iterates this
/// selection. An unknown label THROWS: a typo fails loudly instead of silently falling back to the whole
/// matrix (which would spend an account the operator meant to exclude).
public enum CanaryLabelSelection {
  /// The env var (the `TEST_RUNNER_` prefix is stripped by the runner before the test reads it).
  public static let environmentKey = "COMMANDOS_CANARY_LABELS"

  public static func selectedAccounts(from environment: [String: String]) throws -> [MessagingAccount] {
    // Unset or blank → the full matrix, UNCHANGED (backward-compatible).
    guard let raw = environment[environmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    else { return MessagingAccount.allCases }
    let requested = raw.split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard !requested.isEmpty else { return MessagingAccount.allCases }
    let accountByLabel = Dictionary(
      uniqueKeysWithValues: MessagingAccount.allCases.map { ($0.rawValue, $0) })
    var selected: Set<MessagingAccount> = []
    for label in requested {
      // An unknown label fails LOUDLY — never a silent fall-back to the full matrix.
      guard let account = accountByLabel[label] else {
        throw CanaryLabelSelectionError.unknownLabel(label)
      }
      selected.insert(account)
    }
    // Deterministic: emit in allCases order (duplicates already collapsed by the set), not input order.
    return MessagingAccount.allCases.filter { selected.contains($0) }
  }
}

/// An allowlist label that does not name a known account — surfaced so a typo fails loudly (never a silent
/// fall-back to the full matrix, which would spend an account the operator meant to exclude).
public enum CanaryLabelSelectionError: Error, Equatable {
  case unknownLabel(String)
}
