import Foundation

// Pure post-update health check and rollback decision. An update restart is NOT Stop All: the
// Session Host and its fixture are never stopped by a rollback — only the app/helper pair reverts.

public struct AppHelperPair: Equatable {
  public let appVersion: String
  public let helperVersion: String

  public init(appVersion: String, helperVersion: String) {
    self.appVersion = appVersion
    self.helperVersion = helperVersion
  }
}

public enum HealthOutcome: Equatable {
  case healthy(AppHelperPair)
  case restoredLastKnownGood(AppHelperPair)
}

public enum UpdateHealthCheck {
  /// After relaunching the new version, a failed startup health check restores the last-known-good
  /// app/helper pair. The host is never stopped as part of this (that is the caller's invariant).
  public static func evaluate(
    candidate: AppHelperPair,
    lastKnownGood: AppHelperPair,
    candidateHealthy: Bool
  ) -> HealthOutcome {
    // MUTATION POINT D (failed health check must roll back): an unhealthy candidate restores the
    // last-known-good app/helper pair.
    return candidateHealthy ? .healthy(candidate) : .restoredLastKnownGood(lastKnownGood)
  }

  /// The restart path after an update must not stop the Session Host. This models that decision so a
  /// mutation that equates update-restart with Stop All is caught.
  public static func stopsHost(isUpdateRestart: Bool) -> Bool {
    // MUTATION POINT E (update restart != Stop All): an update restart never stops the host; only an
    // explicit Stop All does.
    return isUpdateRestart ? false : true
  }
}
