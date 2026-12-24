import Observation
import SessionAllocation
import SettingsCore
import XCTest

/// The store over an injected `UserDefaults` suite: defaults, clamps, persistence, reset scope (A5)
/// and the change callbacks non-view consumers use (A4).
@MainActor
final class SettingsStoreTests: XCTestCase {
  private var suite: TestDefaults?
  private var defaults: UserDefaults!

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("SettingsStoreTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    suite?.remove()
    defaults = nil
    try await super.tearDown()
  }

  // MARK: Defaults (P3: today's behavior, except scrollback 10,000; A11: opus since 2026-09-30)

  func testAnEmptySuiteReadsTheShippedDefaults() {
    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.launchKind, .shell)
    XCTAssertEqual(store.shellProgram, "zsh")
    XCTAssertEqual(store.defaultProvider, .claude)
    XCTAssertEqual(store.model(for: .claude), "opus")
    XCTAssertEqual(store.model(for: .codex), "gpt-6-sol")
    XCTAssertEqual(store.terminalFont, .automatic)
    XCTAssertEqual(store.terminalFontSize, 13)
    XCTAssertEqual(store.terminalScrollbackLines, 10_000)
    XCTAssertEqual(store.terminalOptionKey, .meta)
    XCTAssertEqual(store.editorFontSize, 13)
    XCTAssertEqual(store.editorFont, .automatic)
    XCTAssertEqual(store.editorTabSize, 4)
    XCTAssertTrue(store.editorInsertSpaces)
    XCTAssertTrue(store.editorDetectIndentation)
    XCTAssertEqual(store.editorTheme, .automatic)
    XCTAssertTrue(store.editorWrapsLines)
    XCTAssertTrue(store.editorShowsLineNumbers)
    XCTAssertTrue(store.waitingAlertsEnabled)
  }

  // MARK: Menu bar icon (#85)

  func testTheMenuBarIconIsOnByDefaultAndTheChoiceSurvivesANewStoreAndAReset() {
    let first = SettingsStore(defaults: defaults)
    XCTAssertTrue(first.showsMenuBarIcon)
    first.showsMenuBarIcon = false
    XCTAssertFalse(SettingsStore(defaults: defaults).showsMenuBarIcon)
    first.reset()
    XCTAssertTrue(first.showsMenuBarIcon)
  }

  func testFilesAndAutoSaveSettingsRoundTripAndReset() {
    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.filesHiddenNames, [])
    XCTAssertFalse(store.editorAutoSave)
    store.filesHiddenNames = ["dist", " .cache ", "dist", "bad/name", ".."]
    store.editorAutoSave = true
    let reopened = SettingsStore(defaults: defaults)
    XCTAssertEqual(reopened.filesHiddenNames, [".cache", "dist"])
    XCTAssertTrue(reopened.editorAutoSave)
    store.reset()
    XCTAssertEqual(store.filesHiddenNames, [])
    XCTAssertFalse(store.editorAutoSave)
  }

  // MARK: Persistence

  func testEveryValueSurvivesANewStoreOnTheSameSuite() {
    let first = SettingsStore(defaults: defaults)
    first.launchKind = .agent
    XCTAssertNil(first.setShellProgram("fish"))
    first.defaultProvider = .codex
    XCTAssertNil(first.setModel("sonnet", for: .claude))
    XCTAssertNil(first.setModel("gpt-6-luna", for: .codex))
    first.terminalFont = .family("JetBrainsMono Nerd Font Mono")
    first.terminalFontSize = 15
    first.terminalScrollbackLines = 20_000
    first.terminalOptionKey = .compose
    first.editorFontSize = 16
    first.editorTheme = .dark
    first.editorWrapsLines = false
    first.editorShowsLineNumbers = false
    first.waitingAlertsEnabled = false

    let second = SettingsStore(defaults: defaults)
    XCTAssertEqual(second.launchKind, .agent)
    XCTAssertEqual(second.shellProgram, "fish")
    XCTAssertEqual(second.defaultProvider, .codex)
    XCTAssertEqual(second.model(for: .claude), "sonnet")
    XCTAssertEqual(second.model(for: .codex), "gpt-6-luna")
    XCTAssertEqual(second.terminalFont, .family("JetBrainsMono Nerd Font Mono"))
    XCTAssertEqual(second.terminalFontSize, 15)
    XCTAssertEqual(second.terminalScrollbackLines, 20_000)
    XCTAssertEqual(second.terminalOptionKey, .compose)
    XCTAssertEqual(second.editorFontSize, 16)
    XCTAssertEqual(second.editorTheme, .dark)
    XCTAssertFalse(second.editorWrapsLines)
    XCTAssertFalse(second.editorShowsLineNumbers)
    XCTAssertFalse(second.waitingAlertsEnabled)
  }

  // MARK: Clamps and validation

  func testFontSizesClampToNineThroughTwentyFour() {
    let store = SettingsStore(defaults: defaults)
    store.terminalFontSize = 4
    store.editorFontSize = 99
    XCTAssertEqual(store.terminalFontSize, 9)
    XCTAssertEqual(store.editorFontSize, 24)
    XCTAssertEqual(SettingsStore(defaults: defaults).terminalFontSize, 9, "the clamped value is what is stored")
  }

  // A6: cap 50,000 (not §3's 100,000).
  func testScrollbackClampsToOneThousandThroughFiftyThousand() {
    let store = SettingsStore(defaults: defaults)
    store.terminalScrollbackLines = 10
    XCTAssertEqual(store.terminalScrollbackLines, 1_000)
    store.terminalScrollbackLines = 100_000
    XCTAssertEqual(store.terminalScrollbackLines, 50_000)
  }

  func testAnInvalidShellProgramIsRefusedAndTheLastGoodOneKept() {
    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.setShellProgram("/bin/zsh"), .containsSlash)
    XCTAssertEqual(store.setShellProgram("zsh -l"), .containsWhitespace)
    XCTAssertEqual(store.setShellProgram(""), .empty)
    XCTAssertEqual(store.shellProgram, "zsh")
    XCTAssertNil(defaults.object(forKey: SettingKey.shellProgram.rawValue), "nothing was written")
  }

  func testAnEmptyModelIsRefused() {
    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.setModel("  ", for: .codex), .empty)
    XCTAssertEqual(store.model(for: .codex), "gpt-6-sol")
  }

  func testABlankFontFamilyMeansAutomatic() {
    let store = SettingsStore(defaults: defaults)
    store.terminalFont = .family("  ")
    XCTAssertEqual(store.terminalFont, .automatic)
  }

  /// A hand-edited or older value must not crash or reach a consumer out of range.
  func testOutOfRangeOrMalformedStoredValuesReadSafely() {
    defaults.set(1e300, forKey: SettingKey.terminalFontSize.rawValue)
    defaults.set(-5, forKey: SettingKey.editorFontSize.rawValue)
    defaults.set(Double.nan, forKey: SettingKey.terminalScrollbackLines.rawValue)
    defaults.set("/bin/zsh", forKey: SettingKey.shellProgram.rawValue)
    defaults.set("", forKey: SettingKey.claudeModel.rawValue)
    defaults.set("rocket", forKey: SettingKey.launchKind.rawValue)
    defaults.set("gemini", forKey: SettingKey.defaultProvider.rawValue)
    defaults.set("sepia", forKey: SettingKey.editorTheme.rawValue)
    defaults.set("hyper", forKey: SettingKey.terminalOptionKey.rawValue)
    defaults.set(42, forKey: SettingKey.terminalFontFamily.rawValue)
    defaults.set("yes", forKey: SettingKey.waitingAlerts.rawValue)

    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.terminalFontSize, 24)
    XCTAssertEqual(store.editorFontSize, 9)
    XCTAssertEqual(store.terminalScrollbackLines, 10_000)
    XCTAssertEqual(store.shellProgram, "zsh")
    XCTAssertEqual(store.model(for: .claude), "opus")
    XCTAssertEqual(store.launchKind, .shell)
    XCTAssertEqual(store.defaultProvider, .claude)
    XCTAssertEqual(store.editorTheme, .automatic)
    XCTAssertEqual(store.terminalOptionKey, .meta)
    XCTAssertEqual(store.terminalFont, .automatic)
    XCTAssertTrue(store.waitingAlertsEnabled)
  }

  // F3: `defaults write … -bool YES` on a number key must not read as 1 (clamped to 9).
  func testABoolStoredForANumberReadsAsTheDefault() {
    defaults.set(true, forKey: SettingKey.editorFontSize.rawValue)
    defaults.set(false, forKey: SettingKey.terminalScrollbackLines.rawValue)
    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.editorFontSize, 13)
    XCTAssertEqual(store.terminalScrollbackLines, 10_000)
  }

  // MARK: Reset (A5)

  /// Every key the app stores outside `commandos.settings.*`, with a value that is not its default.
  private static let foreignKeys: [String: Any] = [
    "commandos.recentProjectPaths": ["/private/tmp/project-a", "/private/tmp/project-b"],
    "commandos.usage.enabled": true,
    "commandos.usage.alertsEnabled": true,
    "commandos.usage.sidebarExpanded": false,
    "NotificationsOffNoticeDismissed": true,
    "NSWindow Frame main": "0 0 1280 820 0 0 1512 944",
    "NSSplitView Subview Frames workspace": ["0,0,300,800,NO,NO"],
    "NSNavLastRootDirectory": "~/projects",
    "workspace.columnsFraction": 0.5,
    "files.treeFraction": 0.3,
    "commandos.settingsBackup": "not ours",
  ]

  func testResetClearsEverySettingsKeyAndNoOtherKey() {
    for (key, value) in Self.foreignKeys { defaults.set(value, forKey: key) }
    // Only the stored setting turns Codex writes on (A20): seed its key, as corc3 does.
    defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    defaults.set(true, forKey: SettingKey.automationCodexLimitContinue.rawValue)
    let store = SettingsStore(defaults: defaults)
    store.launchKind = .agent
    store.setShellProgram("fish")
    store.appTheme = .claudeDark
    store.defaultProvider = .codex
    store.setModel("sonnet", for: .claude)
    store.setModel("gpt-6-luna", for: .codex)
    store.terminalFont = .family("Hack Nerd Font Mono")
    store.terminalFontSize = 18
    store.terminalScrollbackLines = 30_000
    store.terminalOptionKey = .compose
    store.editorFontSize = 20
    store.editorFont = .family("Menlo")
    store.editorTabSize = 2
    store.editorInsertSpaces = false
    store.editorDetectIndentation = false
    store.editorTheme = .light
    store.editorWrapsLines = false
    store.editorShowsLineNumbers = false
    store.editorAutoSave = true
    store.filesHiddenNames = ["dist"]
    store.waitingAlertsEnabled = false
    store.showsMenuBarIcon = false
    store.automation = AutomationSettings(
      rotation: .off, rotationPendingPercent: 60, rotationForcePercent: 80, rotationTokenCap: 200_000,
      rotationNoticeMinutes: 4, rotationBudgetTurns: 20, rotationBudgetWorkingMinutes: 60, usesClaudeStatusLine: false,
      messagesEnabled: false, limitPolicy: .keepWorking, preemptPercent: 80, preemptsAutomatically: true,
      usageMovesPerDay: 1, allowedVersions: AllowedVersions([.codex: ["0.157.1"]]))
    store.showsCorc = false
    store.corcFloatsWhenMinimized = false
    store.corcStaysOnTopWhileFloating = false
    store.corcShowsAsksInBubble = false
    store.corcSoundsEnabled = true
    store.corcAnimates = false
    store.corcSize = .large
    for key in SettingKey.allCases {
      XCTAssertNotNil(defaults.object(forKey: key.rawValue), "seeded \(key.rawValue)")
    }

    store.reset()

    for key in SettingKey.allCases {
      XCTAssertNil(defaults.object(forKey: key.rawValue), "reset \(key.rawValue)")
    }
    for (key, value) in Self.foreignKeys {
      let stored = defaults.object(forKey: key) as? NSObject
      XCTAssertEqual(stored, value as? NSObject, "kept \(key)")
    }
  }

  func testResetBringsBackTheDefaultsLive() {
    let store = SettingsStore(defaults: defaults)
    store.editorTheme = .dark
    store.waitingAlertsEnabled = false
    store.reset()
    XCTAssertEqual(store.editorTheme, .automatic)
    XCTAssertTrue(store.waitingAlertsEnabled)
  }

  // MARK: Change callbacks (A4: non-view consumers)

  func testACallbackRunsOnlyForItsKeysAndOnlyOnARealChange() {
    let store = SettingsStore(defaults: defaults)
    var seen: [SettingKey] = []
    store.onChange(of: [.terminalFontFamily, .terminalFontSize]) { seen.append($0.key) }

    store.terminalFontSize = 15
    store.editorFontSize = 15
    store.waitingAlertsEnabled = false
    store.terminalFontSize = 15
    store.terminalScrollbackLines = 20_000
    store.terminalFont = .family("Hack Nerd Font Mono")

    XCTAssertEqual(seen, [.terminalFontSize, .terminalFontFamily], "unrelated changes and repeats never call back")
  }

  func testAClampedWriteThatChangesNothingDoesNotCallBack() {
    let store = SettingsStore(defaults: defaults)
    store.terminalFontSize = 24
    var calls = 0
    store.onChange(of: [.terminalFontSize]) { _ in calls += 1 }
    store.terminalFontSize = 30
    XCTAssertEqual(calls, 0)
  }

  /// "Reset re-applies live effects" (A5): consumers hear about each key reset changed.
  func testResetCallsBackForEachKeyItChanged() {
    let store = SettingsStore(defaults: defaults)
    store.waitingAlertsEnabled = false
    store.terminalFontSize = 20
    var seen: Set<SettingKey> = []
    store.onChange(of: Set(SettingKey.allCases)) { seen.insert($0.key) }
    store.reset()
    XCTAssertEqual(seen, [.waitingAlerts, .terminalFontSize])
  }

  /// N6: a reset that turns waiting alerts back on must not prompt for permission, so consumers can
  /// tell a reset from a change made on purpose.
  func testCallbacksSayWhetherAResetMadeTheChange() {
    let store = SettingsStore(defaults: defaults)
    var changes: [SettingChange] = []
    store.onChange(of: [.waitingAlerts]) { changes.append($0) }
    store.waitingAlertsEnabled = false
    store.reset()
    XCTAssertEqual(
      changes,
      [SettingChange(key: .waitingAlerts, isReset: false), SettingChange(key: .waitingAlerts, isReset: true)])
  }

  func testLaunchDefaultsAreTheCurrentValues() {
    let store = SettingsStore(defaults: defaults)
    store.launchKind = .agent
    store.setShellProgram("fish")
    store.defaultProvider = .codex
    store.setModel("sonnet", for: .claude)
    let launch = store.launchDefaults
    XCTAssertEqual(launch.launchKind, .agent)
    XCTAssertEqual(launch.shellProgram, "fish")
    XCTAssertEqual(launch.provider, .codex)
    XCTAssertEqual(launch.model(for: .claude), "sonnet")
    XCTAssertEqual(launch.model(for: .codex), "gpt-6-sol")
  }
}

/// A7 support: a view that reads one setting redraws only when THAT setting changes — a terminal cell
/// reading the font size must not redraw (and risk a resize) when the editor theme changes.
@MainActor
final class SettingsStoreObservationTests: XCTestCase {
  private final class Flag: @unchecked Sendable {
    var isSet = false
  }

  private var suite: TestDefaults?
  private var defaults: UserDefaults!

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("SettingsStoreObservationTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    suite?.remove()
    defaults = nil
    try await super.tearDown()
  }

  private func observing<Value>(_ store: SettingsStore, _ read: @escaping (SettingsStore) -> Value) -> Flag {
    let flag = Flag()
    withObservationTracking {
      _ = read(store)
    } onChange: {
      flag.isSet = true
    }
    return flag
  }

  func testAReaderOfOneSettingIsNotToldAboutAnother() {
    let store = SettingsStore(defaults: defaults)
    let fontSizeReader = observing(store) { $0.terminalFontSize }
    store.editorTheme = .dark
    store.waitingAlertsEnabled = false
    store.setShellProgram("fish")
    store.setModel("sonnet", for: .claude)
    XCTAssertFalse(fontSizeReader.isSet)
  }

  func testAReaderIsToldWhenItsSettingChanges() {
    let store = SettingsStore(defaults: defaults)
    let fontSizeReader = observing(store) { $0.terminalFontSize }
    store.terminalFontSize = 18
    XCTAssertTrue(fontSizeReader.isSet)
  }

  func testAModelReaderFollowsOnlyItsProvider() {
    let store = SettingsStore(defaults: defaults)
    let codexReader = observing(store) { $0.model(for: .codex) }
    store.setModel("sonnet", for: .claude)
    XCTAssertFalse(codexReader.isSet)
    store.setModel("gpt-6-luna", for: .codex)
    XCTAssertTrue(codexReader.isSet)
  }

  /// N2: a launch bar takes the defaults once, as initial state. The view that builds it (inside the
  /// workspace split) must not redraw when a default changes or while one is typed.
  func testReadingTheLaunchDefaultsIsNotObserved() {
    let store = SettingsStore(defaults: defaults)
    let launchReader = observing(store) { $0.launchDefaults }
    store.launchKind = .agent
    store.setShellProgram("fish")
    store.defaultProvider = .codex
    store.setModel("sonnet", for: .claude)
    store.setModel("gpt-6-luna", for: .codex)
    XCTAssertFalse(launchReader.isSet)
  }

  func testResetTellsTheReadersOfWhatItChanged() {
    let store = SettingsStore(defaults: defaults)
    store.editorTheme = .dark
    let themeReader = observing(store) { $0.editorTheme }
    let fontSizeReader = observing(store) { $0.terminalFontSize }
    store.reset()
    XCTAssertTrue(themeReader.isSet)
    XCTAssertFalse(fontSizeReader.isSet, "the font size was already the default")
  }
}
