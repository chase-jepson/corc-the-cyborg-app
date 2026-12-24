import SettingsCore
import XCTest

/// A4/A5 — SettingsCore owns `commandos.settings.*` and nothing else, so a reset can never clear the
/// usage opt-ins, recents or AppKit window state.
final class SettingsKeyspaceTests: XCTestCase {
  func testOwnsOnlyNamedKeysUnderTheSettingsPrefix() {
    XCTAssertTrue(SettingsKeyspace.owns("commandos.settings.terminal.fontSize"))
    XCTAssertTrue(SettingsKeyspace.owns("commandos.settings.general.shellProgram"))

    XCTAssertFalse(SettingsKeyspace.owns("commandos.usage.enabled"))
    XCTAssertFalse(SettingsKeyspace.owns("commandos.usage.alertsEnabled"))
    XCTAssertFalse(SettingsKeyspace.owns("commandos.usage.sidebarExpanded"))
    XCTAssertFalse(SettingsKeyspace.owns("commandos.recentProjectPaths"))
    XCTAssertFalse(SettingsKeyspace.owns("NotificationsOffNoticeDismissed"))
    XCTAssertFalse(SettingsKeyspace.owns("NSWindow Frame main"))
    XCTAssertFalse(SettingsKeyspace.owns("commandos.settingsBackup"))
    XCTAssertFalse(SettingsKeyspace.owns("commandos.settings."))
  }
}
