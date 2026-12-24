import CoreGraphics
import XCTest

@testable import CorcAvatarHost

/// S4: which window is the workspace window, its state, and which notices count (`CorcWorkspaceRules`, the rules
/// the App's `CorcWorkspaceWatch` follows).
final class CorcWorkspaceRulesTests: XCTestCase {
  private func window(
    _ title: String, id: String? = nil, panel: Bool = false, titled: Bool = true, main: Bool = true,
    size: CGSize = CGSize(width: 800, height: 600), minimized: Bool = false, visible: Bool = true
  ) -> CorcWindowFacts {
    CorcWindowFacts(
      identifier: id, title: title, isPanel: panel, isTitled: titled, canBecomeMain: main, size: size,
      isMiniaturized: minimized, isVisible: visible)
  }

  /// ⟲ The scene id wins over size; a panel never counts, even with the id.
  func testTheSceneIDPicksTheWindowAndAPanelNeverCounts() {
    let windows = [
      window("Big", size: CGSize(width: 2000, height: 1200)),
      window("Corc", id: "workspace-corc", panel: true),
      window("api — Corc", id: "workspace-AppWindow-1", size: CGSize(width: 400, height: 300)),
    ]
    XCTAssertEqual(CorcWorkspaceRules.locate(in: windows, sceneID: "workspace"), 2)
  }

  /// ⟲ With no id match: the largest titled window that can be main, skipping Help, Playbooks and Settings.
  func testTheFallbackIsTheLargestTitledWindowThatIsNotHelpPlaybooksOrSettings() {
    let windows = [
      window("Help", size: CGSize(width: 3000, height: 2000)),
      window("Playbooks", size: CGSize(width: 3000, height: 2000)),
      window("General", id: "com_apple_SwiftUI_Settings_window", size: CGSize(width: 3000, height: 2000)),
      window("Untitled", titled: false, size: CGSize(width: 3000, height: 2000)),
      window("Sheet", main: false, size: CGSize(width: 3000, height: 2000)),
      window("Small"),
      window("Large", size: CGSize(width: 1400, height: 900)),
      window("Corc", panel: true, size: CGSize(width: 4000, height: 4000)),
    ]
    XCTAssertEqual(CorcWorkspaceRules.locate(in: windows, sceneID: "workspace"), 6)
    XCTAssertNil(CorcWorkspaceRules.locate(in: [window("Help"), window("Corc", panel: true)], sceneID: "workspace"))
  }

  /// ⟲ Minimized, showing, or closed (released, or only ordered out).
  func testTheStateOfTheWorkspaceWindow() {
    XCTAssertEqual(CorcWorkspaceRules.state(of: window("w", minimized: true, visible: false)), .minimized)
    XCTAssertEqual(CorcWorkspaceRules.state(of: window("w")), .showing)
    XCTAssertEqual(CorcWorkspaceRules.state(of: window("w", visible: false)), .closed)
    XCTAssertEqual(CorcWorkspaceRules.state(of: nil), .closed)
  }

  /// ⟲ A will-notice forces its state only for the workspace window itself; another window's will-notice is ignored.
  func testAWillNoticeForcesOnlyForTheWorkspaceWindow() {
    XCTAssertEqual(CorcWorkspaceRules.notice(from: .workspaceWindow, forcing: .minimized, appIsHidden: false), .look(forcing: .minimized))
    XCTAssertEqual(CorcWorkspaceRules.notice(from: .workspaceWindow, forcing: .closed, appIsHidden: false), .look(forcing: .closed))
    XCTAssertEqual(CorcWorkspaceRules.notice(from: .otherWindow, forcing: .closed, appIsHidden: false), .ignore, "Help closing is not the workspace closing")
    XCTAssertEqual(CorcWorkspaceRules.notice(from: .otherWindow, forcing: nil, appIsHidden: false), .look(forcing: nil), "another window's move or key: look again")
    XCTAssertEqual(CorcWorkspaceRules.notice(from: .notAWindow, forcing: nil, appIsHidden: false), .look(forcing: nil), "the app unhid")
  }

  /// ⟲ Corc's own panel never counts, and while the app is hidden (⌘H) nothing changes.
  func testCorcsPanelAndAHiddenAppChangeNothing() {
    for forced: CorcPanelPlacement.Workspace? in [nil, .minimized, .closed] {
      XCTAssertEqual(CorcWorkspaceRules.notice(from: .corcPanel, forcing: forced, appIsHidden: false), .ignore)
      for sender: CorcWorkspaceRules.Sender in [.notAWindow, .corcPanel, .workspaceWindow, .otherWindow] {
        XCTAssertEqual(CorcWorkspaceRules.notice(from: sender, forcing: forced, appIsHidden: true), .ignore, "⌘H: \(sender)")
      }
    }
  }
}
