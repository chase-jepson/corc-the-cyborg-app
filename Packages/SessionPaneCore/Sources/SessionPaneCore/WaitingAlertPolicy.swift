import Foundation

/// The panes a Sessions grid surely draws right now (`SessionGridLayout.visibleIDs`): all of them, or
/// only the maximized one, or only the focused one in Single mode. In scroll mode (the Sessions area
/// below every cell's minimum) none: Chase can scroll any cell away, the focused one too, so no cell is
/// surely on screen (review 2026-09-30, never zero — at worst a banner for a cell that was in view).
public struct DrawnPanes: Sendable, Equatable {
  public let ids: Set<UUID>

  public init(layout: SessionGridLayout, isScrolling: Bool) {
    ids = isScrolling ? [] : Set(layout.visibleIDs)
  }
}

/// What the Sessions grid on screen last reported: the panes it draws, as of `atNanos` (`PaneClock`).
public struct GridReport: Sendable, Equatable {
  /// The grid refreshes every second; an older report means it stopped (its window closed, its view
  /// gone), with one late tick allowed.
  public static let freshnessNanos: UInt64 = 2_000_000_000

  public let drawn: DrawnPanes
  public let atNanos: UInt64

  public init(drawn: DrawnPanes, atNanos: UInt64) {
    self.drawn = drawn
    self.atNanos = atNanos
  }

  /// The panes this report still vouches for at `nowNanos`: none once it is stale, or while the
  /// workspace window is not on screen (minimized, closed or fully covered) — an alert too many at
  /// worst, never none.
  public func drawn(nowNanos: UInt64, isWindowOnScreen: Bool) -> DrawnPanes? {
    let age = nowNanos > atNanos ? nowNanos - atNanos : 0
    guard isWindowOnScreen, age <= Self.freshnessNanos else { return nil }
    return drawn
  }
}

/// One poll's result: panes to notify now, panes whose delivered notification no longer applies (to be
/// removed from Notification Center), and panes whose quiet turn just ended (`quietTurnEnds`).
public struct WaitingAlertUpdate: Sendable, Equatable {
  public let alerts: [UUID]
  public let cleared: [UUID]
  /// The quiet turns that ended this poll: the caller forgets each one's turn origin, so only that one
  /// turn end was skipped.
  public let quietedTurnEnds: [UUID]
}

/// Decides which panes deserve a "waiting on you" notification (Chase ruling 2026-09-24): exactly ONE
/// per Working → Waiting transition, and only for a pane Chase cannot see at that moment. A pane that
/// stays Waiting never alerts again; it must work again first. A pane first seen already Waiting (never
/// observed working) does not alert. A pane that alerted less than `notificationCooldownNanos` ago does
/// not alert at once (a flicker must not spam): its transition stays pending and alerts when the
/// cooldown ends — if the pane is still Waiting and still unseen then. Seeing the pane, or focusing it,
/// before then counts as seen. Pure — the app layer only posts the result.
///
/// Seen (2026-09-30 refinement, orchestrator call "one banner, never zero"): Corc is frontmost AND
/// the shown project's grid draws the pane (`visiblePanes(projectIDs:…)`) — not a pane in another
/// project, and not one hidden behind a maximized pane or Single mode. The 2026-09-24 rule treated
/// frontmost as "Chase can see every pane"; Claude's own banner, which covered the rest, is now
/// quieted for Corc's agents. The notification is posted in `categoryIdentifier`, which shows
/// while Corc is frontmost — it is only ever posted for a pane Chase cannot see.
///
/// A delivered notification stays outstanding until the pane stops Waiting (works again, exits, or
/// closes) — reported in `cleared` — or Chase focuses the pane (`acknowledge`).
///
/// `isEnabled` is Settings ▸ "Notify when an agent is waiting" (A8). While off nothing alerts, held-back
/// transitions are dropped and every delivered notification is cleared — but phases are still
/// tracked, so turning it back on never alerts for a pane that went Waiting while it was off.
///
/// Quiet turn ends (core-three PF11, corc4's ruling on review-i1a MED-7): a turn Corc started for a
/// rotation ends with no alert — nobody asked Chase anything. Only that turn END is skipped: the pane is
/// never counted as seen, so an alert held back or delivered before the rotation turn stays, comes back
/// when the turn ends, and a permission or elicitation wait (the caller then drops the pane from
/// `quietTurnEnds`) alerts as always.
public struct WaitingAlertPolicy: Sendable {
  private enum Phase: Sendable {
    case working
    case waiting
    case idle
    case exited
  }

  private var phases: [UUID: Phase] = [:]
  private var lastAlertAtNanos: [UUID: UInt64] = [:]
  private var outstanding: Set<UUID> = []
  /// Transitions held back by the cooldown.
  private var pending: Set<UUID> = []

  /// Settings ▸ "Notify when an agent is waiting".
  public var isEnabled = true

  /// The panes whose waiting notification is out now: alerted, and not yet cleared (the pane stopped Waiting, the
  /// alerts went off) or acknowledged (Chase focused it). Corc's waiting asks (step 6 U2; CorcAsksCore README).
  public var alertedPanes: Set<UUID> { outstanding }

  public init() {}

  /// The least time between two notifications for one pane.
  public static let notificationCooldownNanos: UInt64 = 60_000_000_000

  /// Feed the current status of every watched pane at `nowNanos` (`PaneClock`), the panes Chase can see
  /// now, and the panes whose running turn Corc started for a rotation (`quietTurnEnds`); returns
  /// the ids to notify for now. Panes missing from `statuses` are forgotten.
  public mutating func update(
    statuses: [UUID: PaneStatus], visiblePanes: Set<UUID>, quietTurnEnds: Set<UUID> = [], nowNanos: UInt64
  ) -> WaitingAlertUpdate {
    // A pane Chase sees is no longer news, whatever was held back for it. Off: nothing is.
    if !isEnabled { pending.removeAll() }
    pending.subtract(visiblePanes)
    var alerts: [UUID] = []
    var quieted: [UUID] = []
    var next: [UUID: Phase] = [:]
    for (id, status) in statuses {
      let phase = Self.phase(of: status)
      let isTurnEnd = phase == .waiting && phases[id] == .working
      let isQuietTurn = quietTurnEnds.contains(id)
      if isTurnEnd && isQuietTurn { quieted.append(id) }
      let isNewTransition = isTurnEnd && !isQuietTurn && !visiblePanes.contains(id)
      if phase != .waiting {
        // A rotation turn keeps what was held back before it: it comes back when the turn ends.
        if !(isQuietTurn && phase == .working) { pending.remove(id) }
      } else if isEnabled && (isNewTransition || pending.contains(id)) {
        if isCoolingDown(id, nowNanos: nowNanos) {
          pending.insert(id)
        } else {
          pending.remove(id)
          alerts.append(id)
          lastAlertAtNanos[id] = nowNanos
        }
      }
      next[id] = phase
    }
    phases = next
    pending = pending.filter { next[$0] != nil }
    lastAlertAtNanos = lastAlertAtNanos.filter { next[$0.key] != nil }
    // A rotation turn never clears a notification delivered before it: Chase hasn't answered it.
    let cleared = outstanding.filter {
      !isEnabled || (next[$0] != .waiting && !(quietTurnEnds.contains($0) && next[$0] == .working))
    }
    outstanding = outstanding.subtracting(cleared).union(alerts)
    return WaitingAlertUpdate(
      alerts: alerts.sorted { $0.uuidString < $1.uuidString },
      cleared: cleared.sorted { $0.uuidString < $1.uuidString },
      quietedTurnEnds: quieted.sorted { $0.uuidString < $1.uuidString })
  }

  /// Shorthand for one shown project: while `appIsFrontmost` every watched pane is seen, else none.
  public mutating func update(statuses: [UUID: PaneStatus], appIsFrontmost: Bool, nowNanos: UInt64) -> WaitingAlertUpdate {
    update(statuses: statuses, visiblePanes: appIsFrontmost ? Set(statuses.keys) : [], nowNanos: nowNanos)
  }

  /// The panes Chase can see: those the on-screen grid draws that belong to the shown project, while
  /// Corc is frontmost. `projectIDs` maps each watched pane to its project. No grid, or one left
  /// over from another project, sees nothing — an alert too many at worst, never none.
  public static func visiblePanes(
    projectIDs: [UUID: String], shownProjectID: String?, drawn: DrawnPanes?, appIsFrontmost: Bool
  ) -> Set<UUID> {
    guard appIsFrontmost, let shownProjectID, let drawn else { return [] }
    return drawn.ids.filter { projectIDs[$0] == shownProjectID }
  }

  /// Every waiting alert is posted in this category, so the app's notification delegate can tell it
  /// apart.
  public static let categoryIdentifier = "commandos.waiting-alert"

  /// Waiting alerts show (as a silent banner) even while Corc is frontmost: they are posted only
  /// for panes Chase cannot see (review 2026-09-30). macOS would otherwise hide them then.
  public static func showsWhileFrontmost(_ categoryIdentifier: String) -> Bool {
    categoryIdentifier == Self.categoryIdentifier
  }

  /// Chase focused pane `id`. Returns whether it had a delivered notification to remove.
  public mutating func acknowledge(_ id: UUID) -> Bool {
    pending.remove(id)
    return outstanding.remove(id) != nil
  }

  /// Pane `id`'s waiting notification in Notification Center: one per pane, so it can be found again
  /// and removed.
  public static func notificationIdentifier(for id: UUID) -> String {
    "\(notificationPrefix)\(id.uuidString)"
  }

  /// Whether `identifier` names a waiting notification — also one delivered before a relaunch, which
  /// no policy remembers. Usage alerts and agent notices never match.
  public static func isWaitingAlert(identifier: String) -> Bool {
    identifier.hasPrefix(notificationPrefix) && UUID(uuidString: String(identifier.dropFirst(notificationPrefix.count))) != nil
  }

  private static let notificationPrefix = "waiting-"

  private func isCoolingDown(_ id: UUID, nowNanos: UInt64) -> Bool {
    guard let last = lastAlertAtNanos[id] else { return false }
    return nowNanos < last || nowNanos - last < Self.notificationCooldownNanos
  }

  private static func phase(of status: PaneStatus) -> Phase {
    switch status {
    case .working: .working
    case .waiting: .waiting
    case .idle: .idle
    case .exited: .exited
    }
  }
}
