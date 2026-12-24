import Foundation
import XCTest

/// The App has no test target: pin that it remembers the open project and hands it to
/// `RecentProjects.launchSelection` at launch (QA pass 4 Q3; `RecentProjectsTests` covers the choice).
/// Line comments are removed first.
final class LaunchSelectionSourceTests: XCTestCase {
  private static let appModel = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/AppModel.swift")

  func testTheOpenProjectIsRememberedAndReopenedAtLaunch() throws {
    let code = try String(contentsOf: Self.appModel, encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")

    XCTAssertTrue(code.contains("AppDefaults.store.set(selection, forKey: lastOpenKey)"), "the open project is not remembered")
    XCTAssertTrue(
      code.contains("lastOpen: AppDefaults.store.string(forKey: lastOpenKey)"), "launch ignores the project open at quit")
  }
}
