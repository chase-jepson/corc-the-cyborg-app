import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// cl5b, end to end over fake CLIs (CT-176, PQ-2): a lead on Claude 2.1.302 (the strict input list) sits at its
/// prompt while its teammate works — the teammate's ticker prints every 0.5 s under the input box, so the byte rule
/// never reads the pane quiet.
/// Rotate Now asks first (CT-149: "1 teammate still runs — rotating ends it."); Rotate Anyway is the owner's word.
/// Before, the handoff request then waited for the ticker: "Rotating when the agent pauses." for the teammate's whole
/// run (headed QA E.3: 5 min 22 s). Now it goes in at once: the lead's own rows stood still, its flow showed at its
/// bottom, and the view drew every frame read. The pane draws Claude 2.1.302's layout and keeps its lead region as the
/// App's view does (`FakeLeadRegion`); the tick's verdict and the injector read both.
final class ClaudeRegionRuleRotationTests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private var handoffNonce: String { RotationFakeCLIHarness.nonces[0] }

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
    harness.launchVersion = "2.1.302"
    harness.drawsLeadRegion = true
  }

  override func tearDown() {
    harness.close()
  }

  /// ⟲ Rotate Anyway types the handoff request into the idle lead while its teammate's ticker still prints.
  func testRotateAnywayAsksAnIdleLeadForItsHandoffWhileItsTeammateTicks() async throws {
    let teammate: [String: Any] = ["id": "t00000001", "type": "teammate", "status": "running", "description": "lane 2"]
    try harness.write(
      [
        harness.statusLine(version: "2.1.302", generation: 1),
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 1),
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "start lane 2"], generation: 1),
        // The teammate's first tool line comes inside the lead's turn, before the Stop that lists it.
        try harness.hook(
          ["hook_event_name": "PreToolUse", "prompt_id": "p1", "tool_name": "Read", "agent_id": ClaudeSubAgentHookRotationTests.subAgentID,
           "agent_type": "lane-x"], generation: 1),
        try harness.hook(
          ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Lane 2 started.", "background_tasks": [teammate]],
          generation: 1),
      ].joined(), to: "a-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: handoffNonce)],
        generation: 1),
      to: "a-enter1.lines")
    try harness.write("", to: "a.tick")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let live = SessionDependents(teammates: 1)
    let isListed = await harness.tick(
      until: { self.harness.pane(of: self.harness.predecessor)?.monitor.current.signals.machine.dependents == live }, within: 20)
    XCTAssertTrue(isListed, "the lead's Stop listed its teammate")

    // The lead's turn as the screen showed it: its spinner on the flow's last row, seen by a look.
    let watched = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let screens = try XCTUnwrap(harness.screens(of: watched.pane.id))
    screens.box.showTurn(true)
    let isProved = await harness.tick(until: { screens.region.isAtBottom }, within: 5)
    XCTAssertTrue(isProved, "no look saw the lead's spinner on the flow's last row")
    screens.box.showTurn(false)
    let quiet = AgentInputStateMachine.quietOutputSeconds
    let isTicking = await harness.tick(
      until: { !watched.monitor.current.signals.terminal.isQuiet(for: quiet, now: Date()) }, within: 5)
    XCTAssertTrue(isTicking, "the ticker never made the byte rule busy")

    await harness.tick(owner: .rotateNow)
    XCTAssertEqual(harness.statuses.last?.wait, .subAgentsRunning(live), "Rotate Now asks first")
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing is typed before the owner's word")
    await harness.tick(owner: .rotateAnyway)

    let isAsked = await harness.tick(until: { self.harness.read("a-stdin.log").contains(self.handoffNonce) }, within: 8)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(
      isAsked, "phases: \(phases); status: \(String(describing: harness.statuses.last)); writes: \(harness.writeOutcomes)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: harness.file("a.tick").path), "the ticker ran throughout")
  }
}
