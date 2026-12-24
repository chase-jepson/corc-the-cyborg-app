import SessionRotation
import XCTest

@testable import OrchestrationCore

final class PaneAutomationBannerKindCorcCountsTests: XCTestCase {
  private let contextReasons: [RotationReason?] = [nil, .context, .contextFull, .tokens, .compaction]
  private let otherReasons: [RotationReason?] = [.budget, .usageNear, .usageLimit, .owner]
  private let dueStates: [RotationBannerState] = [
    .dueAtNextPause, .rotatingAtNextPause, .askFirst, .dependentsRunning(isContextFull: false),
  ]

  private func rotation(_ state: RotationBannerState, _ reason: RotationReason? = nil) -> PaneAutomationBannerKind {
    .rotation(state, reason: reason)
  }

  func testADueRotationForTheContextIsNearFull() {
    for state in dueStates {
      for reason in contextReasons {
        XCTAssertTrue(rotation(state, reason).isContextNearFull, "\(state) \(String(describing: reason))")
        XCTAssertFalse(rotation(state, reason).isAtUsageLimit, "\(state) \(String(describing: reason))")
      }
    }
  }

  func testADueRotationForAnotherReasonIsNotNearFull() {
    for state in dueStates {
      for reason in otherReasons {
        XCTAssertFalse(rotation(state, reason).isContextNearFull, "\(state) \(String(describing: reason))")
      }
    }
  }

  func testADueRotationForTheUsageLimitIsAtLimitAndOnlyThat() {
    for state in dueStates {
      XCTAssertTrue(rotation(state, .usageLimit).isAtUsageLimit, "\(state)")
      for reason in [RotationReason.usageNear, .budget, .owner, .context] {
        XCTAssertFalse(rotation(state, reason).isAtUsageLimit, "\(state) \(reason)")
      }
      XCTAssertFalse(rotation(state, nil).isAtUsageLimit)
    }
  }

  func testTheContextStatesAreNearFullWhateverTheReason() {
    let states: [RotationBannerState] = [
      .contextFull(hold: nil), .contextFullFailed(.youTyped), .unsentInputInFullSession(.youTyped),
      .buildingHandoff, .dependentsRunning(isContextFull: true),
    ]
    for state in states {
      for reason in contextReasons + otherReasons {
        XCTAssertTrue(rotation(state, reason).isContextNearFull, "\(state) \(String(describing: reason))")
      }
    }
  }

  func testTheDependentsHoldOfAFullContextIsNearFullAndAtLimitForTheUsageLimit() {
    let state = RotationBannerState.dependentsRunning(isContextFull: true)
    XCTAssertTrue(rotation(state, .usageLimit).isContextNearFull)
    XCTAssertTrue(rotation(state, .usageLimit).isAtUsageLimit)
    for reason in contextReasons + [.usageNear, .budget, .owner] {
      XCTAssertFalse(rotation(state, reason).isAtUsageLimit, "\(String(describing: reason))")
    }
  }

  func testTheLimitHoldsAreAtLimitWhateverTheReason() {
    let states: [RotationBannerState] = [.unsentInputAtLimit(.youTyped), .retryHold(.hourlyLimit, isAtLimit: true)]
    for state in states {
      for reason in contextReasons + otherReasons {
        XCTAssertTrue(rotation(state, reason).isAtUsageLimit, "\(state)")
        XCTAssertFalse(rotation(state, reason).isContextNearFull, "\(state)")
      }
    }
    XCTAssertFalse(rotation(.retryHold(.hourlyLimit, isAtLimit: false)).isAtUsageLimit)
  }

  func testOtherRotationStatesAreNeither() {
    let states: [RotationBannerState] = [
      .rotated, .awaitingPause, .writingHandoff, .automationOff, .failed(nil), .waiting(.notice),
      .startingFreshSession(canCancel: true), .movedToAnotherAccount, .keptWorkingAtSafePoint, .firstTurn,
      .backgroundProcesses(canRotateAnyway: true), .stoppedByYourInput(.youTyped),
      .retryHold(.hourlyLimit, isAtLimit: false),
    ]
    for state in states {
      for reason in contextReasons + otherReasons {
        XCTAssertFalse(rotation(state, reason).isContextNearFull, "\(state)")
        XCTAssertFalse(rotation(state, reason).isAtUsageLimit, "\(state)")
      }
    }
  }

  func testTheLimitBannerIsAtLimitAndNotOtherBanners() {
    XCTAssertTrue(PaneAutomationBannerKind.limit(account: "Claude", window: .fiveHour, next: .shouldContinue, handOffTo: nil).isAtUsageLimit)
    XCTAssertFalse(PaneAutomationBannerKind.nearLimit(account: "Claude", window: .weekly, handOffTo: "Codex").isAtUsageLimit)
    XCTAssertFalse(PaneAutomationBannerKind.breaker.isAtUsageLimit)
    XCTAssertFalse(PaneAutomationBannerKind.breaker.isContextNearFull)
    XCTAssertFalse(PaneAutomationBannerKind.limit(account: "Claude", window: .fiveHour, next: .shouldContinue, handOffTo: nil).isContextNearFull)
  }
}
