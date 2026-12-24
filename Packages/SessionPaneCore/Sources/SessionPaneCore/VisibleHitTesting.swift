import AppKit

extension NSView {
  /// True if a window point lands on the part of this view that is actually on screen. `bounds` is
  /// wrong for this: a grid cell scrolled out of its scroll view keeps its full bounds, which then
  /// sit (in window coordinates) over whatever is above or below the grid.
  public func visiblyContains(windowPoint: NSPoint) -> Bool {
    visibleRect.contains(convert(windowPoint, from: nil))
  }
}
