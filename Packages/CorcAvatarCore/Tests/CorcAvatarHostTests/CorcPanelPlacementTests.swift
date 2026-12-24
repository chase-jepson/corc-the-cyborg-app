import XCTest

@testable import CorcAvatarHost

final class CorcPanelPlacementTests: XCTestCase {
  private func placement(_ workspace: CorcPanelPlacement.Workspace, shows: Bool = true, float: Bool = true, onTop: Bool = true) -> CorcPanelPlacement {
    CorcPanelPlacement(shows: shows, floatsWhenMinimized: float, onTopWhileFloating: onTop, workspace: workspace)
  }

  func testWhileTheWindowShowsCorcIsDockedWhateverTheFloatSettings() {
    XCTAssertEqual(placement(.showing), .docked)
    XCTAssertEqual(placement(.showing, float: false, onTop: false), .docked)
  }

  func testMinimizedOrClosedFloatsWhenTheSettingIsOn() {
    XCTAssertEqual(placement(.minimized), .floating(onTop: true))
    XCTAssertEqual(placement(.closed), .floating(onTop: true))
    XCTAssertEqual(placement(.closed, onTop: false), .floating(onTop: false))
  }

  func testMinimizedOrClosedWithFloatingOffHidesCorc() {
    XCTAssertEqual(placement(.minimized, float: false), .hidden)
    XCTAssertEqual(placement(.closed, float: false), .hidden)
  }

  func testShowCorcOffHidesCorcInEveryState() {
    for workspace: CorcPanelPlacement.Workspace in [.showing, .minimized, .closed] {
      XCTAssertEqual(placement(workspace, shows: false), .hidden)
    }
  }

  func testTheDirectorIsToldVisibleOnlyWhenPlacedUncoveredAndTheScreenIsLive() {
    func visible(_ placement: CorcPanelPlacement, uncovered: Bool = true, locked: Bool = false, asleep: Bool = false) -> Bool {
      CorcPanelVisibility(placement: placement, isUncovered: uncovered, isScreenLocked: locked, isScreenAsleep: asleep).isVisible
    }
    XCTAssertTrue(visible(.docked))
    XCTAssertTrue(visible(.floating(onTop: false)))
    XCTAssertFalse(visible(.hidden), "minimized with floating off")
    XCTAssertFalse(visible(.docked, uncovered: false), "occluded")
    XCTAssertFalse(visible(.docked, locked: true), "the screen is locked")
    XCTAssertFalse(visible(.docked, asleep: true), "the display sleeps")
  }

  func testMotionNeedsAnimateOnAndReduceMotionOff() {
    XCTAssertTrue(corcMotionAllowed(animates: true, reduceMotion: false))
    XCTAssertFalse(corcMotionAllowed(animates: false, reduceMotion: false))
    XCTAssertFalse(corcMotionAllowed(animates: true, reduceMotion: true))
  }
}
