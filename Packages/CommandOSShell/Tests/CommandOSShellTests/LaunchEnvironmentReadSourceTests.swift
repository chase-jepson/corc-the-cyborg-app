import Foundation
import XCTest

/// Review-envretry L2: the base environment can switch during a run (a second try at a slow login
/// shell). A launch that reads it twice — once for the rule that builds some overrides (the agent
/// banner rule, a shell's), once at the spawn — could mix two bases. Each launch reads it ONCE and
/// hands that read to the spawn (`SessionRegistry.create(baseEnvironment:)`). The App has no test
/// target, so pin the wiring in the source; line comments are removed first.
final class LaunchEnvironmentReadSourceTests: XCTestCase {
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

  /// ⟲ An agent launch reads the base once, builds the banner rule from it, and spawns over it — for
  /// Codex (colors answered from the read loop) and Claude alike.
  func testAnAgentLaunchReadsTheBaseOnceForTheBannerRuleAndTheSpawn() throws {
    // `AgentLauncher.swift` and the extension files it was split into (review-i1c); the successor
    // launcher's file reads its own base once for its own spawn.
    let launcher = try [
      "AgentLauncher.swift", "AgentLauncher+OwnCopyLock.swift", "AgentLauncher+CodexConversation.swift",
      "AgentLauncher+SavedSessions.swift",
    ].map { try code("Orchestration/" + $0) }.joined(separator: "\n")
    XCTAssertEqual(
      launcher.components(separatedBy: "launchEnvironment.baseEnvironment").count - 1, 1,
      "the agent launcher reads the base more than once")
    XCTAssertTrue(launcher.contains("let baseEnvironment = launchEnvironment.baseEnvironment\n"))
    XCTAssertTrue(launcher.contains(".agent(canPostWaitingBanners: canPostWaitingBanners, baseEnvironment: baseEnvironment)"))
    XCTAssertTrue(
      launcher.contains(
        "request: request, metadata: metadata, id: id, baseEnvironment: baseEnvironment,\n"
          + "        answeringColorQueriesFrom: TerminalThemeState.liveColors)"),
      "a Codex spawn reads the base again")
    XCTAssertTrue(
      launcher.contains("try registry.create(request: request, metadata: metadata, id: id, baseEnvironment: baseEnvironment)"),
      "a Claude spawn reads the base again")
  }

  /// ⟲ A shell launch spawns over the same base its request's rule was built from.
  func testAShellLaunchSpawnsOverTheBaseItsRequestWasBuiltFrom() throws {
    let lane = try code("Sessions/SessionsLane.swift")
    XCTAssertTrue(
      lane.contains(
        "request: .shell(commandName: commandName, projectDirectory: project.url.path, baseEnvironment: baseEnvironment),\n"
          + "        metadata: SessionPaneMetadata(kind: .shell, label: commandName, projectID: project.id),\n"
          + "        baseEnvironment: baseEnvironment)"),
      "the shell's spawn reads the base again")
  }
}
