import Foundation
import XCTest

/// The App has no test target: pin that the missing-folder poll follows app activation and checks the
/// recents' folders (`MissingFolderPollTests` covers the loop). Line comments are removed first.
final class MissingFolderPollSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  func testThePollRunsWhileTheAppIsActiveAndChecksTheRecents() throws {
    let delegate = try Self.code("AppDelegate.swift")
    let model = try Self.code("AppModel.swift")

    XCTAssertTrue(
      try Self.section(of: "func applicationDidBecomeActive(", in: delegate).contains("missingFolderPoll?.setActive(true)"))
    XCTAssertTrue(
      try Self.section(of: "func applicationDidResignActive(", in: delegate).contains("missingFolderPoll?.setActive(false)"))
    XCTAssertTrue(model.contains("MissingFolderPoll { [weak self] in self?.refreshMissingProjects() }"))
  }

  private static func code(_ file: String) throws -> String {
    try String(contentsOf: appSources.appendingPathComponent(file), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// From `signature` to the next `func `.
  private static func section(of signature: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: signature))
    let end = code.range(of: "func ", range: start.upperBound..<code.endIndex)?.lowerBound ?? code.endIndex
    return String(code[start.lowerBound..<end])
  }
}
