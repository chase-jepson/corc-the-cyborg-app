import Foundation

/// What ends with a Claude session's process besides its OS child processes (review-install S1): the in-process
/// teammates, the background sub-agents and the other background tasks Claude runs for it, and its scheduled
/// tasks. A rotation retires the process, so each of them dies with it — and nothing but the session itself
/// knows they are there.
///
/// The source is the session's own `Stop` hook (V1n, live on 2.1.296): `background_tasks` lists every background
/// task still running or pending, each with a `type` word — "teammate" for an in-process teammate (listed while
/// it works AND while it sits idle), "subagent" for a background sub-agent — and `session_crons` lists the
/// session's scheduled tasks. Every other listed task is a background task here (corc's ruling, fail closed): a
/// monitor, a workflow, a cloud session, a kind Corc does not know. One kind counts for nothing: "shell",
/// a background shell, is an OS child that the rotation's process scan holds for with its own banner.
///
/// What the list can't tell: a teammate's own foreground sub-agent and a failed agent are not listed, and the
/// list is only as fresh as the session's last `Stop`. So a sub-agent's own hook line since that `Stop` counts
/// too (`AgentInputStateMachine.dependents`). Counts only: no names, no ids.
///
/// A Codex session's dependents are its sub-agents, from their own rollouts (`CodexSubAgentLedger`, CX8): one with a
/// turn of this launch open counts in `subAgents`, and one Corc can't tell of in `unclearSubAgents`.
public struct SessionDependents: Sendable, Equatable {
  /// In-process teammates (`type` "teammate").
  public var teammates: Int
  /// Background sub-agents (`type` "subagent"), and agents known only by their own hook lines.
  public var subAgents: Int
  /// Every other background task the session owns: a monitor, a workflow, a cloud session — and one Corc
  /// could not read: no `type`, a type word it does not know, a list in a shape it does not know. Never a
  /// background shell (`shellType`).
  public var backgroundTasks: Int
  /// Scheduled tasks (`session_crons`): a cron or a `/loop`.
  public var scheduledTasks: Int
  /// Codex sub-agents Corc can't tell have ended. They hold as the others do, in words of their own, and Rotate Anyway
  /// passes them: Chase's "Hold, one click sends" (2026-11-03). One known to run never counts here.
  public var unclearSubAgents: Int

  public init(
    teammates: Int = 0, subAgents: Int = 0, backgroundTasks: Int = 0, scheduledTasks: Int = 0, unclearSubAgents: Int = 0
  ) {
    self.teammates = max(0, teammates)
    self.subAgents = max(0, subAgents)
    self.backgroundTasks = max(0, backgroundTasks)
    self.scheduledTasks = max(0, scheduledTasks)
    self.unclearSubAgents = max(0, unclearSubAgents)
  }

  public static let none = SessionDependents()

  /// The `type` words of the tasks that are agents (Claude 2.1.296's own words).
  public static let teammateType = "teammate"
  public static let subAgentType = "subagent"
  /// The one `type` word that is no dependent: a background shell is an OS child, and the rotation's process
  /// scan holds for it and names it. Every other word 2.1.296 can list ("monitor", "workflow", "MCP task",
  /// "dream", "auto-mode scan", "memory import", "cloud session"), and any word a later version adds, is a
  /// background task here.
  public static let shellType = "shell"

  public var isEmpty: Bool { self == .none }

  /// Teammates, sub-agents and the other background tasks.
  public var agents: Int { teammates + subAgents + backgroundTasks }

  /// A teammate or a background sub-agent: each has a conversation of its own that Claude's pane can show (cl5a,
  /// `ClaudeViewReader`). Other background tasks have none.
  public var hasAgentConversations: Bool { teammates + subAgents > 0 }

  /// Whether more of any kind is here than `passed` — what the owner's Rotate Anyway named. With none passed,
  /// anything here is more. Counts only: one that ended and another that started in its place look the same.
  public func exceeds(_ passed: SessionDependents?) -> Bool {
    guard let passed else { return !isEmpty }
    return teammates > passed.teammates || subAgents > passed.subAgents || backgroundTasks > passed.backgroundTasks
      || scheduledTasks > passed.scheduledTasks || unclearSubAgents > passed.unclearSubAgents
  }

  /// "2 teammates, 1 sub-agent and 1 scheduled task"; "" when there is none. A doubt, on its own, says so. Provisional words.
  public var listText: String {
    if isOnlyUnclear { return "a sub-agent Corc can't tell has ended" }
    let parts = [
      Self.counted(teammates, "teammate"), Self.counted(subAgents, "sub-agent"),
      Self.counted(backgroundTasks, "background task"), Self.counted(scheduledTasks, "scheduled task"),
    ].compactMap { $0 }
    guard let last = parts.last else { return "" }
    return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
  }

  /// All that holds is a sub-agent Corc can't tell has ended.
  public var isOnlyUnclear: Bool { unclearSubAgents > 0 && agents + scheduledTasks == 0 }

  /// The same, without the sub-agents Corc can't tell of: while that doubt is young, it holds as a wait and asks nothing.
  public var withoutUnclear: SessionDependents {
    SessionDependents(
      teammates: teammates, subAgents: subAgents, backgroundTasks: backgroundTasks, scheduledTasks: scheduledTasks)
  }

  /// More than one of them in all.
  public var isPlural: Bool { agents + scheduledTasks > 1 }

  private static func counted(_ count: Int, _ noun: String) -> String? {
    count > 0 ? "\(count) \(noun)\(count == 1 ? "" : "s")" : nil
  }
}
