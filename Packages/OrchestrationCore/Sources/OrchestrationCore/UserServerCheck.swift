import Foundation
import SessionAllocation

/// What a launch knows of an MCP server named `commandos` in the user's own setup (MED-4, review-f2 B11).
/// Both `defined` and `unchecked` fail closed; they differ only in what Corc says (review-f6 B5).
public enum UserServerCheck: Sendable, Equatable {
  /// No such server.
  case none
  /// The user's config defines one.
  case defined
  /// Not known: a config file couldn't be read or parsed, the read ran out of time, or the last answer is
  /// older than `LaunchLookupFreshness.maximumAge`.
  case unchecked

  /// Whether the launch must treat a user server as there.
  public var mayDefineServer: Bool { self != .none }

  /// A check's finding: unknown is `unchecked`, never `defined`.
  public init(_ finding: ClaudeMCPServerCheck.Finding) {
    switch finding {
    case .none: self = .none
    case .defined: self = .defined
    case .unknown: self = .unchecked
    }
  }
}

/// Why one launch's message tools fall short, for the Agents ▸ Messages tab (MED-4, review-f2 B11,
/// review-f6 B5): each note keeps the true reason, found or couldn't check.
public enum MessageToolsNote: Sendable, Equatable {
  /// Claude: the tools are there but not pre-approved; Claude asks before each one.
  case notPreApproved(UserServerCheck)
  /// Codex: no `commandos` server at all, so messages to it wait (review-cx S3).
  case codexWithoutTools(UserServerCheck)
  /// No `commandos` server for a reason of the launch's own (review-cx D1), so messages to it wait.
  case startedWithoutTools(LaunchWithoutTools)

  /// The note of one launch, from its final parts (review-cx D1): every launch whose arguments carry no
  /// `commandos` server, though it could be written to, gets one with its true reason. Without writes the
  /// pane's automation use already holds every write, so it needs none. nil when the tools are there and
  /// pre-approved.
  public static func forLaunch(
    provider: Provider, messagesEnabled: Bool, serverCheck: UserServerCheck, parts: AutomationLaunchArguments.Parts,
    throughCodexDaemon: Bool
  ) -> MessageToolsNote? {
    if parts.mcpServer { return parts.toolsPreApproved ? nil : .notPreApproved(serverCheck) }
    if throughCodexDaemon { return .startedWithoutTools(.codexDaemon) }
    if provider == .codex, serverCheck.mayDefineServer { return .codexWithoutTools(serverCheck) }
    if !messagesEnabled { return .startedWithoutTools(.messagesOff) }
    return nil
  }
}

/// Why a launch got no `commandos` server of its own accord (review-cx D1).
public enum LaunchWithoutTools: Sendable, Equatable {
  /// Settings ▸ Messages was off when it launched; turning it on later gives this session no tools.
  case messagesOff
  /// Codex's background server runs it, so it is reads only (C0b delta 11, review-cxw S5).
  case codexDaemon
}
