import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore

// History's Resume This Session (CT-151, Q116). Glue only: which rows get a button and what a click does
// are `HistoryResume`'s (OrchestrationCore); the resume is Relaunch's (`AgentLauncher.resumeFromHistory`).
extension RotationService {
  /// Each row's button and known-ended label for `lineage`. The fresh facts are read off the main thread.
  func historyDisplay(pane: UUID, lineage: AgentLineage) async -> HistoryResume.Display? {
    guard let launcher = hub.launcher else { return nil }
    return await OwnThread.run {
      launcher.historyResumeFacts(runningPane: pane).map { HistoryResume.display(lineage, facts: $0) }
    }
  }

  /// A click on `generation`'s button: decided again by the facts of now, on the lineage read again. A
  /// conversation already open in a pane is focused by the sheet, never started twice; a folder another
  /// live agent uses asks first (P7) unless `sharedFolderConfirmed`. The resumed agent starts with "Don't
  /// Rotate This Session" on: a context rotation left its conversation at or over the mark, and an
  /// automatic rotation would hand it off again before the owner's first prompt (review-hres S5). It is on
  /// for this run even when it can't be saved, and the row's warning says so (review-hres L13).
  func resumeSession(_ generation: Generation, pane: UUID, sharedFolderConfirmed: Bool) async -> HistoryResume.Outcome {
    guard let launcher = hub.launcher, case .loaded(let lineage) = await history(pane: pane) else {
      return .problem(HistoryResume.noLongerOffered)
    }
    let action = await OwnThread.run {
      launcher.historyResumeFacts(runningPane: pane).map {
        HistoryResume.action(for: generation, in: lineage, facts: $0, sharedFolderConfirmed: sharedFolderConfirmed)
      } ?? .refused(HistoryResume.noLongerOffered)
    }
    switch action {
    case .focus(let open):
      return .focus(open)
    case .confirmSharedFolder:
      return .confirmSharedFolder
    case .refused(let reason):
      return .problem(reason)
    case .resume(let old):
      do {
        let outcome = try await launcher.resumeFromHistory(old, besides: pane)
        let isOptOutSaved = hub.agent(ofPane: outcome.id).map { hub.startOptedOut($0.agentID) } ?? true
        return .launched(
          outcome.id, warning: HistoryResume.launchedWarning(outcome.persistenceWarning, isOptOutSaved: isOptOutSaved))
      } catch {
        return .problem("Resume failed: \(launcher.message(for: error))")
      }
    }
  }
}
