import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import SessionMessaging

/// What the pane menu, the banners, the Agents sheet and the bridge ask of the messaging service.
extension MessagingService {
  // MARK: The seam (AgentAutomationControlling)

  func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability {
    guard action == .deliverNow else { return .notBuiltYet }
    guard isDelivering else { return .unavailable(mode == .serving ? hub.offReason ?? MessagingText.settingOff : offText) }
    guard let agent = hub.agent(ofPane: pane), let message = waiting(to: agent.agentID).first else {
      return .unavailable("No message waits for this session.")
    }
    if case .refused(let reason) = deliverNowCheck(message: message.id) { return .unavailable(reason) }
    return .available
  }

  /// Deliver Now for one waiting message (PF9), after the sheet's confirm (`confirmed`: the lines Chase
  /// accepted). It still refuses mid-turn, at a usage limit, on a paused version and before the
  /// generation's first turn: the loop asks the pane's Deliver Now verdict, and refuses a draft,
  /// breaker or Corc's own text in the box that appeared after the click (B13).
  func deliverNow(message id: UUID, confirmed: [String] = []) {
    clearActionProblem()
    guard isDelivering else {
      actionProblem = offText
      return
    }
    guard let (project, message) = find(id), message.state == .queued else {
      actionProblem = "That message isn't waiting any more."
      return
    }
    kick(message.recipient, in: project, deliverNow: id, confirmed: confirmed)
  }

  /// Keep Delivering after the loop guard held a pane (A13).
  func keepDelivering(pane: UUID) {
    guard isDelivering, let agent = hub.agent(ofPane: pane), let ledger = ledger(ofAgent: agent.agentID) else { return }
    Task {
      do {
        try await ledger.keepDelivering(agent.agentID, now: Date())
        kick(agent.agentID)
      } catch {
        actionProblem = MessageDeliveryLoop.describe(error)
      }
    }
  }

  // MARK: The Agents sheet

  /// The first message queued for `agent`, in any open ledger.
  func firstQueuedMessage(to agent: AgentID) -> UUID? {
    ledgers.values.flatMap { $0.messages(to: agent) }.first { $0.state == .queued }?.id
  }

  /// What Deliver Now would do for `message` now: refused, a confirm first, or straight away.
  func deliverNowCheck(message id: UUID) -> DeliverNowCheck {
    guard isDelivering else { return .refused(offText) }
    guard let (_, message) = find(id), message.state == .queued else { return .refused("That message isn't waiting any more.") }
    guard let pane = AppMessageDeliveryPanes.watchedPane(of: message.recipient, hub: hub),
      let now = hub.signals.verdict(pane: pane.id, kind: .deliverNow),
      let plain = hub.signals.verdict(pane: pane.id, kind: .message)
    else { return .refused("Can't deliver now: \(DeliveryHold.notRunning).") }
    // As the loop sees it: a reads-only pane or one without message tools offers no Deliver Now (review-cxw R4).
    let recipient = AppMessageDeliveryPanes.recipient(pane, holds: now.holds, hub: hub)
    return DeliverNowCheck.of(recipient: recipient, messageHolds: plain.holds)
  }

  /// The search before anything is typed again (A11): the hook spool and the Claude transcripts, or a Codex
  /// recipient's rollout as its pane follows it (review-cxw L6), with the rollouts its CLI holds open for
  /// writing now, read off the main thread (a process scan, review-pol2 MF-1), and every one it held open
  /// since the attempt (review-cx6).
  func promptSearch(_ layout: AgentDataLayout) -> SpoolPromptSearch {
    SpoolPromptSearch(layout: layout) { [hub] agent, since in
      guard let followed = await MainActor.run(body: { hub.signals.codexRollout(of: agent, seenSince: since) }) else {
        return nil
      }
      let heldOpen = await OwnThread.run { CodexConversationLocator.pathsOfOpenRollouts(heldBy: followed.root) }
      return SpoolPromptSearch.CodexRollout(followed: followed.path, heldOpen: heldOpen, seenOpen: followed.seenOpen)
    }
  }

  /// Retry of a not-confirmed message: the recipient's records are searched first; found → delivered,
  /// nothing typed (A11). Records that can't be searched change nothing. `done` hears what it did (Corc's bubble
  /// releases its ask and says why when it did nothing; step 6 U2).
  func retry(message id: UUID, then done: (@MainActor (MessageActionOutcome) -> Void)? = nil) {
    clearActionProblem()
    guard isDelivering, let layout = hub.layout else {
      actionProblem = offText
      done?(.notRun(offText))
      return
    }
    guard let (project, message) = find(id), let ledger = writingLedger(project) else {
      done?(.notRun(find(id) == nil ? ResendRefusal.unknownMessage.description : offText))
      return
    }
    Task {
      do {
        let outcome = try await ledger.retry(id, search: promptSearch(layout), now: Date())
        switch outcome {
        case .delivered: break
        case .requeued: kick(message.recipient, in: project)
        case .notChecked(let reason): actionProblem = "Not retried: \(reason) Corc types a message again only after a search."
        }
        if case .notChecked = outcome { done?(.notRun(actionProblem ?? "")) } else { done?(.ran) }
      } catch {
        actionProblem = MessageDeliveryLoop.describe(error)
        done?(.notRun(actionProblem ?? ""))
      }
    }
  }

  /// Send Again of a failed or expired message (Chase's Q-C ruling, 2026-10-27): a NEW message to the same pane,
  /// stored through `MessageLedger.resend` with the same search Retry passes, then one loop step, as Retry does after
  /// `.requeued`. Chase's action only — Corc's bubble is its one caller (`ResendOwnerOnlyTests`); no tool, hook or
  /// automatic path calls it. `done` hears what it did; a refusal (`ResendRefusal`) or an error stores nothing.
  func resend(message id: UUID, then done: @escaping @MainActor (MessageActionOutcome) -> Void) {
    clearActionProblem()
    guard isDelivering, let layout = hub.layout else { return done(.notRun(offText)) }
    guard let (project, _) = find(id) else { return done(.notRun(ResendRefusal.unknownMessage.description)) }
    guard let ledger = writingLedger(project) else { return done(.notRun(offText)) }
    let agents = liveAgents(of: project)
    Task {
      do {
        let book = await OwnThread.run { AgentAddressBook(project: project, agents: agents.map(\.messagingAgent)) }
        let stored = try await ledger.resend(id, book: book, search: promptSearch(layout), now: Date())
        kick(stored.recipient, in: project)
        done(.ran)
      } catch let refusal as ResendRefusal {
        if case .reachedAfterAll = refusal {
          done(.reachedAfterAll(refusal.description))
        } else {
          done(.notRun(refusal.description))
        }
      } catch {
        done(.notRun(MessageDeliveryLoop.describe(error)))
      }
    }
  }

  func cancel(message id: UUID) {
    clearActionProblem()
    guard isDelivering else {
      actionProblem = offText
      return
    }
    guard let (project, _) = find(id), let ledger = writingLedger(project) else { return }
    Task {
      do {
        try await ledger.cancel(id, now: Date())
      } catch {
        actionProblem = MessageDeliveryLoop.describe(error)
      }
    }
  }

  /// `project`'s messages, newest first, once its ledger is open; nil while it isn't.
  func messages(of project: ProjectKey) -> [LedgerMessage]? {
    ledgers[project].map { $0.messages.reversed() }
  }

  /// Why live agents of `projectRoot` have message tools that fall short — Claude's not pre-approved
  /// (MED-4), Codex's none (B11): each true reason once, a server found or one Corc couldn't check
  /// (review-f6 B5).
  func messageToolsNotices(projectRoot: URL) -> [String] {
    let records = (hub.launcher?.sessions().map(\.record) ?? []).filter { $0.project.url.path == projectRoot.path }
    return MessagingText.messageToolsNotices(records.compactMap { hub.planner.messageToolsNote($0.agent) })
  }

  // MARK: The bridge

  /// What a tool call's caller has (`AppMessagingDirectory`): messages on, its project, that project's
  /// live agents at their newest generation, what each is doing and why each recipient's next message
  /// waits. A staged successor shares its agent's record; its sends are refused as not the active
  /// generation (I3) by the ledger.
  func callFacts(for caller: AgentRef) -> MessagingCallFacts {
    guard mode == .serving else { return .off(offText) }
    if let off = hub.offReason { return .off(off) }
    guard hub.planner.currentSettings.messagesEnabled else { return .off(MessagingText.settingOff) }
    guard let launcher = hub.launcher,
      let own = launcher.sessions().map(\.record).first(where: { $0.agent.agentID == caller.agentID })
    else { return .unknownCaller }
    let root = own.project.url
    let live = launcher.sessions().map(\.record).filter { $0.project.url.path == root.path && !launcher.isRetiring($0.id) }
    let newest = Dictionary(grouping: live, by: \.agent.agentID).compactMap { $0.value.max { $0.agent.generation < $1.agent.generation } }
    let statuses = Dictionary(uniqueKeysWithValues: newest.map { ($0.agent.agentID, statusWords(pane: $0.id)) })
    return .agents(projectRoot: root, newest.map(MessagingAgentFacts.init), statuses: statuses, holds: holds)
  }

  /// What an agent is doing, in plain words, for `list_sessions`.
  private func statusWords(pane: UUID) -> String {
    MessagingText.statusWords(hub.signals.snapshots[pane]?.state, isIdleBoxShown: hub.signals.isCodexIdleBoxShown(pane: pane))
  }

  // MARK: Lookups

  private func waiting(to agent: AgentID) -> [LedgerMessage] {
    ledgers.values.flatMap { $0.messages(to: agent) }.filter { $0.state == .queued }
  }

  /// A refusal about one waiting message (Deliver Now's check).
  func refuse(message id: UUID, reason: String) {
    actionProblem = reason
    actionProblemMessage = id
  }

  func clearActionProblem() {
    actionProblem = nil
    actionProblemMessage = nil
  }

  /// The refusal line to show: one about a message goes when that message leaves `queued` (delivered, confirmed, cancelled, failed).
  var shownActionProblem: String? {
    guard let problem = actionProblem else { return nil }
    guard let id = actionProblemMessage else { return problem }
    return find(id)?.1.state == .queued ? problem : nil
  }

  private func find(_ id: UUID) -> (ProjectKey, LedgerMessage)? {
    for (project, state) in ledgers { if let message = state.message(id) { return (project, message) } }
    return nil
  }

  /// `project`'s live agents at their newest generation, not being retired, read on the main actor: the agents its
  /// address book holds, as `callFacts` picks them. Its project keys read the disk, so the book is built off it.
  func liveAgents(of project: ProjectKey) -> [MessagingAgentFacts] {
    guard let launcher = hub.launcher else { return [] }
    let roots = Set(projectKeys.filter { $0.value == project }.map(\.key))
    let live = launcher.sessions().map(\.record).filter { roots.contains($0.project.url.path) && !launcher.isRetiring($0.id) }
    let newest = Dictionary(grouping: live, by: \.agent.agentID).compactMap {
      $0.value.max { $0.agent.generation < $1.agent.generation }
    }
    return newest.map(MessagingAgentFacts.init)
  }

  private func ledger(ofAgent agent: AgentID) -> MessageLedger? {
    guard let root = hub.launcher?.sessions().map(\.record).first(where: { $0.agent.agentID == agent })?.project.url,
      let project = projectKeys[root.path]
    else { return nil }
    return writingLedger(project)
  }
}

/// What Retry or Send Again did, for Corc's bubble that asked (step 6 U2).
enum MessageActionOutcome: Sendable, Equatable {
  /// It stored or delivered the message.
  case ran
  /// It did nothing: why, in Chase's words.
  case notRun(String)
  /// Send Again found the message in the pane's records: it got there after all, so nothing was stored.
  case reachedAfterAll(String)
}
