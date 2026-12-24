import Foundation

/// The per-account turn ledger — the R2 enforcement mechanism (structural decision 5). It accumulates
/// turns per account and REFUSES a charge that would exceed the account's per-day cap, so a rerun
/// spiral aborts (remaining legs become blocked-class per O-2) instead of breaking the 25% cap.
public struct TurnLedger: Sendable, Equatable {
  private var used: [MessagingAccount: Int]
  private let caps: [MessagingAccount: Int]

  public init(caps: [MessagingAccount: Int]) {
    self.caps = caps
    self.used = [:]
  }

  public func usedTurns(for account: MessagingAccount) -> Int { used[account] ?? 0 }

  public enum Charge: Sendable, Equatable {
    case charged(TurnLedger)
    /// The charge would break the R2 cap — the run aborts and remaining legs go blocked-class (O-2).
    case wouldExceedCap(account: MessagingAccount, used: Int, cap: Int, requested: Int)
  }

  public func charge(_ turns: Int, to account: MessagingAccount) -> Charge {
    let current = used[account] ?? 0
    let cap = caps[account] ?? 0
    // MUTATION POINT (5c-6): the R2 cap check. Dropping it lets the ledger overspend past 25% of the
    // account's window — a rerun spiral would break the cap instead of aborting to blocked-class.
    if current + turns > cap {
      return .wouldExceedCap(account: account, used: current, cap: cap, requested: turns)
    }
    var next = self
    next.used[account] = current + turns
    return .charged(next)
  }
}

/// The live-run preflight. It renders the MANDATORY pre-run print (spec line 389) and gates the live
/// legs behind it: live legs may run ONLY after a COMPLETE print AND with every account clearing the
/// R2 cap. Suppressing the print (mutation 7) makes the gate deny.
public struct LiveRunPreflight: Sendable {
  public static let matrixHeader = "== MATRIX (4x4, idle+busy per cell) =="
  public static let turnTableHeader = "== PER-ACCOUNT TURN TABLE vs R2 CAP =="
  public static let r2Header = "== R2 CAP (<=25% of each 5-hour window / run day) =="
  public static let daySplitHeader = "== DAY SPLIT =="

  public let plan: MatrixPlan

  public init(plan: MatrixPlan = MatrixPlan()) {
    self.plan = plan
  }

  public func renderPreRunPrint() -> String {
    var lines: [String] = []
    lines.append(Self.matrixHeader)
    for cell in plan.cells {
      let kind = cell.isCanary ? "canary" : "cross"
      lines.append(
        "  \(cell.sender.rawValue) -> \(cell.recipient.rawValue)  [\(kind); idle+busy; day \(cell.day.rawValue)]")
    }

    lines.append(Self.daySplitHeader)
    lines.append("  day 1: canaries (self-pairs) + all Codex-recipient cells (rate-limit read observable)")
    lines.append("  day 2: Claude-recipient cells")
    lines.append("  day 3: semantics legs + degraded + outage")
    lines.append(
      "  day 3 turn budget: ~10 semantics legs x ~3 turns spread across accounts — each account well "
        + "under its cap (the matrix turn table below covers the day1/day2 direction load, the binding case)")

    lines.append(Self.r2Header)
    lines.append("  cap fraction = \(MatrixPlan.r2CapFraction); one retry per cell is included in the turns")

    lines.append(Self.turnTableHeader)
    lines.append("  account            win  cap  day1  day2  day3  clears")
    for account in MessagingAccount.allCases {
      let cap = plan.r2Cap(for: account)
      let d1 = plan.plannedTurns(for: account, on: .day1)
      let d2 = plan.plannedTurns(for: account, on: .day2)
      let d3 = plan.plannedTurns(for: account, on: .day3)
      let clears = (d1 <= cap && d2 <= cap && d3 <= cap) ? "yes" : "NO"
      let binding = account == .claudeWork ? "  <- binding (Max 5x)" : ""
      lines.append(
        "  \(account.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0)) "
          + "\(pad(account.fiveHourWindowTurns)) \(pad(cap)) \(pad(d1)) \(pad(d2)) \(pad(d3))  \(clears)\(binding)")
    }
    return lines.joined(separator: "\n")
  }

  /// The gate. Live legs run ONLY after a complete pre-run print with every account clearing the cap.
  public func authorizesLiveLegs() -> Bool {
    let printed = renderPreRunPrint()
    let complete =
      printed.contains(Self.matrixHeader) && printed.contains(Self.turnTableHeader)
      && printed.contains(Self.r2Header) && printed.contains(Self.daySplitHeader)
    return complete && plan.clearsR2Cap()
  }

  private func pad(_ value: Int) -> String {
    String(value).padding(toLength: 4, withPad: " ", startingAt: 0)
  }
}
