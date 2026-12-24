import AgentStateCore
import Foundation
import SessionRotation

/// The "Rotation pending" notification (Chase's Q118, 2026-10-12): one per episode and reason, at the first status
/// that shows it — `pending` or `awaitingSafePoint` with a rotation banner on the pane — sent only while that pane
/// is not on screen (`PanesOnScreen`) and remembered either way. A reading that comes and goes (a meter gone stale in
/// a long tool call) never tells it twice; a new reason (the context turned full) is news, and so is any rotation
/// after the episode closed on a live reading (`RotationStatus.closedEpisodes`: the owner's `/compact`, say —
/// review-rq SHOULD-2). Never for the owner's own Rotate Now or Rotate To (reason `.owner`: he clicked it), for a
/// move failover notifies itself (review-f5 MF4), for a hold that shows only the "Rotation held" badge, or for a
/// session whose rotation is off — Rotation Off, "Don't Rotate This Session" (review-rq L4): its full-context banner
/// still shows, but no rotation is pending. A new generation forgets the old.
///
/// At most one per agent per `cooldown` (the waiting alerts' pattern, review-rq delta L4): a reading that wobbles
/// around the mark never re-alerts at once. A notice the cooldown holds back stays due, and goes at the first status
/// after the cooldown while it is still pending and off screen; seen meanwhile, it counts as told.
public struct RotationPendingNotices: Sendable, Equatable {
  /// The waiting alerts' cooldown (`WaitingAlertPolicy.notificationCooldownNanos`), in seconds.
  public static let cooldown: TimeInterval = 60

  private var generation: Generation?
  private var closedEpisodes = 0
  private var told: Set<RotationReason> = []
  private var lastNoticeAt: Date?

  public init() {}

  /// The notice to post for `status` at `now`, or nil. `banner`: what the pane shows for it now.
  public mutating func notice(
    for status: RotationStatus, banner: PaneAutomationBanner?, generation: Generation, agentName: String,
    isOnScreen: Bool, isFailovers: Bool, now: Date
  ) -> RotationNotices.Notice? {
    if generation != self.generation || status.closedEpisodes != closedEpisodes {
      self.generation = generation
      closedEpisodes = status.closedEpisodes
      told = []
    }
    guard status.phase == .pending || status.phase == .awaitingSafePoint, let reason = status.reason,
      reason != .owner, status.wait != .rotationOff, !isFailovers, let banner, banner.source == .rotation
    else { return nil }
    guard !told.contains(reason) else { return nil }
    if !isOnScreen, let last = lastNoticeAt, now.timeIntervalSince(last) < Self.cooldown { return nil }
    told.insert(reason)
    guard !isOnScreen else { return nil }
    lastNoticeAt = now
    return RotationNotices.pending(agentName: agentName, banner: banner)
  }
}
