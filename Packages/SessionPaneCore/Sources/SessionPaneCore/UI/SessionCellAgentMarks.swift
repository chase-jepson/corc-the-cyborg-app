import Foundation

/// One chip in an agent cell's header: the context meter (`42%`), or a mark a service publishes (`✉ 1`,
/// "Rotation held"). Its words come in already made: the meter's from AgentSignalsCore's
/// `ContextMeterText`, a badge's from its service.
public struct SessionCellChip: Hashable, Sendable {
  public let text: String
  /// The hover text: where the number comes from, or why there is none.
  public let help: String
  public let accessibilityLabel: String
  /// Grey: a stale number, or none.
  public let isMuted: Bool

  public init(text: String, help: String, accessibilityLabel: String, isMuted: Bool = false) {
    self.text = text
    self.help = help
    self.accessibilityLabel = accessibilityLabel
    self.isMuted = isMuted
  }
}

/// What an agent cell's header shows beyond a shell's (core-three §4, F1 #2): the context meter, how
/// many times a fresh session took over (`↻ N`), and the badges services publish into the board.
public struct SessionCellAgentMarks: Hashable, Sendable {
  public let context: SessionCellChip?
  /// Rotations and failovers that won their cutover: `↻ N` beside the name when above 0.
  public let takeovers: Int
  public let badges: [SessionCellChip]

  public static let none = SessionCellAgentMarks()

  public init(context: SessionCellChip? = nil, takeovers: Int = 0, badges: [SessionCellChip] = []) {
    self.context = context
    self.takeovers = takeovers
    self.badges = badges
  }
}
