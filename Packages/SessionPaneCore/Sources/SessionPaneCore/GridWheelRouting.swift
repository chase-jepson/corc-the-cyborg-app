/// Where a mouse-wheel event over a grid terminal goes when the grid itself scrolls (too many panes
/// for the height). The terminal keeps the wheel whenever it has a use for it; otherwise the wheel
/// scrolls the grid, so a pointer resting on a terminal never traps the grid.
public enum GridWheelRouting {
  /// - Parameters:
  ///   - isGridScrolling: the grid is in scroll mode (its content is taller than the pane).
  ///   - reportsMouse: the child turned on mouse reporting — the wheel is its input.
  ///   - isAlternateScreen: a full-screen TUI — the terminal turns the wheel into arrow keys.
  ///   - canScrollBack: the terminal has scrollback beyond one screen to move through.
  public static func forwardsToGrid(
    isGridScrolling: Bool, reportsMouse: Bool, isAlternateScreen: Bool, canScrollBack: Bool
  ) -> Bool {
    isGridScrolling && !reportsMouse && !isAlternateScreen && !canScrollBack
  }
}
