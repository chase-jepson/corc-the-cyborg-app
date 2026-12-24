import Foundation
import XCTest

/// The App has no test target: pin QA pass 5 B7's copy where it lives in App code. Line comments are
/// removed first.
final class PlainCopySourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func code(_ path: String) throws -> String {
    try String(contentsOf: Self.appSources.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// The sidebar no longer lists projects: Clear Recent Projects says CommandOS forgets them.
  func testClearRecentSaysCommandOSForgets() throws {
    let settings = try code("Settings/GeneralSettingsTab.swift")
    XCTAssertFalse(settings.contains("The sidebar forgets"))
    XCTAssertTrue(settings.contains("Corc forgets every recent project."))
    XCTAssertTrue(settings.contains("Corc forgets every other recent project."))
  }

  /// The file workspace's alert says what failed (`FileWorkspaceAlertTests`), never "File Workspace Error".
  func testTheFileAlertIsTitledByWhatFailed() throws {
    let scope = try code("Files/FileWorkspaceScope.swift")
    XCTAssertFalse(scope.contains("File Workspace Error"))
    XCTAssertTrue(scope.contains(".alert(model.alert?.title ?? \"\""))
    XCTAssertTrue(scope.contains("Text(model.alert?.message ?? \"\")"))
  }

  /// The Playbooks button's words come from `PlaybookToolbarText` (a self-pause is no "new results").
  func testThePlaybooksButtonSaysWhatItsDotMeans() throws {
    let button = try code("Playbooks/PlaybooksToolbarButton.swift")
    XCTAssertTrue(button.contains("PlaybookToolbarText(hasUnread: hasUnread, hasUnreadRun: library?.hasUnreadRun ?? false)"))
    XCTAssertTrue(button.contains(".help(text.help)"))
    XCTAssertTrue(button.contains(".accessibilityLabel(text.accessibilityLabel)"))
    XCTAssertFalse(button.contains("new results"))
  }
}
