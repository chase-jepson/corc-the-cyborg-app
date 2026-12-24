import Foundation
import XCTest

/// PP7: Settings ▸ Agents' Codex Custom field keeps today's free text, refusal and short-name warning,
/// and the cache is read off the main actor. Review-pp7 L3: the Claude picker follows the same
/// `ModelPicker` rule. The app has no test target, so pin the wiring in the source.
final class AgentsModelPickerWiringSourceTests: XCTestCase {
  private static let agentsTab = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SettingsCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SettingsCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Settings/AgentsSettingsTab.swift")

  /// ⟲ Custom shows the field with its refusal and its warning, as the free-text field did before.
  func testTheCodexCustomFieldKeepsItsRefusalAndWarning() throws {
    let source = try String(contentsOf: Self.agentsTab, encoding: .utf8)
    let custom = try XCTUnwrap(
      source.range(of: "if codexPicker.choice(saved: settings.codexModel) == .custom {"), "Custom opens the field")
    let field = source[custom.upperBound...].prefix(600)

    XCTAssertTrue(field.contains("TextField(\"Codex model name\", text: $codexDraft.text"), "the free-text field")
    XCTAssertTrue(field.contains("codexDraft.refusal(inUse: settings.codexModel)"), "the refusal")
    XCTAssertTrue(field.contains("codexDraft.warning"), "the short-name warning")
  }

  /// ⟲ Only a pick in the Codex picker saves a Codex model: a refill or a new list never swaps the saved
  /// one (a hidden or unlisted model stays, shown as Custom).
  func testOnlyAPickSavesACodexModel() throws {
    let source = try String(contentsOf: Self.agentsTab, encoding: .utf8)

    XCTAssertEqual(source.components(separatedBy: "for: .codex)").count - 1, 1, "one Codex save")
    XCTAssertTrue(
      source.contains("if let preset = codexPicker.choose(choice) { model.settings.setModel(preset, for: .codex) }"))
  }

  /// ⟲ The cache is read on a detached task, so opening the tab never waits on the disk.
  func testTheCacheIsReadOffTheMainActor() throws {
    let source = try String(contentsOf: Self.agentsTab, encoding: .utf8)

    XCTAssertTrue(source.contains("await Task.detached(priority: .utility) { CodexModelCatalog.list(codexHome: home) }"))
  }

  /// ⟲ R17: under the Codex Custom field, after the refusal and the warning, the list note shows — plain
  /// text in the secondary color, never the orange warning style (`SettingsNote`) — from the names the
  /// same list read gave.
  func testTheListNoteShowsQuietlyUnderTheCodexField() throws {
    let source = try String(contentsOf: Self.agentsTab, encoding: .utf8)
    let warning = try XCTUnwrap(source.range(of: "} else if let warning = codexDraft.warning {"))
    let rest = source[warning.upperBound...]
    let note = try XCTUnwrap(
      rest.range(of: "} else if let note = codexDraft.listNote(listedNames: codexListedNames) {"),
      "the note follows the warning")
    let shown = rest[note.upperBound...].prefix(260)

    XCTAssertTrue(shown.contains("Text(note)"))
    XCTAssertTrue(shown.contains(".foregroundStyle(.secondary)"))
    XCTAssertFalse(shown.contains("SettingsNote("), "the warning style")
    let load = try Self.body(of: "private func loadCodexModels() async {")
    XCTAssertTrue(load.contains("codexListedNames = list.listedNames"))
  }

  /// ⟲ Review-pp7 L2 (M9): text already typed in the Codex field keeps the list from loading over it.
  func testTheListNeverLoadsOverAnEdit() throws {
    let load = try Self.body(of: "private func loadCodexModels() async {")

    XCTAssertTrue(load.contains("guard !Task.isCancelled, !codexDraft.isEdited else { return }"))
  }

  /// ⟲ Review-pp7 L2 (M12): loading the list, or refilling the picker from the store, saves nothing.
  func testLoadingTheListSavesNothing() throws {
    for function in ["private func loadCodexModels() async {", "private func refillCodex() {"] {
      let body = try Self.body(of: function)
      for save in ["setModel", "commit"] {
        XCTAssertFalse(body.contains(save), "\(function) calls \(save)")
      }
    }
  }

  /// ⟲ Review-pp7 L2 (M13): the Codex field is stored only while Custom shows.
  func testTheFieldIsStoredOnlyWhileCustomShows() throws {
    let commit = try Self.body(of: "private func commit(_ field: SettingTextField) {")

    XCTAssertTrue(
      commit.contains(
        "if codexPicker.choice(saved: model.settings.codexModel) == .custom, model.settings.commit(codexDraft) {"))
  }

  /// ⟲ Review-pp7 L3: the Claude picker is a `ModelPicker` too — one rule, not two. A pick saves its
  /// alias; the field shows, and is stored, only while Custom shows; a refill saves nothing.
  func testTheClaudePickerFollowsTheSameRule() throws {
    let source = try String(contentsOf: Self.agentsTab, encoding: .utf8)

    XCTAssertTrue(source.contains("@State private var claudePicker = ModelPicker.claude"))
    XCTAssertFalse(source.contains("isClaudeCustom"), "a second Custom rule")
    XCTAssertTrue(
      source.contains("if let preset = claudePicker.choose(choice) { model.settings.setModel(preset, for: .claude) }"))
    XCTAssertEqual(source.components(separatedBy: "for: .claude)").count - 1, 1, "one Claude save")
    XCTAssertTrue(source.contains("if claudePicker.choice(saved: settings.claudeModel) == .custom {"), "the field")
    let commit = try Self.body(of: "private func commit(_ field: SettingTextField) {")
    XCTAssertTrue(
      commit.contains(
        "if claudePicker.choice(saved: model.settings.claudeModel) == .custom, model.settings.commit(claudeDraft) {"))
    let refill = try Self.body(of: "private func refillClaude() {")
    XCTAssertTrue(refill.contains("claudePicker.refill(saved: model.settings.claudeModel)"))
    XCTAssertFalse(refill.contains("setModel") || refill.contains("commit"), "a refill saves nothing")
  }

  /// The body of the function that `signature` opens, up to its closing brace at two spaces' indent,
  /// with line comments removed.
  private static func body(of signature: String) throws -> Substring {
    let code = try String(contentsOf: agentsTab, encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
    let start = try XCTUnwrap(code.range(of: signature), "no \(signature)")
    let end = try XCTUnwrap(code.range(of: "\n  }\n", range: start.upperBound..<code.endIndex), "no end")
    return code[start.upperBound..<end.lowerBound]
  }
}
