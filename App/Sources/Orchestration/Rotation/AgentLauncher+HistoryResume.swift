import Foundation
import OrchestrationCore

// History's Resume This Session (CT-151): what its decision reads (`HistoryResume`, OrchestrationCore).
extension AgentLauncher {
  /// The facts for the agent `runningPane` runs: its record, the agent panes in the grids (a staged
  /// successor is no pane anyone sees), the saved sessions and this Mac's accounts. nil when the pane runs
  /// no agent this launcher tracks. Reads the saved sessions file: call it off the main thread.
  func historyResumeFacts(runningPane: UUID) -> HistoryResume.Facts? {
    guard let running = tracker.record(for: runningPane) else { return nil }
    return HistoryResume.Facts(
      running: running, shown: tracker.allRecords.filter { paneCollection.pane($0.id) != nil },
      live: paneCollection.livePaneIDs, saved: (try? descriptorStore.load()) ?? [], accounts: toolchain.accounts)
  }
}
