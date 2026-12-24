/// What a pane is, for listing it: a plain shell or an agent, its header label, and the project it
/// belongs to (`ProjectContext.id`, the folder path). Launch time lives in `PaneActivity`.
public struct SessionPaneMetadata: Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    case shell
    case agent
  }

  public let kind: Kind
  public let label: String
  public let projectID: String
  /// The `cos/…` branch of the agent's own copy, shown as a chip on its tile; nil in the project folder.
  public let worktreeBranch: String?

  public init(kind: Kind, label: String, projectID: String, worktreeBranch: String? = nil) {
    self.kind = kind
    self.label = label
    self.projectID = projectID
    self.worktreeBranch = worktreeBranch
  }
}
