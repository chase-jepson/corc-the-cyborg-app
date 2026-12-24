import Foundation

/// When a watched agent pane's automation goes for good (review-f1 B3, review-f4 N2): its input lock, its
/// banners and its badges. A pane that left the launcher's automation list — closed, discarded, or a
/// replaced predecessor — stops being watched at once, and one that left for good goes at once. A retiring
/// predecessor keeps its input lock, and the lock's banner, until the launcher has ended it (I7): Chase's
/// keys must never reach it meanwhile. An adopted successor keeps its pane id, so it never leaves. The
/// signals service keeps one and drives it on every look at the list.
public struct PaneDepartures: Sendable, Equatable {
  /// Panes no longer watched that the launcher is still retiring.
  public private(set) var retiring: Set<UUID> = []

  public init() {}

  /// One look at the launcher's list. `watched`: the panes watched before it; `live`: the panes in the
  /// list now; `isRetiring`: whether the launcher is retiring a pane. Returns the panes that stop being
  /// watched now, and the panes gone for good now — each once.
  public mutating func look(
    watched: some Sequence<UUID>, live: Set<UUID>, isRetiring: (UUID) -> Bool
  ) -> (stopped: [UUID], gone: [UUID]) {
    let stopped = watched.filter { !live.contains($0) }
    var gone: [UUID] = []
    for id in stopped {
      if isRetiring(id) {
        retiring.insert(id)
      } else {
        gone.append(id)
      }
    }
    let retired = retiring.filter { !isRetiring($0) }
    retiring.subtract(retired)
    return (stopped, gone + retired)
  }
}
