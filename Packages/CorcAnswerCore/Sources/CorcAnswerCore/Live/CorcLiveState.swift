import Foundation
import SessionAllocation

/// One account Corc may ask, with its readiness and its own limit reading (plan §4.5, SHOULD-4). Each
/// field is named after the value the App fills it from (README, "Field map").
public struct CorcAccount: Sendable, Equatable {
  /// `AgentAccount.subscription`.
  public let subscription: Subscription
  /// `AgentAccount.executablePath`: the provider's binary.
  public let executablePath: String
  /// `AgentAccount.configHome`: the account's `CLAUDE_CONFIG_DIR` / `CODEX_HOME` folder.
  public let configHome: String
  /// `ReadinessBoard.accounts[subscription]`.
  public let readiness: AccountReadiness
  /// The account's own usage reading against its plan windows.
  public let limit: CorcLimitReading

  public init(
    subscription: Subscription, executablePath: String, configHome: String, readiness: AccountReadiness,
    limit: CorcLimitReading
  ) {
    self.subscription = subscription
    self.executablePath = executablePath
    self.configHome = configHome
    self.readiness = readiness
    self.limit = limit
  }

  public var provider: Provider { subscription.provider }
}

/// Whether one account's own exact reading shows it at 100 % of a plan window it has.
public enum CorcLimitReading: Sendable, Equatable {
  case atLimit
  case belowLimit
  /// Usage off, no exact reading, or no number: never treated as at the limit.
  case unknown
}

/// Where Corc may work, and what it must stay out of (item 6). Paths only for the work-folder check and
/// the environment: none of them goes into Corc's own prompt text.
public struct CorcPlaces: Sendable, Equatable {
  /// `CommandOSDataFolder.url`: the work folder is `<data folder>/corc/work`.
  public let dataFolder: URL
  /// The user's home folder (HOME): never the work folder.
  public let homeFolder: URL
  /// The root of every open project: the work folder is never inside one, nor one inside it.
  public let openProjectFolders: [URL]
  /// `AgentToolchain.claudeDefaultConfigDir`: an account whose home is this folder gets no
  /// `CLAUDE_CONFIG_DIR` (it would read as signed out).
  public let defaultClaudeConfigHome: String?
  /// `ProcessLaunchEnvironment.baseEnvironment`: stripped as an audit's is before a call.
  public let baseEnvironment: [String: String]

  public init(
    dataFolder: URL, homeFolder: URL, openProjectFolders: [URL], defaultClaudeConfigHome: String?,
    baseEnvironment: [String: String]
  ) {
    self.dataFolder = dataFolder
    self.homeFolder = homeFolder
    self.openProjectFolders = openProjectFolders
    self.defaultClaudeConfigHome = defaultClaudeConfigHome
    self.baseEnvironment = baseEnvironment
  }
}

/// The live state Corc's summary is made of: COUNTS and states only (item 9). No field holds text, a
/// path, an id or a name, so none can reach the prompt; a pane is its place in the grid ("pane 2"),
/// and the App puts its own name back only into the shown answer (`CorcPaneNames`).
public struct CorcCounts: Sendable, Equatable {
  /// Every agent pane, in the grid's order: position 1 is "pane 1".
  public let panes: [CorcPaneCount]
  /// The open asks of Corc's bubble, by kind.
  public let openAsks: [CorcAskCount]
  /// Each account's plan windows.
  public let usage: [CorcAccountUsage]
  /// `ReadinessBoard.providers`.
  public let readiness: ProviderReadiness
  public let settings: CorcSettingsState

  public init(
    panes: [CorcPaneCount], openAsks: [CorcAskCount], usage: [CorcAccountUsage], readiness: ProviderReadiness,
    settings: CorcSettingsState
  ) {
    self.panes = panes
    self.openAsks = openAsks
    self.usage = usage
    self.readiness = readiness
    self.settings = settings
  }
}

/// One agent pane's state.
public struct CorcPaneCount: Sendable, Equatable {
  public let activity: CorcPaneActivity
  /// Its account is at a usage limit (a limit banner shows).
  public let isAtLimit: Bool
  /// Its context is near full (a rotation is pending or due).
  public let isNearFull: Bool

  public init(activity: CorcPaneActivity, isAtLimit: Bool, isNearFull: Bool) {
    self.activity = activity
    self.isAtLimit = isAtLimit
    self.isNearFull = isNearFull
  }
}

/// What the pane's status color says.
public enum CorcPaneActivity: Sendable, Equatable, CaseIterable {
  case working
  case waiting
  case idle
  case ended
}

/// How many asks of one kind are open.
public struct CorcAskCount: Sendable, Equatable {
  public let kind: CorcAskKindCounted
  public let count: Int

  public init(kind: CorcAskKindCounted, count: Int) {
    self.kind = kind
    self.count = count
  }
}

/// The asks feed's kinds (CorcAsksCore's `CorcAskKind`, case for case).
public enum CorcAskKindCounted: Sendable, Equatable, CaseIterable {
  case limit
  case contextFull
  case rotation
  case changedContract
  case messages
  case waiting
  case playbooks
  case fileConflict
  case notificationsOff
}

/// One account's plan windows as whole percents used; nil: no exact reading.
public struct CorcAccountUsage: Sendable, Equatable {
  public let subscription: Subscription
  public let fiveHourPercent: Int?
  public let weeklyPercent: Int?

  public init(subscription: Subscription, fiveHourPercent: Int?, weeklyPercent: Int?) {
    self.subscription = subscription
    self.fiveHourPercent = fiveHourPercent
    self.weeklyPercent = weeklyPercent
  }
}

/// The main settings, as states.
public struct CorcSettingsState: Sendable, Equatable {
  public let rotation: CorcRotationSetting
  public let limitPolicy: CorcLimitPolicySetting
  public let isMessagesOn: Bool
  public let isWaitingAlertsOn: Bool
  public let isUsageOn: Bool

  public init(
    rotation: CorcRotationSetting, limitPolicy: CorcLimitPolicySetting, isMessagesOn: Bool, isWaitingAlertsOn: Bool,
    isUsageOn: Bool
  ) {
    self.rotation = rotation
    self.limitPolicy = limitPolicy
    self.isMessagesOn = isMessagesOn
    self.isWaitingAlertsOn = isWaitingAlertsOn
    self.isUsageOn = isUsageOn
  }
}

/// SettingsCore's `RotationMode`, case for case.
public enum CorcRotationSetting: Sendable, Equatable, CaseIterable {
  case automatic
  case ask
  case off
}

/// SettingsCore's `LimitPolicySetting`, case for case.
public enum CorcLimitPolicySetting: Sendable, Equatable, CaseIterable {
  case waitAndResume
  case keepWorking
  case ask
}
