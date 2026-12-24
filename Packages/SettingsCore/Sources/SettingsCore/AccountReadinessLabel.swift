import SessionAllocation

/// Each account's readiness as Settings ▸ Agents ▸ Accounts on This Mac shows it (plan §5.3).
public enum AccountReadinessLabel {
  /// With usage off, a found account can only read unknown, so the label says why.
  public static func text(_ readiness: AccountReadiness, isUsageOn: Bool) -> String {
    switch readiness {
    case .ready: "signed in"
    case .signedOut: "signed out"
    case .noSubscriptionSignIn: "not signed in to a plan"
    case .notInstalled: "not installed"
    case .noAccount: "no account folder"
    case .unknown: isUsageOn ? "unknown" : "unknown — usage is off"
    }
  }
}
