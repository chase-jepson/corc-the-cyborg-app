import SessionAllocation
import SettingsCore
import XCTest

/// Settings ▸ Automation's own words and its one text field (core-three plan F6 #1): the choices in
/// §4 and §6's words, the "Also rotate past" draft (saved only when valid, like `SettingTextDraft`),
/// the Working-time budget as hours and minutes, and the Versions rows, where Codex reads off until
/// its check passes, whatever the list holds (A20).
@MainActor
final class AutomationSettingsTextTests: XCTestCase {
  private var defaults: MemoryDefaults!

  override func setUp() async throws {
    try await super.setUp()
    defaults = MemoryDefaults()
  }

  // MARK: Choices

  func testTheChoicesUseThePlansWords() {
    XCTAssertEqual(RotationMode.allCases.map(\.title), ["Automatic", "Ask first", "Off"])
    XCTAssertEqual(LimitPolicySetting.allCases.map(\.title), ["Wait and resume", "Keep working", "Ask me"])
  }

  // MARK: The token cap field

  func testATokenCapDraftStartsFromTheSavedCap() {
    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.tokenCapDraft().text, "", "no cap reads as an empty field")

    var draft = store.tokenCapDraft()
    draft.text = "200,000"
    XCTAssertTrue(store.commit(draft))

    XCTAssertEqual(store.automation.rotationTokenCap, 200_000)
    XCTAssertEqual(store.tokenCapDraft().text, "200000")
  }

  /// ⟲ A refused draft stores nothing and says which cap stays in use.
  func testARefusedTokenCapDraftKeepsTheSavedCap() {
    let store = SettingsStore(defaults: defaults)
    var draft = store.tokenCapDraft()
    draft.text = "300000"
    XCTAssertTrue(store.commit(draft))

    for typed in ["12", "lots", "2000000"] {
      var refused = store.tokenCapDraft()
      refused.text = typed
      XCTAssertFalse(store.commit(refused), typed)
      XCTAssertEqual(store.automation.rotationTokenCap, 300_000, typed)
      XCTAssertEqual(
        refused.refusal(inUse: store.automation.rotationTokenCap)?.hasSuffix(
          "Not saved: still using \(300_000.formatted()) tokens."), true, typed)
    }
  }

  func testClearingTheTokenCapFieldTurnsTheCapOff() {
    let store = SettingsStore(defaults: defaults)
    var draft = store.tokenCapDraft()
    draft.text = "300000"
    store.commit(draft)

    var cleared = store.tokenCapDraft()
    cleared.text = "  "
    XCTAssertNil(cleared.refusal(inUse: 300_000))
    XCTAssertTrue(store.commit(cleared))

    XCTAssertNil(store.automation.rotationTokenCap)
  }

  /// ⟲ A draft nobody edited stores nothing: a hidden tab's draft never writes its old cap back over a
  /// reset or a newer value (as `SettingTextDraft`, F1).
  func testAnUneditedTokenCapDraftNeverWritesItsOldCapBack() {
    let store = SettingsStore(defaults: defaults)
    var draft = store.tokenCapDraft()
    draft.text = "300000"
    store.commit(draft)
    let stale = store.tokenCapDraft()

    store.reset()
    XCTAssertTrue(store.commit(stale))

    XCTAssertNil(store.automation.rotationTokenCap)
    XCTAssertFalse(stale.isEdited)
  }

  func testTheRefusalNamesNoCapWhenNoneIsSaved() {
    var draft = TokenCapDraft(baseline: nil)
    draft.text = "abc"
    XCTAssertEqual(
      draft.refusal(inUse: nil), "Enter a number of tokens, or leave it empty for no cap. Not saved: still using no cap.")
  }

  // MARK: Durations

  func testAWorkingTimeBudgetReadsInHoursAndMinutes() {
    XCTAssertEqual(AutomationText.duration(minutes: 15), "15 min")
    XCTAssertEqual(AutomationText.duration(minutes: 60), "1 h")
    XCTAssertEqual(AutomationText.duration(minutes: 120), "2 h")
    XCTAssertEqual(AutomationText.duration(minutes: 150), "2 h 30 min")
  }

  // MARK: Versions

  /// ⟲ Chase, 2026-10-23: Claude's row says every version.
  func testClaudesRowSaysEveryVersion() {
    for codexWritesEnabled in [false, true] {
      XCTAssertEqual(AutomationText.versionsRow(for: .claude, codexWritesEnabled: codexWritesEnabled), "Every version")
    }
  }

  /// ⟲ A20, H1, CX7: Codex reads off until the toggle is on; once on, every version.
  func testCodexReadsOffUntilTheToggleIsOn() {
    XCTAssertEqual(AutomationText.versionsRow(for: .codex, codexWritesEnabled: false), "Off")
    XCTAssertEqual(AutomationText.versionsRow(for: .codex, codexWritesEnabled: true), "Every version")
  }

  /// ⟲ CX7: the row says it is off by default, what on does, and that a running session needs a Relaunch.
  func testTheToggleSaysWhatItDoes() {
    XCTAssertEqual(AutomationText.codexTypingTitle, "Type into Codex sessions")
    XCTAssertTrue(AutomationText.codexTypingFooter.hasPrefix("Off by default."))
    XCTAssertTrue(AutomationText.codexTypingFooter.contains("Corc types messages and handoffs into Codex sessions"))
    XCTAssertTrue(AutomationText.codexTypingFooter.contains("needs a Relaunch"))
  }
}
