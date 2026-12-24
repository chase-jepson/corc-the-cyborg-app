import Foundation
import XCTest

/// R25: the App has no test target, so pin how it shows the Codex update note — a pin of the source text
/// only, with line comments removed first. `CodexUpdateCheckTests` covers the rules; how the line looks
/// is a headed check.
final class CodexUpdateNoteWiringSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // UsageCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // UsageCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func code(_ file: String) throws -> String {
    try String(contentsOf: Self.appSources.appendingPathComponent(file), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// The text from `start` up to the next `end`.
  private func block(_ code: String, from start: String, to end: String) throws -> Substring {
    let from = try XCTUnwrap(code.range(of: start), start)
    let rest = code[from.upperBound...]
    return rest[..<(rest.range(of: end)?.lowerBound ?? rest.endIndex)]
  }

  /// ⟲ Under the CLI rows in Command-Line Tools: one quiet, selectable line in the secondary color,
  /// never the orange warning style (`SettingsNote`).
  func testTheNoteShowsQuietlyUnderTheCLIs() throws {
    let tools = try block(
      code("Settings/AgentsSettingsTab.swift"), from: #"Section("Command-Line Tools") {"#, to: "Section {")
    let rows = try XCTUnwrap(tools.range(of: "ForEach(Provider.allCases"))
    let note = try XCTUnwrap(tools.range(of: "if let note = model.usage.codexUpdateNote {"), "the note")
    let shown = tools[note.upperBound...]

    XCTAssertLessThan(rows.lowerBound, note.lowerBound, "after the claude and codex rows")
    XCTAssertTrue(shown.contains("Text(note.text)"))
    XCTAssertTrue(shown.contains(".foregroundStyle(.secondary)"))
    XCTAssertTrue(shown.contains(".textSelection(.enabled)"))
    XCTAssertFalse(shown.contains("SettingsNote("), "the warning style")
  }

  /// ⟲ Showing the Agents tab checks again, as it checks sign-in: on a switch to it and when the window
  /// comes back to the front on it.
  func testShowingTheAgentsTabChecks() throws {
    let view = try code("Settings/SettingsView.swift")
    let check = try block(view, from: "private func checkIfAgents(_ tab: Tab) {", to: "\n  }")

    XCTAssertTrue(view.contains(".onChange(of: selection) { _, tab in checkIfAgents(tab) }"))
    XCTAssertTrue(view.contains(".onHostingWindowBecomeKey { checkIfAgents(selection) }"))
    XCTAssertTrue(check.contains("guard tab == .agents else { return }"))
    XCTAssertTrue(check.contains("model.usage.checkSignIn()"))
    XCTAssertTrue(check.contains("model.usage.checkCodexUpdate()"))
  }

  /// ⟲ The check runs with usage on or off, never in a snapshot run, and never on the main actor's
  /// time: `note()` is the check actor's.
  func testTheCheckIgnoresUsageAndSkipsSnapshotRuns() throws {
    let store = try code("Usage/UsageStore.swift")
    let check = try block(store, from: "func checkCodexUpdate() {", to: "\n  }")

    XCTAssertTrue(store.contains("checksCodexUpdate: Bool = !SnapshotMode.isActive"))
    XCTAssertTrue(store.contains("codexUpdate =\n      checksCodexUpdate\n      ? CodexUpdateCheck("))
    XCTAssertTrue(check.contains("guard let codexUpdate else { return }"))
    XCTAssertTrue(check.contains("Task { codexUpdateNote = await codexUpdate.note() }"))
    for usage in ["isEnabled", "monitor", "optIn"] {
      XCTAssertFalse(check.contains(usage), "the check depends on usage: \(usage)")
    }
  }
}
