import Foundation

/// Settings ▸ Automation ▸ Context & rotation: "Rotation".
public enum RotationMode: String, Codable, Sendable, Equatable, CaseIterable {
  /// Rotate on its own at the next pause, after the pending banner and the minimum notice. Never at a full
  /// context: that always asks (Q115).
  case automatic
  /// Show the pending banner and wait for Rotate Now, also past the forced threshold.
  case askFirst
  /// The meter only. A full context still offers Start Fresh Session (PF17).
  case off
}

/// The rotation settings (plan §4, §7 P1-Q3, PF4, PF14), passed with every observation so a change in
/// Settings applies at the next one. Defaults are the provisional ones pending Chase.
///
/// `softThreshold`, `hardCeiling` and `budgetTurns` keep their v0 names: the App's offline status line
/// reads them until I1a removes it (A18d).
public struct RotationTrigger: Codable, Sendable, Equatable {
  /// "Show rotation pending at": fraction of the window. Default 0.70.
  public let softThreshold: Double
  /// "Rotate anyway at": Not Now no longer holds from here. Default 0.90.
  public let hardCeiling: Double
  /// Sessions with no reading: turns since the generation started. Default 40.
  public let budgetTurns: Int?
  /// Sessions with no reading: Working time since the generation started. Default 2 hours.
  public let budgetWorkingTime: TimeInterval?
  /// "Also rotate past N tokens" (PF4). Off by default.
  public let tokenCap: Int?
  /// The least time between the pending banner and an automatic start (PF14). Default 2 minutes.
  public let minimumNotice: TimeInterval
  public let mode: RotationMode
  /// Automatic rotations (usage moves included) per agent per hour (I16). Default 3.
  public let automaticPerHour: Int
  /// Failed rotations in a row that pause automatic rotation until Try Again. Default 2.
  public let failuresBeforePause: Int

  public init(
    softThreshold: Double = 0.70,
    hardCeiling: Double = 0.90,
    budgetTurns: Int? = 40,
    budgetWorkingTime: TimeInterval? = 2 * 60 * 60,
    tokenCap: Int? = nil,
    minimumNotice: TimeInterval = 2 * 60,
    mode: RotationMode = .automatic,
    automaticPerHour: Int = 3,
    failuresBeforePause: Int = 2
  ) {
    self.softThreshold = softThreshold
    self.hardCeiling = hardCeiling
    self.budgetTurns = budgetTurns
    self.budgetWorkingTime = budgetWorkingTime
    self.tokenCap = tokenCap
    self.minimumNotice = minimumNotice
    self.mode = mode
    self.automaticPerHour = automaticPerHour
    self.failuresBeforePause = failuresBeforePause
  }
}
