import CommandOSShell
import SessionAllocation
import SessionPaneCore
import UserNotifications
import XCTest

@testable import OrchestrationCore

/// One "agent finished" banner, never zero (owner ruling 2026-09-30; orchestrator call on permission):
/// while CommandOS can post its own waiting banner at launch — alerts on AND macOS lets it — an agent
/// carries `COMMANDOS_AGENT_SESSION=1` and has ECC's Stop banner (`stop:desktop-notify`) in
/// `ECC_DISABLED_HOOKS`; otherwise it carries neither; a shell never carries either. Every environment
/// check reads the child environment `SessionLauncher` would really hand the process.
final class AgentBannerEnvironmentTests: XCTestCase {
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [
      .personal: "/private/tmp/fixtures/claude-personal",
      .work: "/private/tmp/fixtures/claude-work",
    ],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [
      .personal: "/private/tmp/fixtures/codex-home-personal",
      .work: "/private/tmp/fixtures/codex-home-work",
    ])
  /// The personal account is Claude's own default folder (as on the owner's Mac): it launches with no
  /// CLAUDE_CONFIG_DIR — the resolver's other Claude branch.
  private let defaultHomeToolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [
      .personal: "/private/tmp/fixtures/claude-personal",
      .work: "/private/tmp/fixtures/claude-work",
    ],
    claudeDefaultConfigDir: "/private/tmp/fixtures/claude-personal",
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"])
  private let plainBase = ["PATH": "/usr/bin", "HOME": "/private/tmp/fixture-home"]
  private let sessionID = UUID(uuidString: "5F0C1D7E-0000-4000-8000-000000000001")!

  private func childEnvironment(
    _ subscription: Subscription, canPost: Bool, base: [String: String],
    conversation: AgentConversationLaunch? = nil, setsWorkingDirectory: Bool = false,
    toolchain: AgentToolchain? = nil
  ) throws -> [String: String] {
    let request = try AgentLaunchResolver(toolchain: toolchain ?? self.toolchain).resolve(
      subscription: subscription, model: "opus", projectDirectory: "/private/tmp/repo", conversation: conversation,
      setsWorkingDirectory: setsWorkingDirectory,
      banners: .agent(canPostWaitingBanners: canPost, baseEnvironment: base), automation: nil)
    return try launcher(base: base).makeConfiguration(for: request).environment
  }

  private func launcher(base: [String: String]) -> SessionLauncher {
    SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: base), pathResolver: { name, _ in "/private/tmp/bin/\(name)" },
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
  }

  // MARK: Can CommandOS post its own banner?

  private func settings(
    _ authorization: UNAuthorizationStatus, _ alertSetting: UNNotificationSetting = .enabled,
    _ alertStyle: UNAlertStyle = .banner
  ) -> NotificationBannerSettings {
    NotificationBannerSettings(authorization: authorization, alertSetting: alertSetting, alertStyle: alertStyle)
  }

  /// Only an on-screen banner of CommandOS's own lets Claude's be quieted: alerts on in Settings, and
  /// macOS shows CommandOS's banners (`NotificationBannerSettings.showsBanners`). Anything else — off,
  /// denied, unanswered, provisional, alert style None, alerts disabled, no answer yet — would leave no
  /// banner at all, so Claude keeps its own.
  func testCommandOSCanPostOnlyWhileAlertsAreOnAndMacOSShowsItsBanners() {
    for shows in [settings(.authorized, .enabled, .banner), settings(.authorized, .enabled, .alert)] {
      XCTAssertTrue(AgentBannerEnvironment.canPostWaitingBanners(isWaitingAlertsOn: true, banners: shows))
      XCTAssertFalse(AgentBannerEnvironment.canPostWaitingBanners(isWaitingAlertsOn: false, banners: shows))
    }
    let silent = [
      settings(.denied), settings(.notDetermined), settings(.provisional), settings(.authorized, .enabled, .none),
      settings(.authorized, .disabled), settings(UNAuthorizationStatus(rawValue: 99)!),
    ]
    for banners in silent {
      XCTAssertFalse(
        AgentBannerEnvironment.canPostWaitingBanners(isWaitingAlertsOn: true, banners: banners), "\(banners)")
    }
    XCTAssertFalse(AgentBannerEnvironment.canPostWaitingBanners(isWaitingAlertsOn: true, banners: nil))
  }

  /// End to end, from macOS's settings to the agent's environment: only authorized with banners on
  /// quiets Claude; every other case keeps Claude's banners and still drops an inherited marker.
  func testMacOSNotificationSettingsDecideTheAgentEnvironment() throws {
    let base = plainBase.merging(["COMMANDOS_AGENT_SESSION": "1"]) { current, _ in current }
    let cases: [(NotificationBannerSettings, Bool)] = [
      (settings(.authorized), true), (settings(.denied), false), (settings(.notDetermined), false),
      (settings(.provisional), false), (settings(.authorized, .enabled, .none), false),
      (settings(.authorized, .disabled), false),
    ]
    for (banners, quiets) in cases {
      let canPost = AgentBannerEnvironment.canPostWaitingBanners(isWaitingAlertsOn: true, banners: banners)
      let environment = try childEnvironment(.claudePersonal, canPost: canPost, base: base)
      XCTAssertEqual(environment["COMMANDOS_AGENT_SESSION"], quiets ? "1" : nil, "\(banners)")
      XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], quiets ? "stop:desktop-notify" : nil, "\(banners)")
    }
  }

  // MARK: Agents

  func testAnAgentLaunchedWhileCommandOSCanPostIsMarkedAndHasTheECCStopBannerOff() throws {
    for subscription in [Subscription.claudePersonal, .claudeWork, .codexPersonal, .codexWork] {
      let environment = try childEnvironment(subscription, canPost: true, base: plainBase)
      XCTAssertEqual(environment["COMMANDOS_AGENT_SESSION"], "1", "\(subscription)")
      XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], "stop:desktop-notify", "\(subscription)")
      XCTAssertEqual(environment["PATH"], "/usr/bin", "\(subscription)")
    }
  }

  func testAnAgentLaunchedWhileCommandOSCannotPostGetsNeither() throws {
    for subscription in [Subscription.claudePersonal, .claudeWork, .codexPersonal, .codexWork] {
      let environment = try childEnvironment(subscription, canPost: false, base: plainBase)
      XCTAssertNil(environment["COMMANDOS_AGENT_SESSION"], "\(subscription)")
      XCTAssertNil(environment["ECC_DISABLED_HOOKS"], "\(subscription)")
    }
  }

  /// When CommandOS cannot post, the user's own ECC setting reaches the agent untouched.
  func testCannotPostLeavesTheUsersOwnDisabledHooksAlone() throws {
    let base = plainBase.merging(["ECC_DISABLED_HOOKS": "a,b"]) { current, _ in current }
    let environment = try childEnvironment(.claudePersonal, canPost: false, base: base)
    XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], "a,b")
  }

  /// CommandOS started from one of its own agent panes inherits the marker. Left in, it would silence
  /// the user's hook for an agent CommandOS does not alert for — no banner at all.
  func testCannotPostDropsAnInheritedMarker() throws {
    let base = plainBase.merging(["COMMANDOS_AGENT_SESSION": "1"]) { current, _ in current }
    for subscription in [Subscription.claudePersonal, .codexPersonal] {
      XCTAssertNil(
        try childEnvironment(subscription, canPost: false, base: base)["COMMANDOS_AGENT_SESSION"],
        "\(subscription)")
    }
  }

  func testExistingDisabledHookIdsAreKeptInOrderAndTheStopBannerIsAdded() throws {
    let base = plainBase.merging(["ECC_DISABLED_HOOKS": "a,b"]) { current, _ in current }
    let environment = try childEnvironment(.claudePersonal, canPost: true, base: base)
    XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], "a,b,stop:desktop-notify")
  }

  /// ECC trims and lowercases each id (`hook-flags.js` `normalizeId`), so these already turn it off.
  func testAStopBannerAlreadyDisabledLeavesTheListUnchanged() throws {
    for existing in ["stop:desktop-notify", "a,stop:desktop-notify,b", "a, Stop:Desktop-Notify "] {
      let base = plainBase.merging(["ECC_DISABLED_HOOKS": existing]) { current, _ in current }
      XCTAssertEqual(
        try childEnvironment(.claudePersonal, canPost: true, base: base)["ECC_DISABLED_HOOKS"], existing)
    }
  }

  func testAnEmptyOrBlankListBecomesJustTheStopBanner() throws {
    for existing in ["", "  "] {
      let base = plainBase.merging(["ECC_DISABLED_HOOKS": existing]) { current, _ in current }
      XCTAssertEqual(
        try childEnvironment(.claudePersonal, canPost: true, base: base)["ECC_DISABLED_HOOKS"],
        "stop:desktop-notify", "\(existing.debugDescription)")
    }
  }

  /// Relaunch resumes the conversation through the same resolver: it gets the same variables, from
  /// the setting and permission as they are at the relaunch. An Own-copy launch sets PWD as well.
  func testResumeAndOwnCopyLaunchesCarryTheSameVariables() throws {
    let launches: [(Subscription, AgentConversationLaunch, Bool)] = [
      (.claudePersonal, .resume(sessionID: "abc-123"), false),
      (.codexPersonal, .resume(sessionID: "01a0d3ee-8ee7-7000-8000-000000000012"), false),
      (.claudePersonal, .new(sessionID: sessionID), true),
      (.codexWork, .resume(sessionID: "01a0d3ee-8ee7-7000-8000-000000000012"), true),
    ]
    for (subscription, conversation, isOwnCopy) in launches {
      let on = try childEnvironment(
        subscription, canPost: true, base: plainBase, conversation: conversation, setsWorkingDirectory: isOwnCopy)
      XCTAssertEqual(on["COMMANDOS_AGENT_SESSION"], "1", "\(subscription) \(conversation)")
      XCTAssertEqual(on["ECC_DISABLED_HOOKS"], "stop:desktop-notify", "\(subscription) \(conversation)")
      XCTAssertEqual(on["PWD"], isOwnCopy ? "/private/tmp/repo" : nil)
      let off = try childEnvironment(
        subscription, canPost: false, base: plainBase, conversation: conversation, setsWorkingDirectory: isOwnCopy)
      XCTAssertNil(off["COMMANDOS_AGENT_SESSION"], "\(subscription) \(conversation)")
      XCTAssertNil(off["ECC_DISABLED_HOOKS"], "\(subscription) \(conversation)")
    }
  }

  /// Relaunch and Own copy on the default folder too: the same variables, and no CLAUDE_CONFIG_DIR —
  /// not even an inherited one. The base has no marker, so a marker in the agent's environment can only
  /// come from this launch.
  func testClaudeOnItsDefaultFolderCarriesTheSameVariables() throws {
    let base = plainBase.merging(["CLAUDE_CONFIG_DIR": "/private/tmp/elsewhere"]) { current, _ in current }
    let launches: [(AgentConversationLaunch, Bool)] = [
      (.new(sessionID: sessionID), false), (.resume(sessionID: "abc-123"), false), (.new(sessionID: sessionID), true),
    ]
    for (conversation, isOwnCopy) in launches {
      for canPost in [true, false] {
        let environment = try childEnvironment(
          .claudePersonal, canPost: canPost, base: base, conversation: conversation,
          setsWorkingDirectory: isOwnCopy, toolchain: defaultHomeToolchain)
        let label = "\(conversation) ownCopy=\(isOwnCopy) canPost=\(canPost)"
        XCTAssertEqual(environment["COMMANDOS_AGENT_SESSION"], canPost ? "1" : nil, label)
        XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], canPost ? "stop:desktop-notify" : nil, label)
        XCTAssertNil(environment["CLAUDE_CONFIG_DIR"], label)
        XCTAssertEqual(environment["PWD"], isOwnCopy ? "/private/tmp/repo" : nil, label)
      }
    }
  }

  /// On the default folder, an agent CommandOS cannot alert for drops an inherited marker and the Stop
  /// banner id it brought.
  func testClaudeOnItsDefaultFolderDropsWhatAnInheritedMarkerBrought() throws {
    let base = plainBase.merging([
      "COMMANDOS_AGENT_SESSION": "1", "ECC_DISABLED_HOOKS": "a,stop:desktop-notify",
      "CLAUDE_CONFIG_DIR": "/private/tmp/elsewhere",
    ]) { current, _ in current }
    let environment = try childEnvironment(
      .claudePersonal, canPost: false, base: base, toolchain: defaultHomeToolchain)
    XCTAssertNil(environment["COMMANDOS_AGENT_SESSION"])
    XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], "a")
    XCTAssertNil(environment["CLAUDE_CONFIG_DIR"])
  }

  // MARK: What CommandOS itself left in its own environment

  /// CommandOS started from one of its own agent panes inherits the marker AND the Stop banner id it
  /// added. Dropping only the marker would leave Claude's Stop banner off for an agent CommandOS does
  /// not alert for.
  func testCannotPostDropsTheStopBannerIdAnInheritedMarkerBroughtAlong() throws {
    let cases: [(String, String?)] = [
      ("a,stop:desktop-notify,b", "a,b"), (" Stop:Desktop-Notify ,a", "a"), ("stop:desktop-notify", nil),
      ("a,b", "a,b"),
    ]
    for (inherited, expected) in cases {
      let base = plainBase.merging(["COMMANDOS_AGENT_SESSION": "1", "ECC_DISABLED_HOOKS": inherited]) { current, _ in
        current
      }
      for subscription in [Subscription.claudePersonal, .codexPersonal] {
        let environment = try childEnvironment(subscription, canPost: false, base: base)
        XCTAssertNil(environment["COMMANDOS_AGENT_SESSION"], "\(subscription) \(inherited)")
        XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], expected, "\(subscription) \(inherited)")
      }
    }
  }

  /// Without an inherited marker the list is the user's own, Stop banner id included.
  func testWithoutAnInheritedMarkerTheUsersOwnStopBannerIdStays() throws {
    let base = plainBase.merging(["ECC_DISABLED_HOOKS": "a,stop:desktop-notify"]) { current, _ in current }
    XCTAssertEqual(
      try childEnvironment(.claudePersonal, canPost: false, base: base)["ECC_DISABLED_HOOKS"], "a,stop:desktop-notify")
    let shell = SessionLaunchRequest.shell(
      commandName: "zsh", projectDirectory: "/private/tmp/repo", baseEnvironment: base)
    XCTAssertEqual(
      try launcher(base: base).makeConfiguration(for: shell).environment["ECC_DISABLED_HOOKS"], "a,stop:desktop-notify")
  }

  // MARK: Shells

  /// A `claude` typed in a shell pane is not watched by CommandOS, so its own banners must stay:
  /// CommandOS adds neither variable, drops an inherited marker and the Stop banner id it brought, and
  /// keeps the user's own ECC setting as it is.
  func testAShellPaneGetsNeither() throws {
    let request = SessionLaunchRequest.shell(
      commandName: "zsh", projectDirectory: "/private/tmp/repo", baseEnvironment: plainBase)
    XCTAssertEqual(request.environmentOverrides, [:])
    XCTAssertEqual(request.commandName, "zsh")
    XCTAssertEqual(request.projectDirectory, "/private/tmp/repo")
    let plain = try launcher(base: plainBase).makeConfiguration(for: request).environment
    XCTAssertNil(plain["COMMANDOS_AGENT_SESSION"])
    XCTAssertNil(plain["ECC_DISABLED_HOOKS"])

    for (inherited, expected) in [("a,b", "a,b"), ("a,stop:desktop-notify", "a"), ("stop:desktop-notify", nil)] {
      let base = plainBase.merging(["COMMANDOS_AGENT_SESSION": "1", "ECC_DISABLED_HOOKS": inherited]) { current, _ in
        current
      }
      let shell = SessionLaunchRequest.shell(
        commandName: "zsh", projectDirectory: "/private/tmp/repo", baseEnvironment: base)
      let environment = try launcher(base: base).makeConfiguration(for: shell).environment
      XCTAssertNil(environment["COMMANDOS_AGENT_SESSION"], inherited)
      XCTAssertEqual(environment["ECC_DISABLED_HOOKS"], expected, inherited)
    }
  }

  // MARK: Playbook run tag (PP3 review L2)

  /// ⟲ No pane ever carries a playbook run's tag, even when the app inherited one: the launch sweep
  /// after a crash kills every process with a run's tag, so an agent or shell with it would die with
  /// that run. New, resumed and Own-copy agents of both providers, and shell panes.
  func testNoPaneCarriesAnInheritedPlaybookRunTag() throws {
    let tagged = plainBase.merging([AgentLaunchResolver.auditRunTagVariable: UUID().uuidString]) { base, _ in base }
    let launches: [(Subscription, AgentConversationLaunch?, Bool)] = [
      (.claudePersonal, nil, false), (.claudePersonal, .resume(sessionID: "abc-123"), false),
      (.codexPersonal, nil, true), (.codexWork, .resume(sessionID: "01a0d3ee-8ee7-7000-8000-000000000012"), true),
    ]
    for (subscription, conversation, isOwnCopy) in launches {
      for canPost in [true, false] {
        let environment = try childEnvironment(
          subscription, canPost: canPost, base: tagged, conversation: conversation, setsWorkingDirectory: isOwnCopy)
        XCTAssertNil(environment["COMMANDOS_AUDIT_RUN"], "\(subscription) \(String(describing: conversation))")
        XCTAssertEqual(environment["PATH"], "/usr/bin", "the rest of the base stays")
      }
    }
    let shell = SessionLaunchRequest.shell(commandName: "zsh", projectDirectory: "/private/tmp/repo", baseEnvironment: tagged)
    XCTAssertNil(try launcher(base: tagged).makeConfiguration(for: shell).environment["COMMANDOS_AUDIT_RUN"], "shell")
    XCTAssertEqual(AgentLaunchResolver.auditRunTagVariable, "COMMANDOS_AUDIT_RUN")
  }

  /// ⟲ A shell pane drops exactly the variables that name ANOTHER live session (a pane started from an
  /// agent's shell inherits them; a plain `claude` there wrote no transcript — "inherited
  /// CLAUDE_CODE_CHILD_SESSION marker"), and keeps the user's own configuration. An agent pane still
  /// drops every `CLAUDE_CODE_*`.
  func testAShellDropsAnotherSessionsIdentityAndKeepsTheUsersConfiguration() throws {
    let identity = [
      "CLAUDE_CODE_CHILD_SESSION": "1", "CLAUDE_CODE_MESSAGING_SOCKET": "/private/tmp/parent.sock",
      "CLAUDE_CODE_MESSAGING_TOKEN": "parent-token", "CLAUDE_CODE_SESSION_ID": "parent-session",
      "CODEX_COMPANION_SESSION_ID": "parent-codex", "CLAUDECODE": "1",
      "CLAUDE_PID": "4242", "CLAUDE_EFFORT": "high", "CLAUDE_CODE_SSE_PORT": "5555", "CLAUDE_PLUGIN_DATA": "/private/tmp/plugin",
      "CODEX_THREAD_ID": "thread-1", AutomationLaunchArguments.agentIDVariable: "agent-1",
      AutomationLaunchArguments.generationVariable: "2", "CODEX_COMPANION_TRANSCRIPT_PATH": "/private/tmp/parent.jsonl",
    ]
    let configuration = [
      "CLAUDE_CONFIG_DIR": "/private/tmp/claude-cfg", "ANTHROPIC_BASE_URL": "https://proxy.example",
      "HTTPS_PROXY": "http://proxy.example:3128", "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1",
      "CODEX_HOME": "/private/tmp/codex-home", "CLAUDE_CODE_SESSION_ATTENDED": "1", "GIT_ASKPASS": "/private/tmp/askpass", "VSCODE_GIT_IPC_HANDLE": "/private/tmp/vscode.sock",
    ]
    let base = plainBase.merging(identity) { base, _ in base }.merging(configuration) { base, _ in base }
    let shell = SessionLaunchRequest.shell(commandName: "zsh", projectDirectory: "/private/tmp/repo", baseEnvironment: base)
    let shellEnvironment = try launcher(base: base).makeConfiguration(for: shell).environment
    for name in identity.keys { XCTAssertNil(shellEnvironment[name], "a shell keeps \(name)") }
    for (name, value) in configuration { XCTAssertEqual(shellEnvironment[name], value, "a shell lost \(name)") }
    XCTAssertEqual(shellEnvironment["PATH"], "/usr/bin")
    let agent = try childEnvironment(.claudePersonal, canPost: false, base: base)
    for name in identity.keys { XCTAssertNil(agent[name], "an agent keeps \(name)") }
    XCTAssertNil(agent["CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS"])
    XCTAssertEqual(agent["HTTPS_PROXY"], "http://proxy.example:3128")
  }
}
