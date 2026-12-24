#if DEBUG
import Foundation
@testable import OrchestrationCore
import SessionRotation
import XCTest

/// V1 F3.2's Debug hook: `--commandos-rotation-percent <n>` rotates a small session — pending at n %,
/// forced at n + 5 % — from the launch arguments only, below Settings' 50–85 % floor.
final class RotationThresholdOverrideTests: XCTestCase {
  private let settings = RotationSettingsMapping.trigger(
    mode: .askFirst, pendingPercent: 70, forcePercent: 90, tokenCap: 400_000, noticeMinutes: 5, budgetTurns: 30,
    budgetWorkingMinutes: 60)

  /// ⟲ The flag and a whole number 1–85: pending n %, forced n + 5 %; every other setting as Settings has it.
  func testTheFlagSetsPendingAndForcedFromOneNumber() throws {
    let thresholds = try XCTUnwrap(RotationThresholdOverride.parse(["CommandOS", "--commandos-rotation-percent", "2"]))
    XCTAssertEqual(thresholds, RotationThresholdOverride(pendingPercent: 2, forcePercent: 7))
    XCTAssertEqual(
      thresholds.applied(to: settings),
      RotationTrigger(
        softThreshold: 0.02, hardCeiling: 0.07, budgetTurns: 30, budgetWorkingTime: 3600, tokenCap: 400_000,
        minimumNotice: 300, mode: .askFirst))
    XCTAssertEqual(
      RotationThresholdOverride.parse(["--commandos-rotation-percent", "85"]),
      RotationThresholdOverride(pendingPercent: 85, forcePercent: 90))
  }

  /// ⟲ No flag, no number, or a number out of 1–85: no override — Settings' thresholds run.
  func testAnythingElseIsNoOverride() {
    let flag = "--commandos-rotation-percent"
    let cases: [[String]] = [
      [], ["CommandOS"], [flag], [flag, "x"], [flag, "0"], [flag, "86"], [flag, "-3"], [flag, "2.5"],
      ["-commandos-rotation-percent", "2"], ["2", flag],
    ]
    for arguments in cases {
      XCTAssertNil(RotationThresholdOverride.parse(arguments), "\(arguments)")
    }
  }
}
#endif
