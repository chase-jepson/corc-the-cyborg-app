import AgentStateCore
import Foundation
import OrchestrationCore

/// A sheet an agent cell's pane menu or banner opens (core-three §4): History, Show Handoff or Rotate To….
/// The grid hosts it (`SessionGridView`); F3 fills each body (`Rotation/RotationSheets.swift`) without
/// touching the grid files (A18a).
struct PaneAutomationSheet: Identifiable, Equatable {
  typealias Kind = PaneAutomationSheetKind

  let kind: Kind
  let pane: UUID
  /// The agent's name, as its cell header shows it.
  let agentName: String
  /// The failed rotation notice captured by Show Details, before its banner can change.
  let failureNotice: String?
  /// A Resume that completed after this History opening followed its agent to another pane.
  let resumeNotice: String?
  let resumeConfirmation: Generation?
  /// One History opening, retained when a rotation moves the agent to its successor's pane.
  let presentation: UUID

  init(
    kind: Kind, pane: UUID, agentName: String, failureNotice: String? = nil,
    resumeNotice: String? = nil, resumeConfirmation: Generation? = nil, presentation: UUID = UUID()
  ) {
    self.kind = kind
    self.pane = pane
    self.agentName = agentName
    self.failureNotice = failureNotice
    self.resumeNotice = resumeNotice
    self.resumeConfirmation = resumeConfirmation
    self.presentation = presentation
  }

  /// History openings have separate sheet(item:) identities, including a new opening on the same pane.
  /// A cutover keeps its opening, so SwiftUI updates it in place (review-f1 B13). Other kinds keep
  /// their existing kind identity.
  var id: String { kind == .history ? "\(kind.rawValue):\(presentation.uuidString)" : kind.rawValue }
}
