import XCTest

/// #85: the menu bar icon. The App has no test target, so these pin SOURCE TEXT: the scene is a `MenuBarExtra`
/// inserted by the Settings switch, it reads panes the waiting monitor's existing poll fills, and the menu files
/// run no timer or polling of their own. The menu's rows are tested in SessionPaneCore (`MenuBarMenuTests`).
final class MenuBarIconSourceTests: XCTestCase {
  private let menuFiles = ["App/Sources/MenuBar/CorcMenuBarExtra.swift", "App/Sources/MenuBar/MenuBarPaneList.swift"]

  /// ⟲ The icon is inserted only while Settings ▸ General's switch is on.
  func testTheSceneIsAMenuBarExtraInsertedByTheSetting() throws {
    let scene = try CorcPin.code("App/Sources/MenuBar/CorcMenuBarExtra.swift")
    XCTAssertTrue(scene.contains("MenuBarExtra(isInserted: $settings.showsMenuBarIcon)"))
    let app = try CorcPin.code("App/Sources/CommandOSApp.swift")
    XCTAssertTrue(app.contains("CorcMenuBarExtra(model: model)"), "the app scene does not add the icon")
  }

  /// ⟲ No timer and no polling in the menu files: the icon reads what the waiting monitor's poll stores.
  func testTheMenuFilesRunNoTimerOrPolling() throws {
    for file in menuFiles {
      let source = try CorcPin.code(file)
      for word in ["Timer", "DispatchSource", "Task.sleep", "asyncAfter", "TimelineView", "AsyncStream"] {
        XCTAssertFalse(source.contains(word), "\(file) uses \(word)")
      }
    }
    let monitor = try CorcPin.code("App/Sources/Sessions/WaitingAlertMonitor.swift")
    XCTAssertEqual(monitor.components(separatedBy: "Timer.scheduledTimer").count - 1, 1, "the monitor gained a timer")
    XCTAssertTrue(monitor.contains("menuBarPanes?.update("))
  }

  /// The General tab has the switch.
  func testTheGeneralTabHasTheSwitch() throws {
    let tab = try CorcPin.code("App/Sources/Settings/GeneralSettingsTab.swift")
    XCTAssertTrue(tab.contains(#"Toggle("Show Corc in the menu bar", isOn: $settings.showsMenuBarIcon)"#))
  }
}
