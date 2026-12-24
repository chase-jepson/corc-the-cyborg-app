import Foundation
import XCTest

/// The App has no test target: pin how a missing folder reaches the window (QA pass 5 B6;
/// `MissingFolderPresentationTests` covers what each presentation offers). An open project's folder
/// renamed showed "Folder Not Found" in the tree with no way on, and New Shell and New Agent stayed on
/// offer. Line comments are removed first.
final class MissingFolderOffersSourceTests: XCTestCase {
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

  func testTheTreeSeeingTheFolderGoChecksTheFoldersAtOnce() throws {
    let content = try code("ContentView.swift")
    XCTAssertTrue(content.contains(".onChange(of: files?.missingFolderMessage != nil) { model.refreshMissingProjects() }"))
    XCTAssertTrue(content.contains(".environment(\\.offersNewSessions, presentation.offersNewSessions)"))
  }

  func testNoNewSessionIsOfferedWhileTheFolderIsMissing() throws {
    let grid = try code("Sessions/SessionGridView.swift")
    let offers = try XCTUnwrap(grid.range(of: "if offersNewSessions {"))
    let shell = try XCTUnwrap(grid.range(of: "Button(\"New Shell\")"))
    let agent = try XCTUnwrap(grid.range(of: "Button(\"New Agent\")"))
    XCTAssertLessThan(offers.lowerBound, shell.lowerBound, "New Shell is offered whatever the folder")
    XCTAssertLessThan(offers.lowerBound, agent.lowerBound, "New Agent is offered whatever the folder")
    let lane = try code("Sessions/SessionsLane.swift")
    XCTAssertTrue(lane.contains(".disabled(!offersNewSessions)"), "New Session stays on")
    XCTAssertTrue(lane.contains("offersNewSessions ? $isShowingNewSession : nil"), "⌘T stays on")
  }

  func testEveryFolderNotFoundOffersTheSameActions() throws {
    XCTAssertTrue(try code("Files/FileTreeView.swift").contains("MissingFolderActions(project: model.project)"))
    let missing = try code("MissingProjectView.swift")
    XCTAssertTrue(missing.contains("MissingFolderActions(project: project)"))
    XCTAssertTrue(missing.contains("Button(\"Remove from Recents\") { model.removeRecent(project) }"))
    XCTAssertTrue(missing.contains("Button(\"Open Project…\") { model.openProjectViaPanel() }"))
  }
}
