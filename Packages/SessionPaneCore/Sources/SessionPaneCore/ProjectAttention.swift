import Foundation

/// Which projects need you: in the project menu, a project shows an orange dot while any of its agents
/// is Waiting (the grid's orange, Chase ruling 2026-09-24), and the toolbar shows one while any OTHER
/// project has one. Shells never count — a shell at its prompt is
/// not waiting on you (ruling 2026-09-27) — and neither do working, idle or exited panes.
public enum ProjectAttention {
  /// One pane, already classified.
  public struct Pane: Sendable, Equatable {
    public let projectID: String
    public let kind: SessionPaneMetadata.Kind
    public let status: PaneStatus

    public init(projectID: String, kind: SessionPaneMetadata.Kind, status: PaneStatus) {
      self.projectID = projectID
      self.kind = kind
      self.status = status
    }
  }

  /// How many agents wait on you, per project that has any (a project with none is absent).
  public static func waitingAgentCounts(_ panes: [Pane]) -> [String: Int] {
    var counts: [String: Int] = [:]
    for pane in panes where pane.kind == .agent && pane.status.isWaiting {
      counts[pane.projectID, default: 0] += 1
    }
    return counts
  }

  /// The recent projects other than `open` with an agent waiting, in recents `order` — what the
  /// toolbar's dot points to. A project that is not in recents cannot be switched to from the menu,
  /// so it is left out.
  public static func waitingElsewhere(_ counts: [String: Int], open: String?, order: [String]) -> [String] {
    order.filter { $0 != open && (counts[$0] ?? 0) > 0 }
  }

  /// `waitingAgentCounts` over live panes, classified at `nowNanos` as the grid headers are.
  public static func waitingAgentCounts(of panes: [SessionPane], nowNanos: UInt64) -> [String: Int] {
    waitingAgentCounts(panes.map { pane in
      Pane(
        projectID: pane.metadata.projectID, kind: pane.metadata.kind,
        status: PaneStatusClassifier.classify(pane.activity.snapshot(), kind: pane.metadata.kind, nowNanos: nowNanos))
    })
  }
}

extension PaneStatus {
  /// Waiting on you, whenever it went quiet.
  var isWaiting: Bool {
    if case .waiting = self { return true }
    return false
  }
}
