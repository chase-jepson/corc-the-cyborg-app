import XCTest
@testable import SessionPaneCore

final class WaitingAlertTextTests: XCTestCase {
  func testBodyIsTheProjectNameInYourFolder() {
    let metadata = SessionPaneMetadata(kind: .agent, label: "Claude", projectID: "/private/tmp/work/command-os")
    XCTAssertEqual(WaitingAlertText.title(for: metadata), "Claude is waiting on you")
    XCTAssertEqual(WaitingAlertText.body(for: metadata), "command-os")
  }

  func testBodyAddsTheBranchInAnOwnCopy() {
    let metadata = SessionPaneMetadata(
      kind: .agent, label: "Claude", projectID: "/private/tmp/work/command-os", worktreeBranch: "cos/fix-login")
    XCTAssertEqual(WaitingAlertText.body(for: metadata), "command-os · cos/fix-login")
  }

  /// QA 2026-09-30: Settings still said alerts come "only while CommandOS is not the frontmost app",
  /// untrue since waiting alerts also come for agents you can't see (d1214ff). It says what Help's
  /// Notifications topic says.
  func testTheSettingsFooterSaysWhenAlertsComeWhileCommandOSIsInFront() {
    let footer = WaitingAlertText.settingsFooter
    XCTAssertFalse(footer.contains("not the frontmost"), footer)
    XCTAssertEqual(
      footer,
      "Posts a notification when an agent goes quiet and is probably waiting on you. While Corc is the "
        + "active app, it comes only for agents you can't see: in another project, hidden behind a maximized "
        + "session or the Single layout, or in a minimized or closed window. Turning this off also removes "
        + "those already shown.")
  }
}
