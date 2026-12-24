import CommandOSShell
import XCTest

/// review-hres SH2 + LO4: what a sheet leaves for after it runs at that sheet's dismissal, once — never at
/// another sheet's close, as a surprise sign-in or a NEW agent's start.
final class SheetFollowUpTests: XCTestCase {
  /// ⟲ The showing that left it closes: its action, once.
  func testTheShowingThatLeftItRunsItOnce() {
    var followUp = SheetFollowUp<String>()
    let history = followUp.presented()
    followUp.leave("sign in", by: history)

    XCTAssertEqual(followUp.dismissed(history), "sign in")
    XCTAssertNil(followUp.dismissed(history), "it ran twice")
  }

  /// ⟲ Another showing's dismissal never runs it: History left a start and its onDismiss never came; Show
  /// Handoff's close, later, starts nothing.
  func testAnotherShowingsDismissalNeverRunsIt() {
    var followUp = SheetFollowUp<String>()
    let history = followUp.presented()
    let handoff = followUp.presented()
    followUp.leave("start a new agent", by: history)

    XCTAssertNil(followUp.dismissed(handoff))
  }

  /// ⟲ A new showing drops what an earlier one left: History's onDismiss, coming late after Show Handoff
  /// opened, finds nothing to run.
  func testANewShowingDropsWhatAnEarlierOneLeft() {
    var followUp = SheetFollowUp<String>()
    let history = followUp.presented()
    followUp.leave("start a new agent", by: history)
    _ = followUp.presented()

    XCTAssertNil(followUp.dismissed(history))
  }
}
