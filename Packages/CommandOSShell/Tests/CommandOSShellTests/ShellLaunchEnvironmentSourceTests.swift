import Foundation
import XCTest

/// Review-harden L3: New Session's shell launch read the login environment on the main thread. In the
/// first seconds after launch, with a slow rc file, that froze the window until the login shell
/// answered (at most its deadline). It now waits with `resolution()`, on a thread of its own, and
/// launches once the answer is in — at once when it already is, and showing "Starting shell…" while it
/// waits (review-lows LOW-2). The App has no test target, so pin the wiring in the source; line
/// comments are removed first. `ProcessLaunchEnvironmentTests` cover `resolution()` itself.
final class ShellLaunchEnvironmentSourceTests: XCTestCase {
  private static let lane = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Sessions/SessionsLane.swift")

  /// ⟲ The shell launch starts at once when the login shell has answered; otherwise it awaits the answer
  /// on a thread of its own, then starts. It never reads the waiting environment itself.
  func testTheShellLaunchWaitsForTheEnvironmentOffTheMainThread() throws {
    let launch = try body(of: "private func launchShell(_ command: String) {")
    let start = try body(
      of: "private func startShell(_ commandName: String, baseEnvironment: [String: String], focus: NewPaneFocus) {")

    XCTAssertTrue(
      launch.contains(
        "if let answer = launchEnvironment.answer {\n"
          + "      startShell(commandName, baseEnvironment: answer.environment, focus: focus)\n      return\n    }"),
      "an answered environment starts the shell at once, with no thread")
    XCTAssertTrue(
      launch.contains(
        "Task {\n      let baseEnvironment = await launchEnvironment.resolution().environment\n"
          + "      isStartingShell = false\n      startShell(commandName, baseEnvironment: baseEnvironment, focus: focus)"))
    XCTAssertTrue(start.contains("projectDirectory: project.url.path, baseEnvironment: baseEnvironment),"))
    for read in ["launchEnvironment.baseEnvironment", "launchEnvironment.childEnvironment"] {
      XCTAssertFalse(launch.contains(read) || start.contains(read), "the shell launch reads \(read), which waits on main")
    }
  }

  /// ⟲ Review-lows LOW-2: while a shell waits for the environment, the bar says "Starting shell…" and
  /// Launch is off in this project, so a second click cannot make a second shell.
  func testAShellWaitingForTheEnvironmentShowsBusyAndBlocksASecondLaunch() throws {
    let code = try code()
    let launch = try body(of: "private func launchShell(_ command: String) {")

    XCTAssertTrue(launch.contains("guard !isStartingShell else { return }"))
    XCTAssertTrue(launch.contains("isStartingShell = true\n    Task {"))
    XCTAssertTrue(
      code.contains("&& !ownCopyLaunch.isBusy && !isStartingShell\n      && !folderLaunch.isBusy && !draft.holdsLaunch\n  }"),
      "Launch is off while it waits (and while the ask shows, review-ask MED b)")
    XCTAssertTrue(code.contains("canLaunch: canLaunch, onLaunch: launchFromPopover)"), "the form gets that rule")
    XCTAssertTrue(code.contains("ownCopyLaunch.statusText ?? folderLaunch.statusText ?? (isStartingShell ? \"Starting shell…\" : nil)"))
    XCTAssertTrue(code.contains("if let status = launchStatusText {"), "the bar shows it")
  }

  /// The lane's source with line comments removed.
  private func code() throws -> String {
    try String(contentsOf: Self.lane, encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// The body of the function `signature` opens, up to its closing brace at two spaces' indent.
  private func body(of signature: String) throws -> Substring {
    let code = try code()
    let start = try XCTUnwrap(code.range(of: signature), "no \(signature)")
    let end = try XCTUnwrap(code.range(of: "\n  }\n", range: start.upperBound..<code.endIndex), "no end")
    return code[start.upperBound..<end.lowerBound]
  }
}
