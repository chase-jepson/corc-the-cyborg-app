import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import SessionAllocation

/// The tick of `FailoverService`: deadlines, moves that no longer apply, the queue, and the near-limit
/// offer (core-three §6 "Near the limit", F5 #2).
extension FailoverService {
  func tick() {
    for (agent, end) in book.overdue(atUptime: BoundedProcess.awakeUptime()) {
      if case .stayed(let reason) = end { stop(agent, reason: reason) }
    }
    let (next, lapsed) = book.lapsed { [self] move in lapse(of: move) }
    book = next
    for (agent, reason) in lapsed { stop(agent, reason: reason) }
    rebuildBlocked()
    pump()
    offerNearLimit()
  }

  /// Why `move` no longer applies, before its rotation runs (review-f5 MF1, MF3): its pane left, its limit
  /// cleared (Claude continued on its own), or its account is no longer near its limit. nil while it does.
  private func lapse(of move: FailoverMove) -> String? {
    if hub.agent(ofPane: move.pane)?.agentID != move.agent { return "the session isn't running here any more" }
    switch move.cause {
    case .limit: return isBlocked(move.pane) ? nil : "the session continued"
    case .nearLimit: return isNearLimit(move) ? nil : "the account is no longer near its limit"
    case .owner: return nil
    }
  }

  /// review-f5 MF2: an agent-written move whose pane hit its limit or filled its context while it waited
  /// goes again with a Corc-built handoff — the owner's request re-sent, an automatic one as the
  /// limit trigger.
  private func rebuildBlocked() {
    for agent in book.needingBuiltHandoff(state: { [self] move in hub.signals.snapshots[move.pane]?.state }) {
      book = book.rebuilding(agent, uptime: BoundedProcess.awakeUptime())
      if let move = book.moves[agent] { begin(move, again: true) }
    }
  }

  private func isBlocked(_ pane: UUID) -> Bool {
    if case .limitBlocked? = hub.signals.snapshots[pane]?.state { return true }
    return false
  }

  /// Whether `move`'s account still trips the early-handoff rule (its own target stands in, so a target's
  /// room never decides it).
  private func isNearLimit(_ move: FailoverMove) -> Bool {
    guard let record = hub.launcher?.rotationRecord(of: move.pane) else { return false }
    let evaluation = nearLimitRule.evaluate(
      session: record.subscription, sessionModel: record.model, quota: quotas[record.subscription], isUsageOn: isUsageOn,
      isLimitBlocked: isBlocked(move.pane), target: FailoverTargetChoice(target: move.target, assessments: []),
      automaticMove: .allowed, accounts: accounts, history: PreemptiveHistory(), now: Date())
    return !FailoverCause.isNearLimitOver(evaluation.verdict)
  }

  /// Settings ▸ Automation ▸ Usage limits: "Offer a handoff at" and "Hand off automatically near the limit".
  private var nearLimitRule: PreemptiveHandoffRule {
    PreemptiveHandoffRule(
      mode: settings.preemptsAutomatically ? .automatic : .offer,
      thresholds: PreemptiveThresholds(fiveHour: Double(settings.preemptPercent) / 100))
  }

  // MARK: Near the limit

  /// Each shown agent pane's early handoff (`PreemptiveHandoffRule`): the offer in the `.limit` slot
  /// under its owner rule (`NearLimitOfferSlot`, review-f4 B8), or with "Hand off automatically near the
  /// limit" an automatic move at the next pause. Usage off: nothing (P3-Q5).
  private func offerNearLimit() {
    guard let launcher = hub.launcher else { return }
    let shown = launcher.automationPanes.filter { hub.agent(ofPane: $0.paneID) != nil }
    let live = Set(shown.map(\.paneID))
    for pane in offers.keys where !live.contains(pane) {
      offers[pane] = nil
      offered[pane] = nil
    }
    let rule = nearLimitRule
    for pane in shown { offer(pane, rule: rule) }
  }

  private func offer(_ pane: AutomationPane, rule: PreemptiveHandoffRule) {
    let paneID = pane.paneID
    let now = Date()
    var slot = offers[paneID] ?? NearLimitOfferSlot()
    defer { offers[paneID] = slot }
    if slot.noteBoard(hub.board.state, pane: paneID, at: now) { offered[paneID] = nil }
    guard let record = hub.launcher?.rotationRecord(of: paneID), hub.signals.snapshots[paneID] != nil else { return }
    let agentID = pane.agent.agentID
    // A move asked takes the offer down: its own banners say the rest.
    if book.isAsked(agentID) { return withdraw(&slot, pane: paneID) }
    let evaluation = rule.evaluate(
      session: record.subscription, sessionModel: record.model, quota: quotas[record.subscription], isUsageOn: isUsageOn,
      isLimitBlocked: isBlocked(paneID), target: targetChoice(from: record.subscription, sessionModel: record.model),
      automaticMove: automaticMove(for: pane.agent), accounts: accounts, history: histories[agentID] ?? PreemptiveHistory(),
      now: now)
    var history = evaluation.history
    switch evaluation.verdict {
    case .offer(let offer):
      if show(offer, slot: &slot, pane: paneID, now: now) { history = history.recording(offer.trigger) }
    case .handOffAtNextPause(let offer):
      // The rotation would never run it (Rotation Off, Don't Rotate This Session): the button instead.
      if automaticHold(pane: paneID, agent: pane.agent) != nil {
        if show(offer, slot: &slot, pane: paneID, now: now) { history = history.recording(offer.trigger) }
      } else {
        history = history.recording(offer.trigger)
        ask(
          FailoverMove(
            agent: agentID, pane: paneID, from: record.subscription, target: offer.target,
            handoff: offer.handoff == .commandOSBuilt ? .commandOSBuilt : .agentWritten,
            cause: .nearLimit(offer.trigger.reason), isAutomatic: true, predecessorName: record.name))
      }
    case .handled:
      break
    case .quiet, .noTarget:
      withdraw(&slot, pane: paneID)
    }
    histories[agentID] = history
  }

  /// Puts the offer in the slot when its owner rule lets it in; true when it shows.
  private func show(_ offer: PreemptiveOffer, slot: inout NearLimitOfferSlot, pane: UUID, now: Date) -> Bool {
    let banner = FailoverText.nearLimitBanner(offer)
    if case .publish(let shown) = slot.offering(banner, board: hub.board.state, pane: pane, at: now) {
      hub.board.publish(shown, pane: pane)
    }
    guard slot.shown == banner else { return false }
    offered[pane] = .nearLimit(offer.trigger.reason)
    return true
  }

  private func withdraw(_ slot: inout NearLimitOfferSlot, pane: UUID) {
    if slot.withdrawing(board: hub.board.state, pane: pane, at: Date()) == .clear { hub.board.clear(.limit, pane: pane) }
    offered[pane] = nil
  }
}
