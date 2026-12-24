import SettingsCore
import XCTest

/// A2/A4/A5 — the one list of v1 keys. Reset clears exactly these, so the list is pinned here: a key
/// added or renamed must change this test on purpose.
final class SettingKeyTests: XCTestCase {
  func testTheV1KeysAreExactlyThese() {
    XCTAssertEqual(
      SettingKey.allCases.map(\.rawValue),
      [
        "commandos.settings.general.launchKind",
        "commandos.settings.general.shellProgram",
        "commandos.settings.general.appTheme",
        "commandos.settings.general.showMenuBarIcon",
        "commandos.settings.agents.defaultProvider",
        "commandos.settings.agents.claudeModel",
        "commandos.settings.agents.codexModel",
        "commandos.settings.terminal.fontFamily",
        "commandos.settings.terminal.fontSize",
        "commandos.settings.terminal.scrollbackLines",
        "commandos.settings.terminal.optionKey",
        "commandos.settings.editor.fontSize",
        "commandos.settings.editor.fontFamily",
        "commandos.settings.editor.tabSize",
        "commandos.settings.editor.insertSpaces",
        "commandos.settings.editor.detectIndentation",
        "commandos.settings.editor.theme",
        "commandos.settings.editor.wrapLines",
        "commandos.settings.editor.lineNumbers",
        "commandos.settings.editor.autoSave",
        "commandos.settings.files.hiddenNames",
        "commandos.settings.notifications.waitingAlerts",
      ] + SettingKey.automation.map(\.rawValue) + SettingKey.corc.map(\.rawValue))
    XCTAssertEqual(SettingKey.automation.count, 16, "the automation keys, pinned in AutomationSettingsTests")
    XCTAssertEqual(SettingKey.corc.count, 7, "the Corc keys, pinned in CorcSettingsTests")
  }

  func testEveryKeyIsInTheSettingsKeyspace() {
    for key in SettingKey.allCases {
      XCTAssertTrue(SettingsKeyspace.owns(key.rawValue), key.rawValue)
    }
  }

  // A4: "Show usage" and the 75/90 % alerts stay with UsageStore; SettingsCore never owns them.
  func testNoKeyIsAUsageKey() {
    for key in SettingKey.allCases {
      XCTAssertFalse(key.rawValue.hasPrefix("commandos.usage."), key.rawValue)
    }
  }

  func testResetScopeIsEveryV1KeyAndNothingElse() {
    XCTAssertEqual(SettingsStore.resetScope, SettingKey.allCases.map(\.rawValue))
  }
}
