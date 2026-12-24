import Foundation
import XCTest

/// The App has no test target: pin that Settings never waits for the login shell (review L3) and that
/// it updates when the login shell answers (review L4). A read of `launchEnvironment`'s environment
/// blocks until the resolver answers, and `loginShellFallback` is not observed; the tabs read
/// `AppModel.launchEnvironmentAnswer`, an observed property AppModel fills from `resolution()`.
/// A pin of the source text only — it proves no rendering. Line comments are removed first.
final class SettingsEnvironmentSourceTests: XCTestCase {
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

  /// ⟲ No Settings tab reads the environment that waits for the login shell, or the unobserved reason.
  func testNoSettingsTabReadsTheWaitingEnvironment() throws {
    let files = try FileManager.default.contentsOfDirectory(atPath: Self.app.appendingPathComponent("Settings").path)
      .filter { $0.hasSuffix(".swift") }
    XCTAssertFalse(files.isEmpty, "no Settings sources found")
    for file in files {
      let source = try code("Settings/\(file)")
      for read in ["launchEnvironment.baseEnvironment", "launchEnvironment.childEnvironment", "loginShellFallback"] {
        XCTAssertFalse(source.contains(read), "\(file) reads \(read)")
      }
    }
  }

  /// ⟲ The PATH warning and the fallback note come from the published answer, which AppModel sets
  /// when `resolution()` returns.
  func testTheTabsReadTheAnswerAppModelPublishes() throws {
    XCTAssertTrue(try code("Settings/GeneralSettingsTab.swift").contains("model.launchEnvironmentAnswer?.environment"))
    XCTAssertTrue(try code("Settings/AgentsSettingsTab.swift").contains("model.launchEnvironmentAnswer?.settingsNote"))
    let model = try code("AppModel.swift")
    XCTAssertTrue(model.contains("private(set) var launchEnvironmentAnswer: UserEnvironmentResolution?"))
    XCTAssertTrue(model.contains("let answer = await launchEnvironment.resolution()"))
    XCTAssertTrue(model.contains("self?.launchEnvironmentAnswer = answer"))
  }

  /// ⟲ Owner ruling R4: while a second try at a slow login shell runs, AppModel publishes its outcome
  /// when it ends, so the note changes (or goes away) and the PATH warning reads the new PATH, with
  /// the tab open. An answer already in counts as final only when no second try runs.
  func testAppModelPublishesTheSecondTrysOutcome() throws {
    let model = try code("AppModel.swift")
    XCTAssertTrue(model.contains("if let answer = launchEnvironment.answer, answer.secondTry != .running {"))
    XCTAssertTrue(
      model.contains(
        "self?.launchEnvironmentAnswer = answer\n      guard answer.secondTry == .running else { return }\n"
          + "      let final = await launchEnvironment.finalResolution()\n      self?.launchEnvironmentAnswer = final"),
      "AppModel never publishes the second try's outcome")
  }
}
