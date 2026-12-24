import Foundation
@testable import OrchestrationCore
import XCTest

/// C0b delta 11 (corc1's ruling on review-cxw S5): a Codex launch that Codex's background server runs is
/// reads only — no writes (nothing typed, no kickoff) and no `commandos` MCP server, which would start
/// outside the pane's tree, where the peer check refuses it. Under `--no-daemon` nothing changes (C0b-3).
final class CodexDaemonRouteTests: XCTestCase {
  private typealias Fixture = AutomationLaunchArgumentsTests

  private func hasServer(_ arguments: AutomationLaunchArguments) -> Bool {
    arguments.codexArguments.contains { $0.hasPrefix("mcp_servers.commandos.") }
  }

  private func arguments(_ parts: AutomationLaunchArguments.Parts, kickoff: String? = nil) -> AutomationLaunchArguments {
    AutomationLaunchArguments(
      agent: Fixture.agent, helperPath: Fixture.helperPath, dataRoot: Fixture.dataRoot, socketPath: Fixture.socketPath,
      parts: parts, kickoff: kickoff)
  }

  /// ⟲ Through the server: reads only — no writes, so no `-c mcp_servers.commandos.*` and a kickoff the
  /// resolver refuses (fail closed) — with the reason to keep and log; the notice hides stay.
  func testADaemonRoutedCodexLaunchIsReadsOnly() throws {
    XCTAssertTrue(hasServer(arguments(Fixture.everything)), "the fixture has the server")

    let routed = CodexDaemonRoute.parts(Fixture.everything, withoutDaemon: false)

    XCTAssertFalse(routed.parts.writes)
    XCTAssertFalse(routed.parts.messages)
    XCTAssertEqual(routed.readsOnlyReason, CodexDaemonRoute.readsOnlyReason)
    XCTAssertFalse(hasServer(arguments(routed.parts)))
    XCTAssertTrue(arguments(routed.parts).codexArguments.contains("notice.hide_full_access_warning=true"))
    XCTAssertThrowsError(
      try Fixture.request(.codexPersonal, arguments(routed.parts, kickoff: "Corc handoff: go on.")),
      "a kickoff with no writes")
  }

  /// ⟲ Under `--no-daemon` the server is the pane root's child: the parts are unchanged.
  func testANoDaemonCodexLaunchKeepsItsServer() {
    let routed = CodexDaemonRoute.parts(Fixture.everything, withoutDaemon: true)
    XCTAssertEqual(routed.parts, Fixture.everything)
    XCTAssertNil(routed.readsOnlyReason)
  }
}
