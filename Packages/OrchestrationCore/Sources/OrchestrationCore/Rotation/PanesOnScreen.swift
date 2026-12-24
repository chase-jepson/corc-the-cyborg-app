import Foundation
import SessionPaneCore

/// The panes Chase can see now (Chase's Q118, 2026-10-12): a rotation tells him about a pane, when it becomes
/// pending and after it, only while the pane is not on screen. On screen means all of these:
///
/// - Corc is the front app (`appIsFrontmost`);
/// - its workspace window is on screen: not hidden, not minimized and not fully covered (`isWindowOnScreen`);
/// - the window shows the pane's project;
/// - the Sessions grid draws the pane: not one behind a maximized pane or the Single layout, and none at all while
///   a crowded grid scrolls (`DrawnPanes`);
/// - the grid's report is fresh (`GridReport.freshnessNanos`): a grid that stopped reporting sees nothing.
///
/// It is the waiting alert's own rule (`WaitingAlertPolicy.visiblePanes`), so both notifications agree. Anything
/// unknown counts as not on screen: a notification too many at worst, never none. Pure; the App reads the facts.
public struct PanesOnScreen: Sendable, Equatable {
  public let visible: Set<UUID>

  public init(visible: Set<UUID>) {
    self.visible = visible
  }

  public static let nothingVisible = PanesOnScreen(visible: [])

  /// The panes on screen at `nowNanos` (`PaneClock`). `projectIDs`: each watched pane's project.
  public static func now(
    projectIDs: [UUID: String], shownProjectID: String?, report: GridReport?, isWindowOnScreen: Bool,
    appIsFrontmost: Bool, nowNanos: UInt64
  ) -> PanesOnScreen {
    let drawn = report?.drawn(nowNanos: nowNanos, isWindowOnScreen: isWindowOnScreen)
    return PanesOnScreen(
      visible: WaitingAlertPolicy.visiblePanes(
        projectIDs: projectIDs, shownProjectID: shownProjectID, drawn: drawn, appIsFrontmost: appIsFrontmost))
  }

  /// Whether a cell is on screen: any pane it holds is drawn. A rotation's fresh session takes its predecessor's
  /// cell, and the grid's last report may still name the predecessor.
  public func showsAny(of panes: [UUID]) -> Bool {
    panes.contains(where: visible.contains)
  }
}
