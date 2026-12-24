import CommandOSShell
import Foundation

/// WS-E — the orchestration bridge conformer. Its status line is the agent automation's state (core-three
/// I1a #5). The offline line it once built from the engines' configuration (allocation policy, rotation
/// trigger, messaging address) is gone (A18d): those engines now run through `AgentAutomationHub`.
struct OrchestrationBridgeService: OrchestrationBridge {
  /// nil in a snapshot run.
  private let automation: AgentAutomationHub?

  init(automation: AgentAutomationHub?) {
    self.automation = automation
  }

  func prepare(for project: ProjectContext) async {
    // Nothing to warm per project: each agent's automation starts with its launch.
  }

  /// "Automation on", or why it is off.
  func status(for project: ProjectContext) async -> String {
    guard let automation else { return "Automation off in this run" }
    return await MainActor.run { automation.statusText }
  }
}
