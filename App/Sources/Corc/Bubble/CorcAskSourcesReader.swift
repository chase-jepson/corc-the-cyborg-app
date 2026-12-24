import AgentStateCore
import CommandOSShell
import CorcAsksCore
import Foundation
import OrchestrationCore
import SessionMessaging

/// One snapshot of the asks' sources from the live services (CorcAsksCore README, "Field map for U2"). Reads only;
/// keeps nothing. In a snapshot run (`isLive` false) every field is empty: nothing of Corc runs there.
@MainActor
struct CorcAskSourcesReader {
  let dependencies: CorcDependencies

  /// The sources at `now`. `reachedAfterAll`: the failed messages Send Again found in their pane's records this run —
  /// they offer only Show for the rest of the run (U2 binding note).
  func snapshot(now: Date, reachedAfterAll: Set<UUID>) -> AskSources {
    guard dependencies.isLive else { return AskSources(now: now) }
    let automation = dependencies.automation
    let alerted = dependencies.waitingAlerts.policy.alertedPanes
    let presenter = PaneAutomationPresenter(automation: automation, fake: nil)
    let panes = dependencies.agentLauncher.allPanes.map { pane in
      let entries = automation?.hub.board.entries(for: pane.id, at: now) ?? []
      return AskPane(
        id: pane.id, label: pane.metadata.label, entries: entries, hasWaitingAlert: alerted.contains(pane.id),
        handOffRefusal: entries.lazy.compactMap { presenter.handOffRefusal(on: $0.banner, pane: pane.id) }.first)
    }
    var sources = AskSources(
      now: now, timeText: LimitTimeText(), panes: panes,
      playbooksNeedingReview: playbooksNeedingReview(), playbookUnreadableState: dependencies.playbooks?.library.unreadableState,
      isNotificationsOffNoticeVisible: NotificationPermission.shared.isNoticeVisible, fileConflicts: fileConflicts())
    if let messaging = automation?.messaging {
      sources.failedMessages = failedMessages(messaging, reachedAfterAll: reachedAfterAll)
      sources.uncertainMessages = messaging.isDelivering ? uncertainMessages(messaging) : []
      sources.panes = sources.panes.map { held($0, messaging: messaging) }
    }
    return sources
  }

  // MARK: Messages

  /// The pane with the message Corc holds because it can't tell whether a Codex sub-agent ended, when that hold has stood a while.
  private func held(_ pane: AskPane, messaging: MessagingService) -> AskPane {
    guard messaging.isDelivering, let signals = dependencies.automation?.hub.signals, signals.mayTypeIntoCodex(pane: pane.id),
      signals.monitor(of: pane.id)?.isCodexSubAgentAskDue == true, let agent = signals.agent(of: pane.id)
    else { return pane }
    var next = pane
    next.messageHeldForSubAgent = messaging.firstQueuedMessage(to: agent.agentID)
    return next
  }

  /// Every failed or expired message of every open ledger, with whether its notice was posted this run and whether
  /// Send Again can go now. The up-front check (`resendRefusal`) reads only the ledger: no address book (its keys
  /// read the disk) is built for it.
  private func failedMessages(_ messaging: MessagingService, reachedAfterAll: Set<UUID>) -> [AskFailedMessage] {
    messaging.ledgers.flatMap { project, state -> [AskFailedMessage] in
      let closed = state.messages.filter { $0.state == .failed || $0.state == .expired }
      guard !closed.isEmpty else { return [] }
      let live = Set(messaging.liveAgents(of: project).map(\.ref.agentID))
      return closed.map { message in
        // Only a message that closed this run is an ask: the ledger is never compacted, so the others skip the check.
        let isThisRun = messaging.closedThisRun.contains(message.id)
        return AskFailedMessage(
          id: message.id, recipientName: message.message.recipientName, state: message.state == .failed ? .failed : .expired,
          closedThisRun: isThisRun,
          sendAgain: isThisRun
            ? sendAgain(message, in: state, live: live, isDelivering: messaging.isDelivering, reachedAfterAll: reachedAfterAll)
            : .unavailable)
      }
    }
  }

  private func sendAgain(
    _ message: LedgerMessage, in state: MessageLedgerState, live: Set<AgentID>, isDelivering: Bool, reachedAfterAll: Set<UUID>
  ) -> AskFailedMessage.SendAgain {
    if message.resentAs != nil { return .sent }
    guard isDelivering, !reachedAfterAll.contains(message.id), state.resendRefusal(of: message.id, liveAgents: live) == nil
    else { return .unavailable }
    return .offered
  }

  private func uncertainMessages(_ messaging: MessagingService) -> [AskUncertainMessage] {
    messaging.ledgers.values.flatMap { state in
      state.messages.filter { $0.state == .uncertain }.map {
        AskUncertainMessage(id: $0.id, recipientName: $0.message.recipientName)
      }
    }
  }

  // MARK: Playbooks and files

  private func playbooksNeedingReview() -> [AskPlaybook] {
    guard let library = dependencies.playbooks?.library else { return [] }
    return library.projects.flatMap(\.playbooks).compactMap { row in
      guard case .needsReview = row.record.mode else { return nil }
      return AskPlaybook(
        key: AskPlaybookKey(repository: row.key.repository, projectSubpath: row.key.projectSubpath, id: row.key.id),
        displayName: row.displayName)
    }
  }

  /// Each open file workspace whose save met a change on disk. The conflict belongs to the active tab: activating
  /// another tab clears it (`FileWorkspaceViewModel.activate`).
  private func fileConflicts() -> [AskFileConflict] {
    FileWorkspaceViewModel.liveWorkspaces.compactMap { workspace in
      guard workspace.conflict != nil, let url = workspace.activeBuffer?.url else { return nil }
      return AskFileConflict(
        tab: AskFileTab(projectID: workspace.projectID, fileURL: url), displayName: workspace.pathInProject(url))
    }
  }
}
