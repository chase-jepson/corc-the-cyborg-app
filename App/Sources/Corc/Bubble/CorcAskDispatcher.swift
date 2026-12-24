import AppKit
import CommandOSShell
import CorcAsksCore
import Foundation
import OrchestrationCore
import SwiftUI

/// What a cell's banner click can do in its own grid: open the pane's sheet, focus the pane.
@MainActor
struct CorcCellActions {
  let openSheet: @MainActor (PaneAutomationSheetKind) -> Void
  let focus: @MainActor () -> Void
}

/// The ONE banner dispatcher of the cell and the bubble (plan §4.4; step 6 U2 #2, moved out of `SessionGridView`).
/// Every click takes a fold and a FRESH snapshot, goes through `AskAnswer.perform` with the run's book
/// (`AskDispatch.plan`), and runs the plan's steps here. The choices are CorcAsksCore's, tested there; this file only
/// carries them out.
extension CorcAsksService {
  // MARK: Clicks

  /// A button of Corc's bubble.
  func bubbleClicked(_ id: CorcAskID, _ route: CorcAskRoute) {
    dispatch(.bubble(id, route), from: .bubble, cell: nil)
  }

  /// A button of the banner a cell drew (`SessionGridView`): its showing is the live slot's while the live banner is
  /// still the same ask (`AskClick.cell`).
  func cellClicked(_ action: AutomationBannerAction, on banner: PaneAutomationBanner, pane: UUID, cell: CorcCellActions) {
    let live = dependencies.automation?.hub.board.entries(for: pane, at: Date()) ?? []
    dispatch(.cell(action, drawn: banner, pane: pane, live: live), from: .cell, cell: cell)
  }

  /// "N more" and "Show less".
  func stackToggled(expanded: Bool) {
    bubble = expanded ? bubble.expanded() : bubble.collapsed()
    contentMaybeChanged()
  }

  private func dispatch(_ click: AskClick, from surface: AskSurface, cell: CorcCellActions?) {
    refresh()
    // The app's own record of the main window's sheets (`MainWindowSheets`), as the Messages request and the playbook
    // routes read it: true also for a project whose grid draws no pane (review-u2 R2-SHOULD-1).
    let isSheetUp = AppDelegate.appModel?.mainWindowSheets.isSheetUp ?? false
    let plan = AskDispatch.plan(
      click, from: surface, live: snapshot(), book: book, isWorkspaceSheetUp: isSheetUp, isConfirmUp: FailoverConfirm.isUp
    ) { [self] action, pane in refusal(action, pane: pane) }
    book = plan.book
    if surface == .bubble { say(plan.note) }
    for step in plan.steps { run(step, from: surface, cell: cell) }
    if plan.cuesAnswered { play(.askAnswered) }
    refresh()
  }

  /// The seam's reason an action can't run now, as the cell greys its button (`PaneAutomationPresenter`); nil when it
  /// runs. Not Now, Rotate Anyway, Cancel and Try Again have no seam action: never refused here.
  private func refusal(_ action: AutomationBannerAction, pane: UUID) -> String? {
    guard let automation = dependencies.automation, let seam = PaneAutomationPresenter.seamAction(for: action) else {
      return nil
    }
    if case .unavailable(let reason) = automation.availability(seam, pane: pane) { return reason }
    return nil
  }

  // MARK: Steps

  private func run(_ step: AskDispatchStep, from surface: AskSurface, cell: CorcCellActions?) {
    let presenter = PaneAutomationPresenter(automation: dependencies.automation)
    switch step {
    case .resignKey:
      panel.resignKeyFocus()
    case .showPane(let pane):
      if let cell { cell.focus() } else { showPane(pane) }
    case .showWorkspace:
      panel.showWorkspaceWindow()
    case .perform(let action, let pane):
      presenter.perform(action, pane: pane)
    case .performConfirmed(let action, let pane, let ask):
      let isReached = FailoverConfirm.reporting(to: { [weak self] isYes in
        self?.confirmAnswered(isYes, action: action, pane: pane, ask: ask)
      }) {
        presenter.perform(action, pane: pane)
      }
      if !isReached { book = book.released(ask) }
    case .openSheet(let kind, let pane):
      if let cell { cell.openSheet(kind) } else { openSheet(kind, pane: pane) }
    case .dismissBanner(let source, let pane):
      presenter.dismiss(source, pane: pane)
    case .open(_, let route):
      open(route)
    case .runService(let service, let message, let ask):
      runService(service, message: message, ask: ask)
    }
  }

  /// Hand Off's confirm answered, right before the move goes (`FailoverConfirm`): a no, or a yes the seam now refuses
  /// (its handler would run and publish nothing), releases the ask on the CURRENT book; a yes that runs plays the
  /// answered cue (`AskDispatch.confirmed`).
  private func confirmAnswered(_ isYes: Bool, action: AutomationBannerAction, pane: UUID, ask: CorcAskID) {
    let finish = AskDispatch.confirmed(
      isYes: isYes, refusal: isYes ? refusal(action, pane: pane) : nil, ask: ask, book: book)
    book = finish.book
    if let note = finish.note { say(note) }
    if finish.cuesAnswered { play(.askAnswered) }
    refresh()
  }

  /// Retry or Send Again: ONE call for one click. Send Again is Chase's action only: this is its one caller
  /// (`ResendOwnerOnlyTests`).
  private func runService(_ service: CorcAskService, message: UUID, ask: CorcAskID) {
    guard let messaging = dependencies.automation?.messaging else {
      return serviceFinished(.notRun("Messages aren't ready yet."), ask: ask)
    }
    switch service {
    case .messageRetry:
      messaging.retry(message: message) { [weak self] outcome in self?.serviceFinished(Self.outcome(outcome), ask: ask) }
    case .messageResend:
      messaging.resend(message: message) { [weak self] outcome in self?.serviceFinished(Self.outcome(outcome), ask: ask) }
    }
  }

  private func serviceFinished(_ outcome: AskServiceOutcome, ask: CorcAskID) {
    let finish = AskDispatch.finished(outcome, ask: ask, book: book)
    book = finish.book
    if let note = finish.note { say(note) }
    if let message = finish.showOnly { reachedAfterAll.insert(message) }
    if finish.cuesAnswered { play(.askAnswered) }
    refresh()
  }

  private static func outcome(_ outcome: MessageActionOutcome) -> AskServiceOutcome {
    switch outcome {
    case .ran: .ran
    case .notRun(let why): .notRun(why)
    case .reachedAfterAll(let why): .reachedAfterAll(why)
    }
  }

  // MARK: Places

  /// From the bubble: the workspace window back (deminiaturized or reopened), the pane's project selected, then the
  /// pane focused once its grid shows (U2 #3).
  private func showPane(_ id: UUID) {
    panel.showWorkspaceWindow()
    guard let pane = dependencies.agentLauncher.pane(id) else { return }
    selectProject(pane.metadata.projectID)
    dependencies.focusPane(id, pane.metadata.projectID)
  }

  /// Selects a listed project, or opens its folder when it left the recents.
  private func selectProject(_ projectID: ProjectContext.ID) {
    if dependencies.projects().contains(where: { $0.id == projectID }) {
      dependencies.selectProject(projectID)
    } else {
      dependencies.openProject(URL(fileURLWithPath: projectID, isDirectory: true))
    }
  }

  /// Show Handoff or Show Details from the bubble: the plan's `.showPane` step already brought the pane on screen
  /// (review-u2 LOW-7: once); the grid's sheet opens once that project's grid shows.
  private func openSheet(_ kind: PaneAutomationSheetKind, pane id: UUID) {
    guard let pane = dependencies.agentLauncher.pane(id) else { return }
    let notice = dependencies.automation.flatMap { RotationHistoryNotice.failure(in: $0.hub.board.banners(for: id)) }
    let (project, sheet) = (
      pane.metadata.projectID,
      PaneAutomationSheet(kind: kind, pane: id, agentName: pane.metadata.label, failureNotice: notice))
    whenProjectShows(project, orSay: .paneNotOpened) { [weak self] in
      self?.dependencies.waitingAlerts.shownGrid(of: project)?.automationSheet = sheet
    }
  }

  /// How long a sheet waits for its project's grid: 2 s, in tenths.
  private static let sheetWaitTries = 20

  private func open(_ route: CorcAskRoute) {
    switch route {
    case .openMessages(let message):
      showMessage(message)
    case .showFile(let tab):
      // The conflict belongs to the project's active tab, and activating a tab would clear it: select the project only.
      // A project the app does not list is never opened for it (review-u2 LOW-8).
      guard dependencies.projects().contains(where: { $0.id == tab.projectID }) else {
        return say(CorcBubbleWords.fileNotOpened.filled())
      }
      dependencies.selectProject(tab.projectID)
    case .openPlaybook(let key):
      reviewPlaybook(key)
    case .openPlaybooksBanner:
      // Through the menu bar's opener, which outlives every window (review-u2 LOW-4).
      PlaybookNotificationRoute.showWindow()
    case .openNotificationSettings:
      NotificationPermission.shared.openSettings()
    case .banner, .focusPane, .retryMessage, .resendMessage, .later, .dismiss:
      break
    }
  }

  /// Show on a message: the Agents sheet at its Messages tab, in the message's project (plan §4.4). The workspace window
  /// is already back (`.showWorkspace`); the project is selected, and the request goes once that project's grid shows,
  /// so the project switch never closes the sheet it opens.
  private func showMessage(_ id: UUID) {
    guard let messaging = dependencies.automation?.messaging,
      let project = messaging.ledgers.first(where: { $0.value.message(id) != nil })?.key
    else { return }
    let roots = messaging.projectKeys.filter { $0.value == project }.map(\.key).sorted()
    let listed = Set(dependencies.projects().map(\.id))
    guard let root = roots.first(where: listed.contains) ?? roots.first else { return }
    selectProject(root)
    whenProjectShows(root, orSay: .messagesNotOpened) {
      AgentsSheetRequests.shared.open(.messages, projectID: root, at: Date())
    }
  }

  /// ✓ Review on a playbook: the Playbooks window at its row, through the route a playbook notification takes
  /// (`PlaybookNotificationRoute.open(run:)`), with its newest run when it has one.
  private func reviewPlaybook(_ key: AskPlaybookKey) {
    guard let row = dependencies.playbooks?.library.projects.flatMap(\.playbooks).first(where: { row in
      row.key.repository == key.repository && row.key.projectSubpath == key.projectSubpath && row.key.id == key.id
    }) else { return }
    PlaybookNotificationRoute.open(run: row.lastRun?.run ?? PlaybookRunRef(playbook: row.key, runID: ""))
  }

  /// Runs `work` once the grid on screen shows `projectID` (a project switch draws it a moment later). After
  /// `sheetWaitTries` tenths of a second it gives up and says `giveUp` (review-u2 LOW-7, R2-N2).
  private func whenProjectShows(
    _ projectID: ProjectContext.ID, orSay giveUp: CorcBubbleWords, _ work: @escaping @MainActor () -> Void
  ) {
    Task { @MainActor [weak self] in
      for _ in 0..<Self.sheetWaitTries {
        if self?.dependencies.waitingAlerts.shownGrid(of: projectID) != nil { return work() }
        try? await Task.sleep(for: .milliseconds(100))
      }
      self?.say(giveUp.filled())
    }
  }
}
