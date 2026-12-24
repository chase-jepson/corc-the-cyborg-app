import Observation
import XCTest

@testable import SettingsCore

/// Settings ▸ Corc's keys (step 6 plan §4.8, I0): every key under `commandos.settings.corc.`, its default
/// and its validation. A stored value of the wrong type, or an unknown size, reads as the default.
@MainActor
final class CorcSettingsTests: XCTestCase {
  private var suite: TestDefaults?
  private var defaults: UserDefaults!

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("CorcSettingsTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    suite?.remove()
    defaults = nil
    try await super.tearDown()
  }

  func testTheCorcKeysAreExactlyThese() {
    XCTAssertEqual(
      SettingKey.corc.map(\.rawValue),
      [
        "commandos.settings.corc.show",
        "commandos.settings.corc.floatWhenMinimized",
        "commandos.settings.corc.alwaysOnTopWhileFloating",
        "commandos.settings.corc.showAsksInBubble",
        "commandos.settings.corc.sounds",
        "commandos.settings.corc.animate",
        "commandos.settings.corc.size",
      ])
  }

  /// ⟲ Plan §4.8: Show, Float, Always on top, Asks in the bubble and Animate are on; Sounds is OFF
  /// (Chase's ruling); the size is Medium, 100 pt (Small 64, Large 150).
  func testAnEmptySuiteReadsThePlansDefaults() {
    let store = SettingsStore(defaults: defaults)
    XCTAssertTrue(store.showsCorc)
    XCTAssertTrue(store.corcFloatsWhenMinimized)
    XCTAssertTrue(store.corcStaysOnTopWhileFloating)
    XCTAssertTrue(store.corcShowsAsksInBubble)
    XCTAssertFalse(store.corcSoundsEnabled, "Sounds default OFF")
    XCTAssertTrue(store.corcAnimates)
    XCTAssertEqual(store.corcSize, .medium)
    XCTAssertEqual([CorcSize.small, .medium, .large].map(\.points), [64, 100, 150])
    XCTAssertEqual(CorcSettings.standard.soundsEnabled, false)
  }

  func testAnEmptySuiteWritesNothing() {
    _ = SettingsStore(defaults: defaults)
    for key in SettingKey.corc { XCTAssertNil(defaults.object(forKey: key.rawValue), key.rawValue) }
  }

  /// ⟲ Every key round-trips through a second store on the same suite, as its own plist type.
  func testEveryCorcValueSurvivesANewStore() {
    let first = SettingsStore(defaults: defaults)
    first.showsCorc = false
    first.corcFloatsWhenMinimized = false
    first.corcStaysOnTopWhileFloating = false
    first.corcShowsAsksInBubble = false
    first.corcSoundsEnabled = true
    first.corcAnimates = false
    first.corcSize = .small

    XCTAssertEqual(defaults.object(forKey: "commandos.settings.corc.show") as? Bool, false)
    XCTAssertEqual(defaults.object(forKey: "commandos.settings.corc.sounds") as? Bool, true)
    XCTAssertEqual(defaults.object(forKey: "commandos.settings.corc.size") as? String, "small")

    let second = SettingsStore(defaults: defaults)
    XCTAssertFalse(second.showsCorc)
    XCTAssertFalse(second.corcFloatsWhenMinimized)
    XCTAssertFalse(second.corcStaysOnTopWhileFloating)
    XCTAssertFalse(second.corcShowsAsksInBubble)
    XCTAssertTrue(second.corcSoundsEnabled)
    XCTAssertFalse(second.corcAnimates)
    XCTAssertEqual(second.corcSize, .small)
  }

  func testEachSizeRoundTrips() {
    for size in CorcSize.allCases {
      let first = SettingsStore(defaults: defaults)
      first.corcSize = size
      XCTAssertEqual(SettingsStore(defaults: defaults).corcSize, size)
    }
  }

  /// ⟲ A hand-edited or older value falls back to the default: a size this build does not know, and a
  /// value of the wrong type for a switch (a string, a number).
  func testMalformedStoredValuesReadAsTheDefault() {
    defaults.set("huge", forKey: SettingKey.corcSize.rawValue)
    defaults.set("no", forKey: SettingKey.corcShow.rawValue)
    defaults.set(5, forKey: SettingKey.corcFloatWhenMinimized.rawValue)
    defaults.set("yes", forKey: SettingKey.corcSounds.rawValue)
    defaults.set(["x"], forKey: SettingKey.corcAnimate.rawValue)

    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.corcSize, .medium)
    XCTAssertTrue(store.showsCorc)
    XCTAssertTrue(store.corcFloatsWhenMinimized)
    XCTAssertFalse(store.corcSoundsEnabled, "a bad Sounds value must never turn sound on")
    XCTAssertTrue(store.corcAnimates)
  }

  func testASizeStoredAsANumberReadsAsTheDefault() {
    defaults.set(150, forKey: SettingKey.corcSize.rawValue)
    XCTAssertEqual(SettingsStore(defaults: defaults).corcSize, .medium)
  }

  /// ⟲ Reset (under `commandos.settings.`) clears the Corc keys and brings the defaults back live.
  func testResetClearsTheCorcKeys() {
    let store = SettingsStore(defaults: defaults)
    store.corcSoundsEnabled = true
    store.corcSize = .large
    store.reset()
    XCTAssertFalse(store.corcSoundsEnabled)
    XCTAssertEqual(store.corcSize, .medium)
    for key in SettingKey.corc { XCTAssertNil(defaults.object(forKey: key.rawValue), key.rawValue) }
    XCTAssertTrue(SettingsStore.resetScope.contains("commandos.settings.corc.size"))
  }

  /// A change calls back for its own key only, once.
  func testACorcChangeCallsBackForItsOwnKey() {
    let store = SettingsStore(defaults: defaults)
    var seen: [SettingKey] = []
    store.onChange(of: Set(SettingKey.corc)) { seen.append($0.key) }
    store.corcSize = .large
    store.corcSize = .large
    store.corcAnimates = false
    store.waitingAlertsEnabled = false
    XCTAssertEqual(seen, [.corcSize, .corcAnimate])
  }

  /// A view that reads one Corc setting is not redrawn by another setting (A7's rule, kept for Corc).
  func testAReaderOfOneCorcSettingIsNotToldAboutAnother() {
    let store = SettingsStore(defaults: defaults)
    final class Flag: @unchecked Sendable { var isSet = false }
    let sizeReader = Flag()
    withObservationTracking {
      _ = store.corcSize
    } onChange: {
      sizeReader.isSet = true
    }
    store.corcAnimates = false
    store.corcSoundsEnabled = true
    store.showsCorc = false
    XCTAssertFalse(sizeReader.isSet)
    store.corcSize = .small
    XCTAssertTrue(sizeReader.isSet)
  }
}
