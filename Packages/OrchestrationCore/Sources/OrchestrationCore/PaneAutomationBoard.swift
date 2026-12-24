import Foundation
import Observation
import SessionPaneCore

/// The banner slot of every agent pane (core-three advisory 11, A18a). Services (F2–F5, I1b) publish and
/// clear their own banner by source; F1 draws `primary(for:)` in each cell and routes its buttons to
/// `AgentAutomationControlling.perform`. Header badges (`✉ 1`, "Rotation held") work the same way, and a
/// cell draws all of them. The rules (one banner and one badge per source, the priority, expiry) are
/// `PaneAutomationBoardState`'s.
///
/// Observed by pane (review-f1 B8): a cell that reads `primary(for:)` or `badges(for:)` redraws when its
/// own pane's entries change, never when another pane's do. `state` itself is not observed: services read
/// it whole, outside any view.
@MainActor
public final class PaneAutomationBoard {
  public private(set) var state = PaneAutomationBoardState()
  private let observation = KeyedObservationRegistrar<UUID>()
  private var departureObservers: [UUID: @MainActor (UUID) -> Void] = [:]
  private var changeObservers: [UUID: @MainActor (UUID) -> Void] = [:]

  public init() {}

  public func publish(_ banner: PaneAutomationBanner, pane: UUID) {
    change(pane) { $0.publish(banner, pane: pane) }
  }

  public func clear(_ source: PaneAutomationSource, pane: UUID) {
    change(pane) { $0.clear(source, pane: pane) }
  }

  /// A pane gone for good — closed, discarded, replaced, or a predecessor the launcher has ended: its
  /// banners and badges go, then every departure observer hears of it.
  public func clearAll(pane: UUID) {
    change(pane) { $0.clearAll(pane: pane) }
    for observer in departureObservers.values { observer(pane) }
  }

  /// `observer` hears of each pane gone for good (`clearAll`), even one with nothing on the board, so a
  /// service drops what it keeps for that pane at once (review-f4 N2). Returns the token that removes it.
  public func addDepartureObserver(_ observer: @escaping @MainActor (UUID) -> Void) -> UUID {
    let token = UUID()
    departureObservers[token] = observer
    return token
  }

  public func removeDepartureObserver(_ token: UUID) {
    departureObservers[token] = nil
  }

  /// `observer` hears of every change to the board — a banner or a badge published, cleared or gone with its pane —
  /// with the pane that changed, right after the change; a publish that changes nothing tells no one. Corc's asks
  /// take a new snapshot and sweep their notices on every board publish or clear (step 6 U2; CorcAsksCore README,
  /// contract step 5). Returns the token that removes it.
  public func addChangeObserver(_ observer: @escaping @MainActor (UUID) -> Void) -> UUID {
    let token = UUID()
    changeObservers[token] = observer
    return token
  }

  public func removeChangeObserver(_ token: UUID) {
    changeObservers[token] = nil
  }

  public func publishBadge(_ badge: PaneAutomationBadge, pane: UUID) {
    change(pane) { $0.publishBadge(badge, pane: pane) }
  }

  public func clearBadge(_ source: PaneAutomationSource, pane: UUID) {
    change(pane) { $0.clearBadge(source, pane: pane) }
  }

  /// The badges `pane`'s header shows, in source order.
  public func badges(for pane: UUID) -> [PaneAutomationBadge] {
    observation.access(pane)
    return state.badges(for: pane)
  }

  /// What `pane`'s cell shows now. A cell redraws every second (its header), so an expired banner
  /// goes on the next redraw.
  public func primary(for pane: UUID, at now: Date = Date()) -> PaneAutomationBanner? {
    observation.access(pane)
    return state.primary(for: pane, at: now)
  }

  public func banners(for pane: UUID, at now: Date = Date()) -> [PaneAutomationBanner] {
    observation.access(pane)
    return state.banners(for: pane, at: now)
  }

  /// `pane`'s banners with their occurrences (step 6 A0), for a surface that tells one showing from the next.
  public func entries(for pane: UUID, at now: Date = Date()) -> [PaneAutomationBoardEntry] {
    observation.access(pane)
    return state.entries(for: pane, at: now)
  }

  /// Only `pane`'s readers are told, and only when its entries changed; then every change observer.
  private func change(_ pane: UUID, _ mutate: (inout PaneAutomationBoardState) -> Void) {
    var next = state
    mutate(&next)
    guard next != state else { return }
    observation.withMutation(of: pane) { state = next }
    for observer in changeObservers.values { observer(pane) }
  }
}
