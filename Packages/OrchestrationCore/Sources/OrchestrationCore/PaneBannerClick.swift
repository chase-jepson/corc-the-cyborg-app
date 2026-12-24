import Foundation

/// A sheet an agent cell's pane menu or banner opens (core-three §4): History, Show Handoff or Rotate To….
public enum PaneAutomationSheetKind: String, Sendable, Equatable, CaseIterable {
  case history
  case handoff
  case rotateTo
}

/// Where a banner button goes (core-three F1 #3). The grid answers a few clicks itself: Show Handoff
/// opens the cell's viewer and Show Details its History (a failed rotation's reason is in it); Show Pane
/// also focuses the cell (F4: nothing is typed); Dismiss ("Do Nothing") takes the banner off the board.
/// Every other action goes to its service through `AgentAutomationControlling.perform`.
public enum PaneBannerClick: Sendable, Equatable {
  case perform(AutomationBannerAction)
  case openSheet(PaneAutomationSheetKind)
  case focusAndPerform(AutomationBannerAction)
  case dismiss(PaneAutomationSource)

  public static func of(_ action: AutomationBannerAction, on source: PaneAutomationSource) -> PaneBannerClick {
    switch action {
    case .showHandoff: .openSheet(.handoff)
    case .showDetails: .openSheet(.history)
    case .showPane: .focusAndPerform(action)
    case .dismiss: .dismiss(source)
    case .rotateNow, .notNow, .rotateAnyway, .cancelRotation, .tryAgain, .startFreshSession,
      .handOffNow, .keepDelivering, .turnOnUsage:
      .perform(action)
    }
  }
}
