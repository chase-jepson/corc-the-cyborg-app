import Observation
import SessionAllocation
@testable import SettingsCore
import XCTest

/// Settings ▸ Automation's keys (core-three plan I1a #4): every key under `commandos.settings.automation.`,
/// each default the plan's provisional one (§7, all pending Chase), every number clamped into its range,
/// and the write gates (allowed versions, Codex writes) fail closed.
@MainActor
final class AutomationSettingsTests: XCTestCase {
  private var defaults: MemoryDefaults!

  override func setUp() async throws {
    try await super.setUp()
    defaults = MemoryDefaults()
  }

  // MARK: Keys and defaults

  func testTheAutomationKeysAreExactlyThese() {
    XCTAssertEqual(
      SettingKey.automation.map(\.rawValue),
      [
        "commandos.settings.automation.rotation",
        "commandos.settings.automation.rotationPendingPercent",
        "commandos.settings.automation.rotationForcePercent",
        "commandos.settings.automation.rotationTokenCap",
        "commandos.settings.automation.rotationNoticeMinutes",
        "commandos.settings.automation.rotationBudgetTurns",
        "commandos.settings.automation.rotationBudgetWorkingMinutes",
        "commandos.settings.automation.claudeStatusLine",
        "commandos.settings.automation.messages",
        "commandos.settings.automation.limitPolicy",
        "commandos.settings.automation.preemptPercent",
        "commandos.settings.automation.preemptAutomatic",
        "commandos.settings.automation.usageMovesPerDay",
        "commandos.settings.automation.allowedVersions",
        "commandos.settings.automation.typeIntoCodexSessions",
        "commandos.settings.automation.codexLimitContinue",
      ])
  }

  /// ⟲ The plan's provisional defaults (§7): rotation Ask first (Chase's Q112, 2026-10-12) at 70 / 90 %, no
  /// token cap, 2 min notice, 40 turns or 2 h with no reading, Claude's status line and messages on, wait and
  /// resume at a limit, a handoff offer at 90 % (not automatic), 2 usage moves a day, no version allowed by hand
  /// (every Claude version is written to, Chase's 2026-10-23 ruling), Codex writes off until the owner clicks the toggle.
  func testAnEmptySuiteReadsThePlansProvisionalDefaults() {
    let automation = SettingsStore(defaults: defaults).automation
    XCTAssertEqual(automation.rotation, .ask)
    XCTAssertEqual(automation.rotationPendingPercent, 70)
    XCTAssertEqual(automation.rotationForcePercent, 90)
    XCTAssertNil(automation.rotationTokenCap)
    XCTAssertEqual(automation.rotationNoticeMinutes, 2)
    XCTAssertEqual(automation.rotationBudgetTurns, 40)
    XCTAssertEqual(automation.rotationBudgetWorkingMinutes, 120)
    XCTAssertTrue(automation.usesClaudeStatusLine)
    XCTAssertTrue(automation.messagesEnabled)
    XCTAssertEqual(automation.limitPolicy, .waitAndResume)
    XCTAssertEqual(automation.preemptPercent, 90)
    XCTAssertFalse(automation.preemptsAutomatically)
    XCTAssertEqual(automation.usageMovesPerDay, 2)
    XCTAssertEqual(automation.allowedVersions.versions, [:])
    XCTAssertFalse(automation.codexWritesEnabled)
    XCTAssertEqual(automation, .standard)
  }

  /// ⟲ Q112 (Chase, 2026-10-12): an install with no saved Rotation setting starts on Ask first — the first
  /// install, and any setup whose owner never changed Rotation. A saved choice keeps its value.
  func testRotationStartsOnAskFirstWithNoSavedSetting() {
    XCTAssertEqual(SettingsStore(defaults: defaults).automation.rotation, .ask)
    defaults.set("automatic", forKey: SettingKey.automationRotation.rawValue)
    XCTAssertEqual(SettingsStore(defaults: defaults).automation.rotation, .automatic, "a saved choice stays")
  }

  /// ⟲ A20, CX7: Codex writes are read from the stored setting, which the toggle writes — a stored true reads on, a stored false
  /// or nothing reads off — and an edit of another automation setting keeps them as stored.
  func testCodexWritesAreReadFromTheStoredSetting() {
    XCTAssertFalse(SettingsStore(defaults: defaults).automation.codexWritesEnabled)
    defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    let store = SettingsStore(defaults: defaults)
    XCTAssertTrue(store.automation.codexWritesEnabled)
    store.automation.rotation = .automatic
    XCTAssertTrue(SettingsStore(defaults: defaults).automation.codexWritesEnabled)
    defaults.set(false, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    XCTAssertFalse(SettingsStore(defaults: defaults).automation.codexWritesEnabled)
  }

  /// ⟲ CX7 (Chase, 2026-11-01: off on main and in every install until #17 passes and he says yes): a true stored under the OLD
  /// key could only come from a `defaults write`, and that is not a click. It reads off, stays off through an edit, and a Reset
  /// leaves it alone.
  func testAnOldStoredCodexWritesFlagIsNotAClickAndReadsOff() {
    let old = "commandos.settings.automation.codexWritesEnabled"
    XCTAssertNotEqual(SettingKey.automationCodexWritesEnabled.rawValue, old)
    defaults.set(true, forKey: old)
    let store = SettingsStore(defaults: defaults)
    XCTAssertFalse(store.automation.codexWritesEnabled)
    XCTAssertFalse(store.typesIntoCodexSessions)
    store.automation.rotation = .automatic
    XCTAssertFalse(SettingsStore(defaults: defaults).automation.codexWritesEnabled)
  }

  /// ⟲ CX7: the toggle is off with nothing stored; a click stores it, a new store reads it, a click off stores that; and each
  /// change calls back with the one key, which is how the planner hears it (`AgentAutomationHub`).
  func testTheToggleIsOffUntilClickedAndTellsTheAutomationObservers() {
    let store = SettingsStore(defaults: defaults)
    XCTAssertFalse(store.typesIntoCodexSessions)
    XCTAssertNil(defaults.object(forKey: SettingKey.automationCodexWritesEnabled.rawValue), "reading stores nothing")
    var changes: [SettingChange] = []
    store.onChange(of: Set(SettingKey.automation)) { changes.append($0) }
    store.typesIntoCodexSessions = true
    XCTAssertTrue(store.automation.codexWritesEnabled)
    XCTAssertEqual(changes, [SettingChange(key: .automationCodexWritesEnabled, isReset: false)])
    XCTAssertTrue(SettingsStore(defaults: defaults).automation.codexWritesEnabled)
    store.typesIntoCodexSessions = false
    XCTAssertFalse(store.automation.codexWritesEnabled)
    XCTAssertEqual(changes.count, 2)
    XCTAssertEqual(defaults.object(forKey: SettingKey.automationCodexWritesEnabled.rawValue) as? Bool, false)
    XCTAssertFalse(SettingsStore(defaults: defaults).automation.codexLimitContinue, "the limit's switch never moves with it")
  }

  /// ⟲ CX7: a copy from before a click, written back whole, never undoes the click or carries a flag in.
  func testAStaleWholeValueKeepsTheClick() {
    let store = SettingsStore(defaults: defaults)
    var stale = store.automation
    store.typesIntoCodexSessions = true
    stale.rotation = .off
    store.automation = stale
    XCTAssertTrue(store.automation.codexWritesEnabled)
    XCTAssertEqual(store.automation.rotation, .off)
  }

  /// ⟲ CX5, D1: the limit continue's own switch is off with nothing stored, read from the stored setting alone, and kept by an edit of
  /// another setting. It says nothing of Codex writes, and they say nothing of it.
  func testTheLimitContinueSwitchIsOffUntilStored() {
    XCTAssertFalse(SettingsStore(defaults: defaults).automation.codexLimitContinue)
    XCTAssertFalse(AutomationSettings.standard.codexLimitContinue)
    defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    XCTAssertFalse(SettingsStore(defaults: defaults).automation.codexLimitContinue, "writes on leave it off")
    defaults.set(false, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    defaults.set(true, forKey: SettingKey.automationCodexLimitContinue.rawValue)
    let store = SettingsStore(defaults: defaults)
    XCTAssertTrue(store.automation.codexLimitContinue)
    XCTAssertFalse(store.automation.codexWritesEnabled, "it leaves writes off")
    store.automation.rotation = .automatic
    XCTAssertTrue(SettingsStore(defaults: defaults).automation.codexLimitContinue)
  }

  /// ⟲ A whole value from another store, or a copy written back after Reset Settings, doesn't carry the switch in.
  func testAWholeValueDoesNotCarryTheLimitContinueSwitch() {
    let other = MemoryDefaults()
    other.set(true, forKey: SettingKey.automationCodexLimitContinue.rawValue)
    let store = SettingsStore(defaults: defaults)
    store.automation = SettingsStore(defaults: other).automation
    XCTAssertFalse(store.automation.codexLimitContinue)
    XCTAssertNil(defaults.object(forKey: SettingKey.automationCodexLimitContinue.rawValue))
    defaults.set(true, forKey: SettingKey.automationCodexLimitContinue.rawValue)
    let onStore = SettingsStore(defaults: defaults)
    let copy = onStore.automation
    onStore.reset()
    onStore.automation = copy
    XCTAssertFalse(onStore.automation.codexLimitContinue)
    XCTAssertNil(defaults.object(forKey: SettingKey.automationCodexLimitContinue.rawValue))
  }

  /// ⟲ (review-hard MUST-2) A copy taken before Reset Settings and written back after it — a Cancel or
  /// Revert — puts back its other values but not Codex writes: they stay off, the key stays gone.
  func testAStaleCopyWrittenAfterResetLeavesCodexWritesOff() {
    defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    let store = SettingsStore(defaults: defaults)
    var copy = store.automation
    XCTAssertTrue(copy.codexWritesEnabled)
    copy.rotation = .off
    store.reset()
    store.automation = copy
    XCTAssertEqual(store.automation.rotation, .off, "the copy's other values were written")
    XCTAssertFalse(store.automation.codexWritesEnabled)
    XCTAssertNil(defaults.object(forKey: SettingKey.automationCodexWritesEnabled.rawValue))
    XCTAssertFalse(SettingsStore(defaults: defaults).automation.codexWritesEnabled)
  }

  /// ⟲ (review-hard MUST-2) A value read from another store — say one over a suite the App filled —
  /// does not carry that store's Codex writes in.
  func testAValueFromAnotherStoreDoesNotCarryCodexWrites() {
    let other = MemoryDefaults()
    other.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    var elsewhere = SettingsStore(defaults: other).automation
    XCTAssertTrue(elsewhere.codexWritesEnabled)
    elsewhere.limitPolicy = .ask
    let store = SettingsStore(defaults: defaults)
    store.automation = elsewhere
    XCTAssertEqual(store.automation.limitPolicy, .ask, "the other values were written")
    XCTAssertFalse(store.automation.codexWritesEnabled)
    XCTAssertNil(defaults.object(forKey: SettingKey.automationCodexWritesEnabled.rawValue))
  }

  /// ⟲ (review-hard MUST-2) The store's own flag wins both ways: a whole value with Codex writes off
  /// (`.standard`, or any value the public init builds) does not turn stored Codex writes off either.
  func testAWholeValueWithCodexWritesOffKeepsTheStoredOn() {
    defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    let store = SettingsStore(defaults: defaults)
    store.automation = .standard
    XCTAssertTrue(store.automation.codexWritesEnabled)
    XCTAssertEqual(defaults.object(forKey: SettingKey.automationCodexWritesEnabled.rawValue) as? Bool, true)
    XCTAssertTrue(SettingsStore(defaults: defaults).automation.codexWritesEnabled)
  }

  /// ⟲ (review-hard L1) Codex writes count only as stored: the flag in the launch arguments
  /// (`-commandos.settings.automation.codexWritesEnabled '<true/>'`, which `UserDefaults.standard` reads in
  /// Release too) or in the registered defaults reads as off. Both domains belong to the whole process,
  /// so each is put back as it was.
  func testCodexWritesInTheLaunchArgumentsOrRegisteredDefaultsReadOff() throws {
    let suite = try TestDefaults("AutomationSettingsTests")
    defer { suite.remove() }
    let key = SettingKey.automationCodexWritesEnabled.rawValue
    for domain in [UserDefaults.argumentDomain, UserDefaults.registrationDomain] {
      let saved = suite.defaults.volatileDomain(forName: domain)
      suite.defaults.removeVolatileDomain(forName: domain)
      suite.defaults.setVolatileDomain(saved.merging([key: true]) { $1 }, forName: domain)
      XCTAssertEqual(suite.defaults.object(forKey: key) as? Bool, true, "\(domain) reaches the suite")
      XCTAssertFalse(SettingsStore(defaults: suite.defaults).automation.codexWritesEnabled, domain)
      suite.defaults.removeVolatileDomain(forName: domain)
      suite.defaults.setVolatileDomain(saved, forName: domain)
    }
    suite.defaults.set(true, forKey: key)
    XCTAssertTrue(SettingsStore(defaults: suite.defaults).automation.codexWritesEnabled, "a stored true reads on")
  }

  /// ⟲ The switch in the launch arguments or the registered defaults reads as missing, so off: only a stored true turns it on.
  func testTheLimitContinueSwitchIsNeverReadFromTheVolatileDomains() throws {
    let suite = try TestDefaults("AutomationSettingsTests")
    defer { suite.remove() }
    let key = SettingKey.automationCodexLimitContinue.rawValue
    for domain in [UserDefaults.argumentDomain, UserDefaults.registrationDomain] {
      let saved = suite.defaults.volatileDomain(forName: domain)
      suite.defaults.removeVolatileDomain(forName: domain)
      suite.defaults.setVolatileDomain(saved.merging([key: true]) { $1 }, forName: domain)
      XCTAssertEqual(suite.defaults.object(forKey: key) as? Bool, true, "\(domain) reaches the suite")
      XCTAssertFalse(SettingsStore(defaults: suite.defaults).automation.codexLimitContinue, domain)
      suite.defaults.removeVolatileDomain(forName: domain)
      suite.defaults.setVolatileDomain(saved, forName: domain)
    }
    suite.defaults.set(true, forKey: key)
    XCTAssertTrue(SettingsStore(defaults: suite.defaults).automation.codexLimitContinue, "a stored true reads on")
  }

  // MARK: Persistence

  func testEveryAutomationValueSurvivesANewStore() {
    var edited = AutomationSettings(
      rotation: .off, rotationPendingPercent: 60, rotationForcePercent: 80, rotationTokenCap: 400_000,
      rotationNoticeMinutes: 5, rotationBudgetTurns: 30, rotationBudgetWorkingMinutes: 90, usesClaudeStatusLine: false,
      messagesEnabled: false, limitPolicy: .ask, preemptPercent: 85, preemptsAutomatically: true, usageMovesPerDay: 3,
      allowedVersions: AllowedVersions([.claude: ["2.1.293", "2.1.294"], .codex: ["0.157.1"]]))
    XCTAssertFalse(edited.codexWritesEnabled, "the public init builds Codex writes off")
    // Only the stored setting turns Codex writes on: a whole-value write keeps the store's own flag.
    defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    edited.storedCodexWritesEnabled = true
    SettingsStore(defaults: defaults).automation = edited
    XCTAssertEqual(SettingsStore(defaults: defaults).automation, edited)
    XCTAssertEqual(
      defaults.object(forKey: SettingKey.automationAllowedVersions.rawValue) as? [String],
      ["claude 2.1.293", "claude 2.1.294", "codex 0.157.1"])
    XCTAssertEqual(defaults.object(forKey: SettingKey.automationRotation.rawValue) as? String, "off")
  }

  func testTurningTheTokenCapOffStoresZeroAndReadsBackOff() {
    let store = SettingsStore(defaults: defaults)
    store.automation.rotationTokenCap = 300_000
    store.automation.rotationTokenCap = nil
    XCTAssertEqual(defaults.object(forKey: SettingKey.automationRotationTokenCap.rawValue) as? Int, 0)
    XCTAssertNil(SettingsStore(defaults: defaults).automation.rotationTokenCap)
  }

  // MARK: Ranges

  /// ⟲ "Rotate anyway at" stays at least 5 points above "Show rotation pending at" (§4: pending + 5 … 95),
  /// whichever of the two was written last.
  func testTheForcedThresholdStaysFivePointsAboveThePendingOne() {
    let store = SettingsStore(defaults: defaults)
    store.automation.rotationForcePercent = 60
    XCTAssertEqual(store.automation.rotationForcePercent, 75, "70 pending + 5")
    store.automation.rotationPendingPercent = 85
    XCTAssertEqual(store.automation.rotationForcePercent, 90)
    store.automation.rotationForcePercent = 99
    XCTAssertEqual(store.automation.rotationForcePercent, 95)
    defaults.set(80, forKey: SettingKey.automationRotationPendingPercent.rawValue)
    defaults.set(50, forKey: SettingKey.automationRotationForcePercent.rawValue)
    XCTAssertEqual(SettingsStore(defaults: defaults).automation.rotationForcePercent, 85, "stored values too")
  }

  func testOutOfRangeStoredNumbersClampIntoTheirRanges() {
    let stored: [(SettingKey, Any)] = [
      (.automationRotationPendingPercent, 10), (.automationRotationTokenCap, 10),
      (.automationRotationNoticeMinutes, -3), (.automationRotationBudgetTurns, 100_000),
      (.automationRotationBudgetWorkingMinutes, 1), (.automationPreemptPercent, 120),
      (.automationUsageMovesPerDay, 50),
    ]
    for (key, value) in stored { defaults.set(value, forKey: key.rawValue) }
    let automation = SettingsStore(defaults: defaults).automation
    XCTAssertEqual(automation.rotationPendingPercent, 50)
    XCTAssertEqual(automation.rotationTokenCap, 50_000)
    XCTAssertEqual(automation.rotationNoticeMinutes, 0)
    XCTAssertEqual(automation.rotationBudgetTurns, 500)
    XCTAssertEqual(automation.rotationBudgetWorkingMinutes, 15)
    XCTAssertEqual(automation.preemptPercent, 95)
    XCTAssertEqual(automation.usageMovesPerDay, 10)
  }

  /// ⟲ (review-f6 B6) "Offer a handoff at" stays on its 5-point steps: both ends of its range are on them,
  /// so the stepper never goes 95 → 99 → 94. A stored 96–99 reads as 95, and a value off the steps that
  /// the old 99 ceiling left (94, 89) reads as the nearest step, written or stored.
  func testTheHandoffOfferStaysOnItsFivePointSteps() {
    let range = AutomationRanges.preemptPercent
    XCTAssertEqual(range, 50...95)
    XCTAssertEqual((range.upperBound - range.lowerBound) % AutomationRanges.preemptStep, 0, "the stepper's ends")
    for (stored, read) in [(99, 95), (96, 95), (94, 95), (89, 90), (52, 50), (53, 55), (10, 50), (90, 90)] {
      defaults.set(stored, forKey: SettingKey.automationPreemptPercent.rawValue)
      XCTAssertEqual(SettingsStore(defaults: defaults).automation.preemptPercent, read, "stored \(stored)")
    }
    let store = SettingsStore(defaults: defaults)
    store.automation.preemptPercent = 99
    XCTAssertEqual(store.automation.preemptPercent, 95)
    store.automation.preemptPercent = 84
    XCTAssertEqual(store.automation.preemptPercent, 85)
  }

  /// ⟲ A hand-edited or older value of the wrong kind reads as the default, never as a guess.
  func testUnusableStoredValuesReadAsTheDefaults() {
    let stored: [(SettingKey, Any)] = [
      (.automationRotation, "sometimes"), (.automationLimitPolicy, "panic"), (.automationRotationPendingPercent, true),
      (.automationMessages, "yes"), (.automationCodexWritesEnabled, "true"), (.automationAllowedVersions, "2.1.294"),
    ]
    for (key, value) in stored { defaults.set(value, forKey: key.rawValue) }
    XCTAssertEqual(SettingsStore(defaults: defaults).automation, .standard)
  }

  // MARK: Allowed versions (A17, PF7)

  /// ⟲ Only exact versions of a known provider are read back; anything else is dropped, never widened.
  func testAStoredListKeepsOnlyExactVersionsOfKnownProviders() {
    defaults.set(
      ["claude 2.1.294", "codex v0.157.1", "claude 2.1.x", "claude latest", "gemini 1.0", "2.1.293", "claude  "],
      forKey: SettingKey.automationAllowedVersions.rawValue)
    XCTAssertEqual(
      SettingsStore(defaults: defaults).automation.allowedVersions.versions,
      [.claude: ["2.1.294"], .codex: ["0.157.1"]])
  }

  func testAListWithANonStringEntryReadsAsTheDefault() {
    defaults.set(["claude 2.1.294", 7], forKey: SettingKey.automationAllowedVersions.rawValue)
    XCTAssertEqual(SettingsStore(defaults: defaults).automation.allowedVersions, AutomationSettings.standard.allowedVersions)
  }

  /// ⟲ CX6, mutant "stored `allowedVersions` crashing a decode": an older build's list reads safely, whatever it holds —
  /// junk entries, a wrong type, a bare word with no version — and costs the other settings nothing.
  func testAnOldStoredListNeverCrashesARead() {
    let junk: [Any] = [
      ["codex"], ["codex "], [""], [" "], ["codex 0.162.0 extra"], [String(repeating: "9", count: 4_000)], "codex 0.162.0", 7, true,
      ["a": "b"], Data([0xFF]), [["codex 0.162.0"]],
    ]
    for value in junk {
      defaults.set(value, forKey: SettingKey.automationAllowedVersions.rawValue)
      defaults.set(77, forKey: SettingKey.automationRotationPendingPercent.rawValue)
      let automation = SettingsStore(defaults: defaults).automation
      XCTAssertEqual(automation.rotationPendingPercent, 77, "\(value)")
      XCTAssertFalse(automation.codexWritesEnabled, "\(value)")
    }
  }

  // MARK: Token cap entry (PF4)

  func testTheTokenCapEntryReadsEmptyAsOffAndRefusesWhatIsNotACap() {
    XCTAssertEqual(TokenCapRule.validate(" "), .success(nil))
    XCTAssertEqual(TokenCapRule.validate("200,000"), .success(200_000))
    XCTAssertEqual(TokenCapRule.validate("200 000"), .success(200_000))
    XCTAssertEqual(TokenCapRule.validate("200k"), .failure(.notANumber))
    XCTAssertEqual(TokenCapRule.validate("-5"), .failure(.notANumber))
    XCTAssertEqual(TokenCapRule.validate("1000"), .failure(.outOfRange))
    XCTAssertEqual(TokenCapRule.validate("2,000,000"), .failure(.outOfRange))
  }

  // MARK: Reset and observation

  /// Reset brings the automation defaults back too — Codex writes go off again (fail closed).
  func testResetClearsTheAutomationKeysAndTurnsCodexWritesOff() {
    defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)
    let store = SettingsStore(defaults: defaults)
    XCTAssertTrue(store.automation.codexWritesEnabled)
    store.automation.rotation = .off
    store.reset()
    for key in SettingKey.automation {
      XCTAssertNil(defaults.object(forKey: key.rawValue), key.rawValue)
    }
    XCTAssertEqual(store.automation, .standard)
  }

  private final class Flag: @unchecked Sendable {
    var isSet = false
  }

  func testAReaderOfAutomationIsToldOnlyOfAutomationChanges() {
    let store = SettingsStore(defaults: defaults)
    let told = Flag()
    withObservationTracking { _ = store.automation } onChange: { told.isSet = true }
    store.editorFontSize = 18
    XCTAssertFalse(told.isSet)
    store.automation.messagesEnabled = false
    XCTAssertTrue(told.isSet)
  }

  func testCallbacksNameTheAutomationKeyThatChanged() {
    let store = SettingsStore(defaults: defaults)
    var seen: [SettingKey] = []
    store.onChange(of: Set(SettingKey.automation)) { seen.append($0.key) }
    store.automation.messagesEnabled = false
    store.automation.messagesEnabled = false
    XCTAssertEqual(seen, [.automationMessages])
  }
}
