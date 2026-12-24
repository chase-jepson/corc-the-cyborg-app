import Foundation
import XCTest

/// The App has no test target: pin that picking Custom in Settings ▸ Agents asks that model's field for
/// typing through AppKit (`FocusRequestTarget`; `FocusRequestTargetTests` is the behavior), never by a
/// `@FocusState` request (review nit, 2026-10-02). A pin of the source text only — it proves no
/// rendering. Line comments are removed first.
final class SettingsModelFieldFocusSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func code(_ path: String) throws -> String {
    try String(contentsOf: Self.app.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// ⟲ Each model field is a focus target, and picking Custom asks it.
  func testPickingCustomAsksTheModelFieldThroughAppKit() throws {
    let tab = try code("Settings/AgentsSettingsTab.swift")
    for (field, focus) in [("claudeModel", "claudeFieldFocus"), ("codexModel", "codexFieldFocus")] {
      XCTAssertTrue(
        tab.contains(".onSubmit { commit(.\(field)) }\n            .focusTarget(\(focus))"), "\(field)'s field is no target")
      XCTAssertTrue(tab.contains("if choice == .custom { \(focus).ask() }"), "picking Custom does not ask \(focus)")
    }
    XCTAssertFalse(tab.contains("focusedField = ."), "a @FocusState request")
  }
}
