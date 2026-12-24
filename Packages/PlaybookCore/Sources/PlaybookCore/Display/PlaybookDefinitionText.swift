import Foundation

extension PlaybookDefinition {
  /// The header's name as the window shows it: one line, nothing hidden (`PlaybookAgentText`). The
  /// parser keeps the file's text as written, and an agent can write the file.
  public var shownName: String { PlaybookAgentText.line(name) }

  public var shownRole: String { PlaybookAgentText.line(role) }

  /// "Sources/, App/", or "The whole repository".
  public var shownTargets: String {
    isWholeRepository ? "The whole repository" : targets.map(PlaybookAgentText.line).joined(separator: ", ")
  }
}
