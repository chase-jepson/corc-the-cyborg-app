import AgentSignalsCore
import AgentStateCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionRotation

/// The one `AgentAutomationControlling` conformer (core-three I1a #5): builds the four services with their
/// fixed dependencies (A18c), starts them at launch and stops them at quit, and routes every pane-menu,
/// banner and Agents-sheet action to the service that owns it. Until a service is built (F2–F5) its
/// actions say "Not available yet."
@MainActor
final class AgentAutomationController: AgentAutomationControlling {
  let hub: AgentAutomationHub
  let messaging: MessagingService
  let rotation: RotationService
  let limits: LimitWatchService
  let failover: FailoverService

  init(hub: AgentAutomationHub) {
    self.hub = hub
    messaging = MessagingService(hub: hub)
    rotation = RotationService(hub: hub, messaging: messaging)
    limits = LimitWatchService(hub: hub)
    failover = FailoverService(hub: hub, rotation: rotation, limits: limits)
  }

  /// At launch: the hub first (CLI checks, opt-outs), then the services.
  func start() {
    hub.start()
    messaging.start()
    rotation.start()
    limits.start()
    failover.start()
  }

  /// At quit, in the reverse order — the services, then the hub. Bounded: each stops without waiting on
  /// an agent. The journals need no closing — their locks go with the process.
  func stop() {
    failover.stop()
    limits.stop()
    rotation.stop()
    messaging.stop()
    hub.stop()
  }

  // MARK: AgentAutomationControlling

  func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability {
    guard let agent = hub.agent(ofPane: pane) else { return .unavailable("This pane runs no agent Corc launched.") }
    if action == .rotationOptOut || action == .history { return .available }
    if let offReason = hub.offReason { return .unavailable(offReason) }
    if Self.writesToThePane.contains(action), let reason = hub.liveAutomationUse(of: agent).reason {
      return .unavailable(reason)
    }
    switch action {
    case .rotateNow, .rotateTo, .showHandoff: return rotation.availability(action, pane: pane)
    case .deliverNow: return messaging.availability(action, pane: pane)
    case .resume: return limits.availability(action, pane: pane)
    case .handOffNow: return failover.availability(action, pane: pane)
    case .rotationOptOut, .history: return .available
    }
  }

  /// The actions that type into the agent's pane or start its successor: none for an agent whose
  /// automation has reads only, or none at all (MED-6). Show Handoff reads a file; Resume only focuses
  /// the pane.
  private static let writesToThePane: Set<AgentAutomationAction> = [.rotateNow, .rotateTo, .deliverNow, .handOffNow]

  func rotateNow(pane: UUID) { rotation.rotateNow(pane: pane) }

  /// Rotate To…: F5 routes it — another model is F3's rotation, another account a move (I12).
  func rotate(pane: UUID, to target: RotationTarget) { failover.rotate(pane: pane, to: target) }

  func handoff(pane: UUID) async -> AutomationHandoff? { await rotation.handoff(pane: pane) }

  func history(pane: UUID) async -> LineageLoad { await rotation.history(pane: pane) }

  func rotationHistoryNotice(pane: UUID) -> String? {
    RotationHistoryNotice.failure(in: hub.board.banners(for: pane))
  }

  func historyDisplay(pane: UUID, lineage: AgentLineage) async -> HistoryResume.Display? {
    await rotation.historyDisplay(pane: pane, lineage: lineage)
  }

  func resumeSession(_ generation: Generation, pane: UUID, sharedFolderConfirmed: Bool) async -> HistoryResume.Outcome {
    await rotation.resumeSession(generation, pane: pane, sharedFolderConfirmed: sharedFolderConfirmed)
  }

  func isRotationOptedOut(pane: UUID) -> Bool {
    hub.agent(ofPane: pane).map { hub.isRotationOptedOut($0.agentID) } ?? false
  }

  func setRotationOptOut(_ optOut: Bool, pane: UUID) {
    guard let agent = hub.agent(ofPane: pane) else { return }
    hub.setRotationOptOut(optOut, agent: agent.agentID)
  }

  func deliverNow(message: UUID) { messaging.deliverNow(message: message) }

  func resume(pane: UUID) { limits.resume(pane: pane) }

  func handOffNow(pane: UUID) { failover.handOffNow(pane: pane) }

  func perform(_ action: AutomationBannerAction, pane: UUID) {
    switch action {
    case .handOffNow: handOffNow(pane: pane)
    case .showPane: resume(pane: pane)
    case .keepDelivering: messaging.keepDelivering(pane: pane)
    case .turnOnUsage: limits.perform(action, pane: pane)
    case .rotateNow, .notNow, .rotateAnyway, .cancelRotation, .showHandoff, .tryAgain, .showDetails,
      .startFreshSession:
      rotation.perform(action, pane: pane)
    case .dismiss: return
    }
  }

  /// The rotation's own banner goes when its coordinator's next status says so (`RotationService.dismissDone`): cleared here first, a tick could publish it again for a moment, as a new showing.
  /// Any other banner, and one with no coordinator to tell, leaves the board now.
  func dismissBanner(_ source: PaneAutomationSource, pane: UUID) {
    if source == .rotation, rotation.dismissDone(pane: pane) { return }
    hub.board.clear(source, pane: pane)
  }
}
