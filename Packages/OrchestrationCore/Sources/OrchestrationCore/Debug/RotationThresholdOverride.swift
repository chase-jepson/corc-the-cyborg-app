#if DEBUG
import Foundation
import SessionRotation

/// Debug builds only (V1 F3.2, core-three §10): `--commandos-rotation-percent <n>` shows rotation pending
/// at n % and rotates anyway at n + 5 %, below Settings' 50–85 % floor, so a headed check can rotate a
/// small session. It is read from the launch arguments only: never stored, never shown in Settings. The
/// whole file is Debug only, so a Release build has none of it.
public struct RotationThresholdOverride: Sendable, Equatable {
  public static let argument = "--commandos-rotation-percent"
  /// The pending percents the flag takes: up to Settings' own top, so the forced one stays below 95 %.
  static let pendingPercents = 1...85
  static let forceGapPercent = 5

  public let pendingPercent: Int
  public let forcePercent: Int

  /// The override `arguments` name, or nil: the flag, then a whole number in `pendingPercents`.
  public static func parse(_ arguments: [String]) -> RotationThresholdOverride? {
    guard let flag = arguments.firstIndex(of: argument), arguments.indices.contains(flag + 1),
      let percent = Int(arguments[flag + 1]), pendingPercents.contains(percent)
    else { return nil }
    return RotationThresholdOverride(pendingPercent: percent, forcePercent: percent + forceGapPercent)
  }

  /// `trigger` with these thresholds; everything else as Settings has it.
  public func applied(to trigger: RotationTrigger) -> RotationTrigger {
    RotationTrigger(
      softThreshold: Double(pendingPercent) / 100, hardCeiling: Double(forcePercent) / 100,
      budgetTurns: trigger.budgetTurns, budgetWorkingTime: trigger.budgetWorkingTime, tokenCap: trigger.tokenCap,
      minimumNotice: trigger.minimumNotice, mode: trigger.mode, automaticPerHour: trigger.automaticPerHour,
      failuresBeforePause: trigger.failuresBeforePause)
  }
}
#endif
