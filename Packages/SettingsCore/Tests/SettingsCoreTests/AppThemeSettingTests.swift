import Observation
import SettingsCore
import ThemeCore
import XCTest

/// The app theme setting (themes plan §4): System by default, stored as the theme's raw value, anything
/// unknown read as System, part of Reset, and observed on its own.
@MainActor
final class AppThemeSettingTests: XCTestCase {
  private var suite: TestDefaults?
  private var defaults: UserDefaults!

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("AppThemeSettingTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    suite?.remove()
    defaults = nil
    try await super.tearDown()
  }

  /// The theme was once shown as "Claude Dark". A value saved then still picks the same theme.
  func testAValueSavedUnderTheOldNameKeepsItsTheme() {
    XCTAssertEqual(ThemeID(rawValue: "claudeDark"), .claudeDark)
    XCTAssertEqual(ThemeID.claudeDark.rawValue, "claudeDark")
    XCTAssertEqual(ThemeID.claudeDark.displayName, "Coral Dark")
  }

  func testTheDefaultIsCorc() {
    XCTAssertEqual(SettingDefaults.appTheme, .corc)
    XCTAssertEqual(SettingsStore(defaults: defaults).appTheme, .corc)
  }

  func testAThemeIsStoredByItsRawValueAndReadBack() {
    let store = SettingsStore(defaults: defaults)
    store.appTheme = .harborLight
    XCTAssertEqual(defaults.string(forKey: "commandos.settings.general.appTheme"), "harborLight")
    XCTAssertEqual(SettingsStore(defaults: defaults).appTheme, .harborLight)
  }

  func testAnUnknownOrMistypedValueReadsAsTheDefault() {
    defaults.set("solarized", forKey: SettingKey.appTheme.rawValue)
    XCTAssertEqual(SettingsStore(defaults: defaults).appTheme, .corc)
    defaults.set(3, forKey: SettingKey.appTheme.rawValue)
    XCTAssertEqual(SettingsStore(defaults: defaults).appTheme, .corc)
  }

  func testResetBringsCorcBackAndSaysSo() {
    let store = SettingsStore(defaults: defaults)
    store.appTheme = .claudeDark
    var changes: [SettingChange] = []
    store.onChange(of: [.appTheme]) { changes.append($0) }
    store.reset()
    XCTAssertEqual(store.appTheme, .corc)
    XCTAssertNil(defaults.object(forKey: SettingKey.appTheme.rawValue))
    XCTAssertEqual(changes, [SettingChange(key: .appTheme, isReset: true)])
  }

  func testAChangeCallsBackOnceAndARepeatDoesNot() {
    let store = SettingsStore(defaults: defaults)
    var calls = 0
    store.onChange(of: [.appTheme]) { _ in calls += 1 }
    store.appTheme = .auroraDark
    store.appTheme = .auroraDark
    store.editorTheme = .dark
    XCTAssertEqual(calls, 1)
  }

  func testAThemeReaderIsToldOnlyAboutTheTheme() {
    let store = SettingsStore(defaults: defaults)
    let reader = Flag()
    withObservationTracking { _ = store.appTheme } onChange: { reader.isSet = true }
    store.editorTheme = .dark
    store.terminalFontSize = 18
    XCTAssertFalse(reader.isSet, "another setting")
    store.appTheme = .harborLight
    XCTAssertTrue(reader.isSet, "the theme")
  }

  func testEditorThemeMapsToTheEditorOverride() {
    XCTAssertEqual(EditorThemeSetting.automatic.override, .automatic)
    XCTAssertEqual(EditorThemeSetting.light.override, .light)
    XCTAssertEqual(EditorThemeSetting.dark.override, .dark)
  }

  private final class Flag: @unchecked Sendable {
    var isSet = false
  }
}
