import Foundation
import SettingsCore
import XCTest

/// R17 (Chase 2026-10-02): Settings ▸ Agents, Codex model on Custom with a name that is not in Codex's
/// own model list → a quiet note, "Not in Codex's model list", under the field. The name is still
/// saved. Codex's list is every slug in the account's `models_cache.json`, hidden ones included: a
/// hidden model (`visibility` "hide") is one Codex still knows and accepts, so the note would be wrong
/// for it. No list read → no note: the built-in presets are CommandOS's guess, not Codex's list.
@MainActor
final class CodexModelListNoteTests: XCTestCase {
  private var homes: [URL] = []
  private var suite: TestDefaults?

  override func tearDown() async throws {
    for home in homes { try FileManager.default.removeItem(at: home) }
    homes = []
    suite?.remove()
    try await super.tearDown()
  }

  // MARK: Codex's list

  /// ⟲ The shape-only fixture: its whole list is all three slugs — the hidden gpt-0-beta too — while the
  /// picker still offers only the two listed ones.
  func testTheListHasEveryCachedSlugHiddenOnesToo() throws {
    let list = CodexModelCatalog.list(codexHome: try makeHome(cache: try fixture()).path)

    XCTAssertEqual(list.listedNames, ["gpt-0-alpha", "gpt-0-beta", "gpt-0-gamma"])
    XCTAssertEqual(list.presets, ["gpt-0-alpha", "gpt-0-gamma"])
  }

  /// ⟲ A name the picker leaves out (not a full slug) is still in Codex's list.
  func testNamesThePickerLeavesOutAreStillListed() throws {
    let home = try makeHome(cache: Data(#"{"models": [{"slug": "sol"}, {"slug": "gpt-6-sol"}]}"#.utf8))
    let list = CodexModelCatalog.list(codexHome: home.path)

    XCTAssertEqual(list.listedNames, ["sol", "gpt-6-sol"])
    XCTAssertEqual(list.presets, ["gpt-6-sol"])
  }

  /// ⟲ No home, no cache, a malformed cache or one with no model: no list (nil), and the built-in
  /// presets.
  func testNoReadableListGivesNoNames() throws {
    let homes = [
      nil, try makeHome(cache: nil).path, try makeHome(cache: Data("{".utf8)).path,
      try makeHome(cache: Data(#"{"models": []}"#.utf8)).path,
    ]
    for home in homes {
      let list = CodexModelCatalog.list(codexHome: home)
      XCTAssertNil(list.listedNames, String(describing: home))
      XCTAssertEqual(list.presets, CodexModelCatalog.builtIn, String(describing: home))
    }
  }

  /// `presets(codexHome:)` is the list's presets: one rule, not two.
  func testThePresetsAreTheListsPresets() throws {
    for home in [try makeHome(cache: try fixture()).path, try makeHome(cache: nil).path] {
      XCTAssertEqual(CodexModelCatalog.presets(codexHome: home), CodexModelCatalog.list(codexHome: home).presets)
    }
  }

  // MARK: The note

  private let listed: Set<String> = ["gpt-6-sol", "gpt-6-luna", "codex-auto-review"]

  private func note(_ text: String, field: SettingTextField = .codexModel, listed: Set<String>?) -> String? {
    var draft = SettingTextDraft(field: field, baseline: "gpt-6-sol")
    draft.text = text
    return draft.listNote(listedNames: listed)
  }

  /// ⟲ A full name Codex's list lacks gets the note, in Chase's words.
  func testANameNotInTheListGetsTheNote() {
    XCTAssertEqual(note("gpt-6-solx", listed: listed), "Not in Codex's model list")
    XCTAssertEqual(CodexModelCatalog.notListedNote, "Not in Codex's model list")
  }

  /// ⟲ A listed name — hidden ones too, and with blanks around it — gets none.
  func testAListedNameGetsNone() {
    XCTAssertNil(note("gpt-6-luna", listed: listed))
    XCTAssertNil(note("codex-auto-review", listed: listed), "hidden in Codex's /model menu, still in its list")
    XCTAssertNil(note("  gpt-6-sol \n", listed: listed), "compared as it is saved: trimmed")
  }

  /// ⟲ No list read: no note — CommandOS cannot say what Codex's list holds.
  func testNoListNoNote() {
    XCTAssertNil(note("gpt-6-solx", listed: nil))
  }

  /// ⟲ One note at a time: a refused (empty) name shows its refusal, and a short name its warning, not
  /// this note. A Claude name never gets it.
  func testRefusalsAndWarningsComeFirst() {
    XCTAssertNil(note("   ", listed: listed))
    XCTAssertNil(note("sol", listed: listed))
    XCTAssertNil(note("gpt-6-solx", field: .claudeModel, listed: listed))
  }

  /// ⟲ The note never stops the save.
  func testANameWithTheNoteIsStillSaved() throws {
    suite = try TestDefaults("CodexModelListNoteTests")
    let store = SettingsStore(defaults: try XCTUnwrap(suite?.defaults))
    var draft = store.draft(for: .codexModel)
    draft.text = "gpt-6-solx"
    XCTAssertNotNil(draft.listNote(listedNames: listed))

    XCTAssertTrue(store.commit(draft))
    XCTAssertEqual(store.model(for: .codex), "gpt-6-solx")
  }

  // MARK: Helpers

  private func fixture() throws -> Data {
    let url = try XCTUnwrap(
      Bundle.module.url(forResource: "codex-models-cache", withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
  }

  /// A temporary `CODEX_HOME`, with `cache` as its `models_cache.json` when given.
  private func makeHome(cache: Data?) throws -> URL {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("CodexModelListNoteTests.\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    homes.append(home)
    if let cache { try cache.write(to: home.appendingPathComponent(CodexModelCatalog.fileName)) }
    return home
  }
}
