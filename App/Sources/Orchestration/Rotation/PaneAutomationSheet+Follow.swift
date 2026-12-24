import Foundation
import OrchestrationCore
import SessionPaneCore

extension PaneAutomationSheet {
  /// The sheet after the grid applied `replacements` (review-f1 B13): at a cutover the successor takes
  /// the predecessor's cell, and an open History or Show Handoff follows the agent there.
  func following(_ replacements: [PaneReplacements.Replacement]) -> PaneAutomationSheet {
    let pane = PaneSheetFollow.pane(pane, after: replacements)
    guard pane != self.pane else { return self }
    return PaneAutomationSheet(
      kind: kind, pane: pane, agentName: agentName, failureNotice: failureNotice,
      resumeNotice: resumeNotice, resumeConfirmation: resumeConfirmation, presentation: presentation)
  }
}
