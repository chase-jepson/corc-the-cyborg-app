import CommandOSShell
import CorcAnswerCore
import CorcAsksCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SettingsCore
import UsageCore

/// The live state of one question, filled from the app's services by CorcAnswerCore's field map (its README). Read
/// FRESH for each question. `CorcCounts` holds no text by design: a pane is its place in the grid, and the only
/// place a pane's label is read is `paneNames`, which goes into the SHOWN answer and never into a prompt.
@MainActor
struct CorcAnswerInputs {
  let dependencies: CorcDependencies
  let openAsks: any CorcOpenAsksReading

  func read() async -> CorcAskInputs {
    let panes = numberedPanes()
    return CorcAskInputs(
      accounts: accounts(), counts: counts(panes: panes), places: await places(),
      paneNames: paneNames(panes))
  }

  /// Every agent pane in Corc's numbering (`CorcPaneOrder`): the listed projects in order, each project's panes in
  /// launch order, then any other pane. "pane 1" is the first of this list in the counts and in the name map.
  func numberedPanes() -> [SessionPane] {
    let launcher = dependencies.agentLauncher
    let all = launcher.allPanes
    let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let groups = dependencies.projects().map { launcher.panes(projectID: $0.id).map(\.id) }
    return CorcPaneOrder.ordered(all: all.map(\.id), groups: groups).compactMap { byID[$0] }
  }

  // MARK: Accounts

  /// One per toolchain account, personal first, with its readiness and its own limit reading.
  func accounts() -> [CorcAccount] {
    let usage = dependencies.usage
    let board = ProviderReadinessSource(usage: usage).board
    let quotas = usage.quotaFacts.mapValues(\.launchQuota)
    let advisor = LaunchAdvisor()
    return AgentToolchainConfiguration.current.accounts.map { account in
      let reading = advisor.limitReading(of: quotas[account.subscription], isUsageOn: usage.isEnabled)
      return CorcAccount(
        subscription: account.subscription, executablePath: account.executablePath,
        configHome: account.configHome, readiness: board.accounts[account.subscription] ?? .unknown,
        limit: CorcCountMappings.limit(reading))
    }
  }

  // MARK: Places

  func places() async -> CorcPlaces {
    CorcPlaces(
      dataFolder: CommandOSDataFolder.url, homeFolder: FileManager.default.homeDirectoryForCurrentUser,
      openProjectFolders: dependencies.projects().map(\.url),
      defaultClaudeConfigHome: AgentToolchainConfiguration.current.claudeDefaultConfigDir,
      baseEnvironment: await dependencies.launchEnvironment.resolution().environment)
  }

  // MARK: Counts

  func counts(panes: [SessionPane]) -> CorcCounts {
    let usage = dependencies.usage
    let board = ProviderReadinessSource(usage: usage).board
    return CorcCounts(
      panes: paneCounts(panes), openAsks: askCounts(), usage: usageCounts(), readiness: board.providers,
      settings: settingsState())
  }

  private func paneCounts(_ panes: [SessionPane]) -> [CorcPaneCount] {
    let nowNanos = PaneClock.nowNanos()
    let now = Date()
    let automation = dependencies.automation?.hub.board
    return panes.map { pane in
      let status = PaneStatusClassifier.classify(
        pane.activity.snapshot(), kind: pane.metadata.kind, nowNanos: nowNanos)
      let kinds = (automation?.entries(for: pane.id, at: now) ?? []).map(\.banner.detail.kind)
      return CorcPaneCount(
        activity: CorcCountMappings.activity(status), isAtLimit: kinds.contains(where: \.isAtUsageLimit),
        isNearFull: kinds.contains(where: \.isContextNearFull))
    }
  }

  private func askCounts() -> [CorcAskCount] {
    let kinds = openAsks.openAskKinds()
    return CorcAskKindCounted.allCases.compactMap { counted in
      let count = kinds.filter { CorcCountMappings.counted($0) == counted }.count
      return count > 0 ? CorcAskCount(kind: counted, count: count) : nil
    }
  }

  /// Whole percents for each account with an exact reading; a window the plan does not have is nil.
  private func usageCounts() -> [CorcAccountUsage] {
    let quotas = dependencies.usage.quotaFacts
    return AgentToolchainConfiguration.current.accounts.compactMap { account in
      guard let quota = quotas[account.subscription], quota.facts.freshness == .exact else { return nil }
      return CorcAccountUsage(
        subscription: account.subscription,
        fiveHourPercent: quota.hasFiveHourWindow ? CorcUsagePercent.whole(quota.facts.fiveHourFraction) : nil,
        weeklyPercent: quota.hasWeeklyWindow ? CorcUsagePercent.whole(quota.facts.weeklyFraction) : nil)
    }
  }

  private func settingsState() -> CorcSettingsState {
    let automation = dependencies.settings.automation
    return CorcSettingsState(
      rotation: CorcCountMappings.rotation(automation.rotation),
      limitPolicy: CorcCountMappings.limitPolicy(automation.limitPolicy),
      isMessagesOn: automation.messagesEnabled, isWaitingAlertsOn: dependencies.settings.waitingAlertsEnabled,
      isUsageOn: dependencies.usage.isEnabled)
  }

  // MARK: Local names

  /// Grid position to the pane's own label, for the shown answer only (the prompt says "pane 2").
  func paneNames(_ panes: [SessionPane]) -> [Int: String] {
    Dictionary(uniqueKeysWithValues: panes.enumerated().map { ($0.offset + 1, $0.element.metadata.label) })
  }
}
