import Foundation
import SessionPaneCore

/// One "agent finished" banner, never zero (owner ruling 2026-09-30): Corc's own waiting alert
/// stays, and Claude Code's banners are quieted for the agents Corc launches and watches. While
/// Corc can post its own banner at launch (`canPostWaitingBanners`; new, Own copy or relaunch;
/// Claude and Codex), the agent gets:
/// - `COMMANDOS_AGENT_SESSION=1`, which a Claude Code notification hook of the user's own can check;
/// - `stop:desktop-notify` in `ECC_DISABLED_HOOKS`, the ECC plugin's documented off switch for its
///   Stop banner (a comma-separated list of hook ids).
///
/// Otherwise neither is set, so Claude's banners are the only ones. Corc never adds either to a
/// shell pane (`SessionLaunchRequest.shell`): a `claude` typed in one is not watched by Corc.
public struct AgentBannerEnvironment: Equatable, Sendable {
  public static let markerVariable = "COMMANDOS_AGENT_SESSION"
  public static let disabledHooksVariable = "ECC_DISABLED_HOOKS"
  public static let stopBannerHookID = "stop:desktop-notify"

  /// Layered over the base environment.
  public let overrides: [String: String]
  /// Dropped after the overrides (`SessionLaunchRequest.removedEnvironmentPrefixes`).
  public let removedPrefixes: [String]

  /// Adds and drops nothing — for tests of the resolver's other rules.
  static let untouched = AgentBannerEnvironment(overrides: [:], removedPrefixes: [])

  /// What an agent Corc will not alert for, and a shell, drop. Corc started from one of its
  /// own agent panes inherits that pane's marker and the Stop banner id Corc added to
  /// `ECC_DISABLED_HOOKS`; left in, they would silence Claude for a session Corc does not alert
  /// for. The id goes only when the marker is there too — without it, the list is the user's own.
  /// A list left with no ids is dropped whole.
  static func withoutInheritedQuieting(_ baseEnvironment: [String: String]) -> AgentBannerEnvironment {
    let dropsMarker = AgentBannerEnvironment(overrides: [:], removedPrefixes: [markerVariable])
    guard baseEnvironment[markerVariable] != nil, let hooks = baseEnvironment[disabledHooksVariable] else {
      return dropsMarker
    }
    let entries = hooks.split(separator: ",", omittingEmptySubsequences: false)
    let kept = entries.filter { hookID($0) != stopBannerHookID }
    guard kept.count < entries.count else { return dropsMarker }
    guard kept.contains(where: { !hookID($0).isEmpty }) else {
      return AgentBannerEnvironment(overrides: [:], removedPrefixes: [markerVariable, disabledHooksVariable])
    }
    return AgentBannerEnvironment(
      overrides: [disabledHooksVariable: kept.joined(separator: ",")], removedPrefixes: [markerVariable])
  }

  /// Whether Corc's own waiting banner can appear on screen: Settings ▸ "Notify when an agent is
  /// waiting" is on, AND macOS shows Corc's banners (`NotificationBannerSettings.showsBanners`:
  /// authorized, alerts enabled, style not None). Anything else — or no answer from macOS yet — is
  /// false: quieting Claude then would leave no banner at all (orchestrator call and review 2026-09-30).
  public static func canPostWaitingBanners(isWaitingAlertsOn: Bool, banners: NotificationBannerSettings?) -> Bool {
    isWaitingAlertsOn && (banners?.showsBanners ?? false)
  }

  /// `canPostWaitingBanners`: as it is at the moment of launch. `baseEnvironment`: what the agent
  /// inherits — the ids already in its `ECC_DISABLED_HOOKS` are kept, in order.
  public static func agent(canPostWaitingBanners: Bool, baseEnvironment: [String: String]) -> AgentBannerEnvironment {
    guard canPostWaitingBanners else { return withoutInheritedQuieting(baseEnvironment) }
    return AgentBannerEnvironment(
      overrides: [
        markerVariable: "1",
        disabledHooksVariable: disabledHooks(baseEnvironment[disabledHooksVariable], adding: stopBannerHookID),
      ],
      removedPrefixes: [])
  }

  /// `existing` with `id` added at the end, unless ECC already reads `id` in it — ECC trims and
  /// lowercases each id (`hook-flags.js` `getDisabledHookIds`).
  static func disabledHooks(_ existing: String?, adding id: String) -> String {
    guard let existing, !hookID(existing).isEmpty else { return id }
    return existing.split(separator: ",").map(hookID).contains(id) ? existing : "\(existing),\(id)"
  }

  /// One entry of `ECC_DISABLED_HOOKS` as ECC reads it: trimmed and lowercased (`normalizeId`).
  static func hookID<Entry: StringProtocol>(_ entry: Entry) -> String {
    entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

extension SessionLaunchRequest {
  /// A shell pane: `commandName` in `projectDirectory` over `baseEnvironment`, less what an inherited
  /// marker brought (`AgentBannerEnvironment.withoutInheritedQuieting`) and any playbook run's tag
  /// (`AgentLaunchResolver.auditRunTagVariable`). Corc adds neither banner variable; the user's
  /// own `ECC_DISABLED_HOOKS` passes through as it is.
  public static func shell(
    commandName: String, projectDirectory: String, baseEnvironment: [String: String]
  ) -> SessionLaunchRequest {
    let banners = AgentBannerEnvironment.withoutInheritedQuieting(baseEnvironment)
    return SessionLaunchRequest(
      commandName: commandName, projectDirectory: projectDirectory, environmentOverrides: banners.overrides,
      removedEnvironmentPrefixes: banners.removedPrefixes + [AgentLaunchResolver.auditRunTagVariable]
        + anotherSessionIdentityPrefixes)
  }

  /// The variables that name ANOTHER live session, which a shell pane inherits when Corc was started
  /// from an agent's shell. A `claude` run in the pane then thinks it is that session's child: Claude Code
  /// 2.1.300 shows "Transcript saving is off — inherited CLAUDE_CODE_CHILD_SESSION marker" and writes no
  /// transcript (live QA 2026-10-18). What goes: the nesting marker `CLAUDECODE`, the child marker, the
  /// parent's messaging socket and token, its session id, pid, effort, IDE port and plugin data, the Codex
  /// thread id, the Codex companion's session id and transcript path, and Corc's own agent id and
  /// generation. The user's own configuration stays (`CLAUDE_CONFIG_DIR`, `ANTHROPIC_*`, proxies,
  /// `CLAUDE_CODE_EXPERIMENTAL_*`). Left alone because their role is not certain:
  /// `CLAUDE_CODE_SESSION_ATTENDED`, `CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE_EXECPATH`, `AI_AGENT`. Agent
  /// panes drop every `CLAUDE_CODE_*` (`AgentLaunchResolver.removedEnvironmentPrefixes`).
  static let anotherSessionIdentityPrefixes = [
    "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN",
    "CLAUDE_CODE_SESSION_ID", "CODEX_COMPANION_SESSION_ID", "CODEX_COMPANION_TRANSCRIPT_PATH",
    // A nesting marker inherited from whatever launched the app; it belongs to no shell (owner of the
    // lane's call, 2026-10-18). Agent panes drop it too, through `CLAUDECODE`.
    "CLAUDECODE",
    // The parent Claude session's own state and ports, and the Codex thread id (orchestrator ruling,
    // 2026-10-18), and an agent identity Corc set for a pane it launched and then got started from.
    // Kept: `GIT_ASKPASS` and `VSCODE_GIT_*` — a user may start Corc from VS Code on purpose.
    "CLAUDE_PID", "CLAUDE_EFFORT", "CLAUDE_CODE_SSE_PORT", "CLAUDE_PLUGIN_DATA", "CODEX_THREAD_ID",
    AutomationLaunchArguments.agentIDVariable, AutomationLaunchArguments.generationVariable,
  ]
}
