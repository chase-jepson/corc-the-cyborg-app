import Foundation

/// A rotation asks once whether its successor gets Corc's message tools (review-cx D2, review-f3b MF-2): the
/// built handoff, the kickoff and the launch request all go by that one answer. The launch carries it out exactly or
/// never starts (K1): a successor whose prepared arguments carry other tools than its kickoff named — either way — is
/// refused before anything is staged or spawned. The rotation rolls back, and the session it would replace runs on
/// with its tools and its messages.
public enum KickoffToolsMismatch: Sendable, Equatable {
  /// The kickoff names the tools (it may point at `read_messages`); the launch would start without them
  /// (Settings ▸ Messages turned off during the rotation, say).
  case startsWithoutThem
  /// The kickoff says the session has none (`RotationTemplates.noMessageToolsLine`) and names no message; the launch
  /// would start with them, and nothing would point it at the messages its earlier session received.
  case startsWithThem

  /// nil when the launch carries exactly what the kickoff named.
  public static func of(kickoffNamesTools: Bool, launch parts: AutomationLaunchArguments.Parts) -> KickoffToolsMismatch? {
    switch (kickoffNamesTools, parts.mcpServer) {
    case (true, false): .startsWithoutThem
    case (false, true): .startsWithThem
    default: nil
    }
  }
}
