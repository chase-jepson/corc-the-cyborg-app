import Foundation
import XCTest

/// The App has no test target: pin that quitting ends a login shell still running (review N2), from
/// the app delegate's terminate hook. A pin of the source text only; line and block comments are
/// removed first, so a call inside a comment does not count (review-followups INFO).
final class QuitEndsLoginShellSourceTests: XCTestCase {
  private static let delegate = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/AppDelegate.swift")

  /// ⟲ `applicationWillTerminate` calls `endRunningShells()` as its first step, before any other quit
  /// step could wait on the login environment (review-followups INFO).
  func testTheTerminateHookEndsTheRunningLoginShellsFirst() throws {
    let code = try Self.code()
    let start = try XCTUnwrap(code.range(of: "func applicationWillTerminate("), "no terminate hook")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex), "no body")
    let firstStep = code[open.upperBound...].split(separator: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
    XCTAssertEqual(
      firstStep, "LoginShellEnvironmentResolver.endRunningShells()",
      "quitting leaves a login shell running, or ends it only after another quit step")
  }

  /// The delegate's source without comments: line comments first, then block comments.
  private static func code() throws -> String {
    try String(contentsOf: delegate, encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
      .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: " ", options: .regularExpression)
  }
}
