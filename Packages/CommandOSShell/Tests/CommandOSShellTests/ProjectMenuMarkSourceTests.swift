import Foundation
import XCTest

/// The App has no test target: pin that the project menu marks a project from the editor's unsaved
/// edits (`ProjectMenuMarkTests` covers what the mark says, `ProjectMenuRowTests` how the row reads).
/// Line comments are removed first.
final class ProjectMenuMarkSourceTests: XCTestCase {
  private static let projectMenu = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/ProjectMenu.swift")

  func testTheProjectMenuMarksProjectsWithUnsavedEdits() throws {
    let code = try String(contentsOf: Self.projectMenu, encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")

    XCTAssertTrue(code.contains("ProjectMenuMark.marks("), "the project menu no longer builds its marks")
    XCTAssertTrue(
      code.contains("unsaved: FileWorkspaceViewModel.projectIDsWithUnsavedEdits"),
      "the project menu no longer reads which projects hold unsaved edits")
    // QA pass 5 B2: each recent is a `ProjectMenuRow` (named by the project, the mark as its help), and
    // nothing here names the dots for VoiceOver again.
    XCTAssertTrue(code.contains("ProjectMenuRow("), "the project menu no longer draws its rows with ProjectMenuRow")
    XCTAssertTrue(code.contains("mark: marks[project.id]"), "the rows no longer get their marks")
    let menu = try XCTUnwrap(
      code.range(of: "struct ProjectMenu:").map { code[$0.lowerBound...] }?.components(separatedBy: "struct WaitingElsewhereMenu").first)
    XCTAssertFalse(menu.contains(".accessibilityLabel("), "a label in the project menu can take the item's name")
  }
}
