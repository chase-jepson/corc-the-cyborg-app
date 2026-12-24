import Foundation
import SessionPaneCore

/// An open History or Show Handoff sheet at a cutover (review-f1 B13): the successor takes the
/// predecessor's cell, and the sheet follows the agent to the successor's pane instead of closing with
/// the predecessor's.
public enum PaneSheetFollow {
  /// The pane `pane`'s sheet belongs to after `replacements`.
  public static func pane(_ pane: UUID, after replacements: [PaneReplacements.Replacement]) -> UUID {
    replacements.first { $0.old == pane }?.new ?? pane
  }
}
