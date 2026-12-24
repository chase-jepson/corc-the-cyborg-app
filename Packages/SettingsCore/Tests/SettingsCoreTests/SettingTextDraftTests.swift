import SessionAllocation
import SettingsCore
import XCTest

/// S1: a Settings text field holds a draft. Only a commit stores it, and only a valid one; a refused
/// draft leaves the saved value in use and says so. Clearing a field must never save a leftover
/// prefix ("z" from "zsh").
@MainActor
final class SettingTextDraftTests: XCTestCase {
  private var suite: TestDefaults?
  private var defaults: UserDefaults!

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("SettingTextDraftTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    suite?.remove()
    defaults = nil
    try await super.tearDown()
  }

  func testADraftStartsFromTheSavedValue() {
    let store = SettingsStore(defaults: defaults)
    store.setShellProgram("fish")
    XCTAssertEqual(store.draft(for: .shellProgram).text, "fish")
    XCTAssertEqual(store.draft(for: .claudeModel).text, "opus")
    XCTAssertEqual(store.draft(for: .codexModel).text, "gpt-6-sol")
  }

  func testClearingAFieldThenCommittingKeepsTheSavedValue() {
    let store = SettingsStore(defaults: defaults)
    store.setShellProgram("fish")
    var draft = store.draft(for: .shellProgram)
    for typed in ["fis", "fi", "f", ""] {
      draft.text = typed
    }
    XCTAssertFalse(store.commit(draft))
    XCTAssertEqual(store.shellProgram, "fish")
  }

  func testCommittingAValidDraftStoresItTrimmed() {
    let store = SettingsStore(defaults: defaults)
    var draft = store.draft(for: .codexModel)
    draft.text = " gpt-6-luna "
    XCTAssertTrue(store.commit(draft))
    XCTAssertEqual(store.model(for: .codex), "gpt-6-luna")
  }

  func testEachFieldCommitsToItsOwnSetting() {
    let store = SettingsStore(defaults: defaults)
    var claude = store.draft(for: .claudeModel)
    claude.text = "sonnet"
    store.commit(claude)
    XCTAssertEqual(store.model(for: .claude), "sonnet")
    XCTAssertEqual(store.model(for: .codex), "gpt-6-sol")
    XCTAssertEqual(store.shellProgram, "zsh")
  }

  func testARefusedDraftSaysWhatIsWrongAndWhatStaysInUse() {
    let store = SettingsStore(defaults: defaults)
    var draft = store.draft(for: .shellProgram)
    draft.text = "/bin/zsh"
    XCTAssertNil(draft.value)
    XCTAssertEqual(
      draft.refusal(inUse: store.shellProgram),
      "Program name only, not a path — zsh, not /bin/zsh. Not saved: still using “zsh”.")
  }

  func testAValidDraftHasNoRefusal() {
    var draft = SettingTextDraft(field: .claudeModel, baseline: "sonnet")
    XCTAssertEqual(draft.value, "sonnet")
    XCTAssertNil(draft.refusal(inUse: "haiku"))
    draft.text = " "
    XCTAssertEqual(draft.refusal(inUse: "haiku"), "Enter a model name. Not saved: still using “haiku”.")
  }

  func testOnlyACodexNameThatIsNotAFullSlugWarns() {
    XCTAssertEqual(SettingTextDraft(field: .codexModel, baseline: "sol").warning, CodexModelName.shortNameWarning)
    XCTAssertNil(SettingTextDraft(field: .codexModel, baseline: "gpt-6-sol").warning)
    XCTAssertNil(SettingTextDraft(field: .claudeModel, baseline: "sol").warning)
    XCTAssertNil(SettingTextDraft(field: .codexModel, baseline: "").warning, "a refused draft only shows its refusal")
  }

  func testACodexNameThatWarnsIsStillStored() {
    let store = SettingsStore(defaults: defaults)
    var draft = store.draft(for: .codexModel)
    draft.text = "sol"
    XCTAssertTrue(store.commit(draft))
    XCTAssertEqual(store.model(for: .codex), "sol")
  }

  // F1: a hidden tab commits its drafts when the window resigns key. A draft nobody edited must not
  // write its old value back over a reset (or any newer value).
  func testADraftTakenBeforeResetDoesNotUndoIt() {
    let store = SettingsStore(defaults: defaults)
    store.setModel("gpt-6-luna", for: .codex)
    let stale = store.draft(for: .codexModel)
    store.reset()
    XCTAssertTrue(store.commit(stale), "an unedited draft is not refused")
    XCTAssertEqual(store.model(for: .codex), "gpt-6-sol")
  }

  func testAnUneditedDraftDoesNotOverwriteANewerValue() {
    let store = SettingsStore(defaults: defaults)
    let stale = store.draft(for: .shellProgram)
    store.setShellProgram("fish")
    store.commit(stale)
    XCTAssertEqual(store.shellProgram, "fish")
  }

  func testAnEditedDraftStillCommits() {
    let store = SettingsStore(defaults: defaults)
    var draft = store.draft(for: .codexModel)
    draft.text = "gpt-6-astra"
    XCTAssertTrue(draft.isEdited)
    store.commit(draft)
    XCTAssertEqual(store.model(for: .codex), "gpt-6-astra")
  }

  func testRetypingTheSavedValueIsNotAnEdit() {
    var draft = SettingTextDraft(field: .codexModel, baseline: "gpt-6-sol")
    XCTAssertFalse(draft.isEdited)
    draft.text = " gpt-6-sol "
    XCTAssertFalse(draft.isEdited)
    draft.text = ""
    XCTAssertTrue(draft.isEdited)
  }
}
