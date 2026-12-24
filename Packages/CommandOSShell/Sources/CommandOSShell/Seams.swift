import SwiftUI

/// The integration seams the app shell (WS-A) renders and the feature lanes fill. Each is a small,
/// single-responsibility protocol. The shell owns none of the internals: it asks a conformer for a
/// view (or, for orchestration, drives a non-visual bridge) and renders whatever comes back. A lane
/// implements its conformer in ITS OWN files against this contract — the shell never changes to
/// accommodate a lane.
///
/// Pane providers return a type-erased `AnyView` deliberately: the shell stores heterogeneous
/// conformers side by side and must not know a lane's concrete view type. This is the one place
/// `AnyView` earns its keep — a plugin boundary, not a lazy shortcut inside a view body.

/// WS-B — hosts a live agent session (the running Claude/Codex terminal + steering controls).
@MainActor
public protocol SessionPaneHosting: Sendable {
  func sessionPane(for project: ProjectContext) -> AnyView
}

/// WS-C — browse and edit the project's files.
@MainActor
public protocol FileWorkspaceProviding: Sendable {
  func fileWorkspace(for project: ProjectContext) -> AnyView
}

/// WS-D — the git panel: working-tree diff, stage, commit, push.
@MainActor
public protocol GitPanelProviding: Sendable {
  func gitPanel(for project: ProjectContext) -> AnyView
}

/// WS-E — the non-visual orchestration bridge: prepares a project for agent work and reports its
/// readiness. The runtime that actually launches and coordinates agents (over the Session* packages)
/// lives behind this seam; the shell only prepares a project on selection and shows the status.
public protocol OrchestrationBridge: Sendable {
  /// Do whatever setup a project needs before agents can run (index, warm caches, attach). Idempotent.
  func prepare(for project: ProjectContext) async
  /// A short, human-readable readiness line the shell can surface (e.g. "idle", "2 sessions").
  func status(for project: ProjectContext) async -> String
}
