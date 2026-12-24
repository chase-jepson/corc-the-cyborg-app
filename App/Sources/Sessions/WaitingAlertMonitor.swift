import AppKit
import Foundation
import OrchestrationCore
import SessionPaneCore
import SettingsCore
import UserNotifications

/// Posts a macOS notification when an agent goes quiet and is probably waiting on you. Which panes
/// alert, and when, is decided by the pure, tested `WaitingAlertPolicy` (one per Working → Waiting
/// transition, only for a pane you cannot see — Corc in the background, the pane in a project the
/// window does not show, or hidden behind a maximized pane or Single mode — at most one per pane per
/// cooldown); this type only polls, posts, and removes. No sound. Agents only — a shell sitting at its
/// prompt is not waiting on you. Started once at app launch (`AppModel`), so agents launched from any
/// surface are watched.
/// Settings ▸ "Notify when an agent is waiting" turns the alerts off and on (A8); polling goes on
/// while they are off, so the policy keeps each pane's phase. The launcher is told whether these banners
/// can appear on screen (alerts on and macOS shows them): agents launched while they can quiet Claude's
/// own banners (`AgentLauncher.canPostWaitingBanners`).
/// The "automation turn" check (core-three PF11, corc4's ruling on review-i1a MED-7): only the END of a
/// turn Corc started for a rotation raises no alert, once (`WaitingAlertPolicy`'s quiet turn ends).
/// The pane is never counted as seen: a permission or elicitation wait alerts, and an alert from before
/// the rotation turn stays. Message turns alert as before.
@MainActor
final class WaitingAlertMonitor {
  /// Same cadence as the grid headers.
  private static let pollInterval: TimeInterval = 1

  private let agentLauncher: AgentLauncher
  private let settings: SettingsStore
  /// The project the workspace window shows (`AppModel.selection`).
  private let shownProjectID: () -> String?
  /// Who started each agent pane's latest turn (`AgentAutomationHub.turnOrigins`); nil in a snapshot run.
  private let automationTurns: AutomationTurnOrigins?
  /// The Sessions grid on screen, which says which panes it draws. Weak: it goes with its view.
  private weak var shownGrid: SessionGridModel?
  /// When `shownGrid` last refreshed (`PaneClock`): a grid that stopped refreshing sees nothing.
  private var gridShownAtNanos: UInt64 = 0
  /// Read by Corc's asks for the panes alerted now (`WaitingAlertPolicy.alertedPanes`, step 6 U2).
  private(set) var policy = WaitingAlertPolicy()
  private var timer: Timer?
  /// Told when the alerted panes change (an alert, a clear, a focus): Corc's asks take a new snapshot (step 6 U2).
  var onAlertsChanged: (() -> Void)?
  /// The menu bar icon's panes, refreshed by each poll from the statuses it already computes (#85).
  var menuBarPanes: MenuBarPaneList?

  init(
    agentLauncher: AgentLauncher, settings: SettingsStore, shownProjectID: @escaping () -> String?,
    automationTurns: AutomationTurnOrigins? = nil
  ) {
    self.agentLauncher = agentLauncher
    self.settings = settings
    self.shownProjectID = shownProjectID
    self.automationTurns = automationTurns
    policy.isEnabled = settings.waitingAlertsEnabled
    syncBannerQuieting()
  }

  /// Checks notification permission up front — asking on the first post lost that notification — and
  /// says so in Sessions when it is off (`NotificationPermission`); with waiting alerts off it neither
  /// asks nor says so. Then starts polling.
  func start() {
    guard timer == nil else { return }
    NotificationPermission.shared.onSettingsChecked = { [weak self] in self?.syncBannerQuieting() }
    NotificationPermission.shared.start(waitingAlertsEnabled: policy.isEnabled)
    settings.onChange(of: [.waitingAlerts]) { [weak self] change in
      self?.waitingAlertsChanged(mayAsk: !change.isReset)
    }
    timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.poll() }
    }
  }

  /// Polls at once, so turning the alerts off removes every delivered waiting notification now (the
  /// policy reports them all cleared) rather than on the next tick. A reset that turns them back on
  /// does not ask for permission (`mayAsk`, N6).
  private func waitingAlertsChanged(mayAsk: Bool) {
    policy.isEnabled = settings.waitingAlertsEnabled
    NotificationPermission.shared.setWaitingAlertsEnabled(policy.isEnabled, mayAsk: mayAsk)
    poll()
    if !policy.isEnabled { removeEveryDeliveredWaitingAlert() }
  }

  /// Every waiting notification in Notification Center — also those delivered before a relaunch,
  /// which the policy never saw (F4). Usage alerts and agent notices stay.
  private func removeEveryDeliveredWaitingAlert() {
    AppNotificationCenter.current.getDeliveredNotifications { delivered in
      let ids = delivered.map(\.request.identifier).filter(WaitingAlertPolicy.isWaitingAlert(identifier:))
      guard !ids.isEmpty else { return }
      AppNotificationCenter.current.removeDeliveredNotifications(withIdentifiers: ids)
    }
  }

  /// The grid `grid` is on screen (it says so on each refresh): its drawn panes count as seen.
  func gridShown(_ grid: SessionGridModel) {
    shownGrid = grid
    gridShownAtNanos = PaneClock.nowNanos()
  }

  /// Chase focused pane `id` in a grid: its "waiting on you" notification has done its job.
  func paneFocused(_ id: UUID) {
    guard policy.acknowledge(id) else { return }
    removeNotifications(for: [id])
    onAlertsChanged?()
  }

  /// The workspace window, found through the grid on screen; nil when it is closed or its grid draws no pane. Hand
  /// Off's confirm shows on it (`FailoverConfirm`, step 6 U2).
  var workspaceWindow: NSWindow? { shownGrid?.window }

  /// The grid on screen, when it shows `projectID`: Corc's bubble opens a pane's sheet there (step 6 U2).
  func shownGrid(of projectID: String) -> SessionGridModel? {
    shownGrid.flatMap { $0.project.id == projectID ? $0 : nil }
  }

  /// Tells the launcher whether this monitor's banners can appear on screen. Runs after every
  /// permission check (macOS's settings are re-read each time Corc comes to the front) and on
  /// every poll.
  private func syncBannerQuieting() {
    agentLauncher.canPostWaitingBanners = AgentBannerEnvironment.canPostWaitingBanners(
      isWaitingAlertsOn: policy.isEnabled, banners: NotificationPermission.shared.bannerSettings)
  }

  private func poll() {
    syncBannerQuieting()
    let now = PaneClock.nowNanos()
    let panes = agentLauncher.allPanes
    let statuses = Dictionary(
      uniqueKeysWithValues: panes.map {
        ($0.id, PaneStatusClassifier.classify($0.activity.snapshot(), kind: $0.metadata.kind, nowNanos: now))
      })
    menuBarPanes?.update(
      panes.map {
        MenuBarPane(
          id: $0.id, title: $0.metadata.label, kind: $0.metadata.kind,
          isWaiting: statuses[$0.id].map { if case .waiting = $0 { true } else { false } } ?? false)
      })
    let visible = panesOnScreen(panes: panes, nowNanos: now).visible
    let update = policy.update(
      statuses: statuses, visiblePanes: visible, quietTurnEnds: automationTurns?.quietTurnEnds ?? [], nowNanos: now)
    for id in update.quietedTurnEnds {
      automationTurns?.turnEndQuieted(pane: id)
    }
    if !update.cleared.isEmpty {
      removeNotifications(for: update.cleared)
    }
    let byID = Dictionary(uniqueKeysWithValues: panes.map { ($0.id, $0) })
    for id in update.alerts {
      guard let pane = byID[id] else { continue }
      post(for: pane)
    }
    if !update.alerts.isEmpty || !update.cleared.isEmpty { onAlertsChanged?() }
  }

  /// The panes Chase can see now (`PanesOnScreen`): these alerts and the rotation's notices go by the same answer
  /// (Q118).
  func panesOnScreen() -> PanesOnScreen {
    panesOnScreen(panes: agentLauncher.allPanes, nowNanos: PaneClock.nowNanos())
  }

  /// The shown project's panes the on-screen grid draws, while its report is fresh, the workspace window is on
  /// screen and Corc is in front.
  private func panesOnScreen(panes: [SessionPane], nowNanos: UInt64) -> PanesOnScreen {
    let grid = shownGrid
    return PanesOnScreen.now(
      projectIDs: Dictionary(uniqueKeysWithValues: panes.map { ($0.id, $0.metadata.projectID) }),
      shownProjectID: shownProjectID(),
      report: grid.map {
        GridReport(drawn: DrawnPanes(layout: $0.layout, isScrolling: $0.isScrolling), atNanos: gridShownAtNanos)
      },
      isWindowOnScreen: grid?.window.map(Self.isOnScreen) ?? false, appIsFrontmost: NSApp.isActive, nowNanos: nowNanos)
  }

  /// Not closed, not minimized, and at least partly uncovered.
  private static func isOnScreen(_ window: NSWindow) -> Bool {
    window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
  }

  private func post(for pane: SessionPane) {
    let content = UNMutableNotificationContent()
    content.title = WaitingAlertText.title(for: pane.metadata)
    content.body = WaitingAlertText.body(for: pane.metadata)
    content.sound = nil
    content.categoryIdentifier = WaitingAlertPolicy.categoryIdentifier
    let request = UNNotificationRequest(
      identifier: WaitingAlertPolicy.notificationIdentifier(for: pane.id), content: content, trigger: nil)
    AppNotificationCenter.current.add(request) { error in
      if let error { NSLog("Corc: couldn't post waiting notification: \(error)") }
    }
  }

  private func removeNotifications(for ids: [UUID]) {
    AppNotificationCenter.current.removeDeliveredNotifications(
      withIdentifiers: ids.map(WaitingAlertPolicy.notificationIdentifier(for:)))
  }
}
