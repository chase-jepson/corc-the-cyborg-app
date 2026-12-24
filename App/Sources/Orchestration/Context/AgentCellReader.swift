import Foundation
import OrchestrationCore
import SessionPaneCore
import SwiftUI

/// What an agent cell shows of its automation now (core-three F1): its marks, its one banner as drawn,
/// and whether it has a pane menu. A shell's is `.none`.
struct AgentCellAutomation: Equatable {
  let marks: SessionCellAgentMarks
  let banner: PaneAutomationBanner?
  let bannerContent: SessionCellBannerContent?
  let hasPaneMenu: Bool

  static let none = AgentCellAutomation(marks: .none, banner: nil, bannerContent: nil, hasPaneMenu: false)
}

/// Reads one agent cell's automation in its OWN body (review-f1 B8): the cell's snapshot and board
/// entries are observed by pane, so a change to pane A runs only A's reader, never the grid's body or
/// another cell's reader. The grid gives it the clock of each refresh, so a stale age and a banner's expiry
/// move on every second. `presenter` nil: a shell, which reads nothing.
struct AgentCellReader<Content: View>: View {
  let pane: SessionPane
  let presenter: PaneAutomationPresenter?
  let takeovers: AgentTakeoverCounts
  let now: Date
  @ViewBuilder let content: (AgentCellAutomation) -> Content

  var body: some View {
    content(automation)
  }

  private var automation: AgentCellAutomation {
    guard let presenter else { return .none }
    // The board's one banner for this cell (limit > paused version > rotation > messages, input lock first).
    let banner = presenter.banner(pane, now: now)
    let takeovers = takeovers.count(pane: pane.id, automation: presenter.automation)
    return AgentCellAutomation(
      marks: presenter.marks(pane, takeovers: takeovers, now: now), banner: banner,
      bannerContent: banner.map { presenter.content($0, pane: pane.id) }, hasPaneMenu: presenter.hasPaneMenu(pane))
  }
}
