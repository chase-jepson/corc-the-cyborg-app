import XCTest
@testable import SessionAllocation

/// Plan S4 #6 `MoveBudget` (gate A15, PF8, I23): a per-agent bound on usage moves in any 24 hours
/// stops Claude ↔ Codex bouncing; usage moves count toward the 3-per-hour automatic-rotation guard
/// (I16). Owner moves count but are never refused.
final class MoveBudgetTests: XCTestCase {
  private let now = LimitFixtures.t0
  private let hour: TimeInterval = 3_600

  private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

  /// ⟲ The PF8 default: two moves in 24 hours, then automatic moves wait.
  func testTheDailyBoundRefusesAThirdAutomaticMove() {
    let moves = [ago(20 * hour), ago(2 * hour)]
    XCTAssertEqual(
      MoveBudget().allowance(isAutomatic: true, usageMoves: moves, automaticRotations: [], now: now),
      .refused(.dailyBound(used: 2, limit: 2)))
    XCTAssertEqual(
      MoveBudget().allowance(isAutomatic: true, usageMoves: [ago(2 * hour)], automaticRotations: [], now: now),
      .allowed)
  }

  /// ⟲ The day rolls: a move just over 24 hours ago no longer counts.
  func testTheDayRolls() {
    let moves = [ago(24 * hour + 1), ago(2 * hour)]
    XCTAssertEqual(
      MoveBudget().allowance(isAutomatic: true, usageMoves: moves, automaticRotations: [], now: now), .allowed)
  }

  /// ⟲ A move the owner clicks is never refused by the bounds.
  func testAnOwnerMoveIsNeverRefused() {
    let moves = [ago(3 * hour), ago(2 * hour), ago(hour)]
    let rotations = [ago(60), ago(120), ago(180)]
    XCTAssertEqual(
      MoveBudget().allowance(isAutomatic: false, usageMoves: moves, automaticRotations: rotations, now: now),
      .allowed)
  }

  /// ⟲ Three automatic rotations in the last hour (any reason) hold an automatic usage move.
  func testTheHourlyRotationGuardHoldsAUsageMove() {
    let rotations = [ago(50 * 60), ago(30 * 60), ago(10 * 60)]
    XCTAssertEqual(
      MoveBudget().allowance(isAutomatic: true, usageMoves: [], automaticRotations: rotations, now: now),
      .refused(.hourlyBound(used: 3, limit: 3)))
    XCTAssertEqual(
      MoveBudget().allowance(
        isAutomatic: true, usageMoves: [], automaticRotations: [ago(hour + 1)] + rotations.dropFirst(), now: now),
      .allowed)
  }

  func testRefusalsSayWhyInPlainWords() {
    XCTAssertEqual(
      MoveBudgetRefusal.dailyBound(used: 2, limit: 2).text,
      "This session already moved 2 of 2 times today, so it waits.")
    XCTAssertEqual(
      MoveBudgetRefusal.hourlyBound(used: 3, limit: 3).text,
      "This session already rotated 3 of 3 times this hour, so it waits.")
  }
}
