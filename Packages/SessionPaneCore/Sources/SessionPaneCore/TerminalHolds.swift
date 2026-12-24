import Foundation

/// Which host may show a pane's one terminal view when two surfaces want it. The Agents sheet shows
/// the agent it launched, and the grid behind the sheet shows it too; a view can be in one place only,
/// so the grid's next refresh took it and left the sheet blank (QA 2026-09-30). A host that holds a
/// pane keeps its terminal until it lets go; every other host leaves it alone. A host holds one pane
/// at a time, and one that is gone holds nothing.
@MainActor
public final class TerminalHolds<Host: AnyObject> {
  private struct Hold {
    let pane: UUID
    weak var host: Host?
  }

  private var holds: [Hold] = []

  public init() {}

  /// `host` holds `pane`, and no longer any pane it held before.
  public func hold(_ pane: UUID, for host: Host) {
    holds.removeAll { $0.host == nil || $0.host === host || $0.pane == pane }
    holds.append(Hold(pane: pane, host: host))
  }

  public func releaseAll(from host: Host) {
    holds.removeAll { $0.host == nil || $0.host === host }
  }

  public func mayShow(_ pane: UUID, in host: Host) -> Bool {
    guard let holder = holds.first(where: { $0.pane == pane })?.host else { return true }
    return holder === host
  }
}
