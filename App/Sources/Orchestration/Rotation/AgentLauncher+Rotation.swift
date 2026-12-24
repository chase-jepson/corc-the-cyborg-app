import Foundation
import GitPanelCore
import OrchestrationCore
import SessionPaneCore

/// What the rotation reads of the launcher (core-three F3), kept in an `AgentLauncher` file: no other
/// App file reads the launcher's internals (I1c's pin).
extension AgentLauncher {
  /// The record of an agent pane: its name, folder, account and model.
  func rotationRecord(of pane: UUID) -> AgentSessionRecord? {
    tracker.record(for: pane)
  }

  /// A git runner with the user's own environment, for the built handoff's `git status` (F3 #8).
  func handoffGitRunner() -> GitCommandRunner {
    GitCommandRunner(launchEnvironment: launchEnvironment)
  }

  /// Launch recovery's rebuilt entry (I8), in its own place in the saved sessions.
  func saveRecoveredEntry(_ descriptor: AgentSessionDescriptor) throws {
    try descriptorQueue.sync {
      try SuccessorAdoption.save(
        descriptor, replacing: descriptor.id, load: descriptorStore.load, save: descriptorStore.save)
    }
  }
}
