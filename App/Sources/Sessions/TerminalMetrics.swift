import AppKit
import SessionPaneCore
import TerminalTheming

/// The font every pane's terminal draws with, and its character cell, for layout rules that must hold
/// a whole number of terminal rows. Both follow Settings ▸ Terminal (`TerminalPreferences`): a view
/// that reads them redraws when the font changes, and only then.
@MainActor
enum TerminalMetrics {
  /// The app's one terminal-settings source (settings plan A7). `TerminalViewStore` makes panes with it
  /// and it re-fonts the live ones; a grid cell's minimum height and a pane's smallest size read its
  /// cell. Automatic at 13 pt is the font from before Settings: the first installed Nerd Font, else the
  /// system monospaced font.
  static let preferences = TerminalPreferences(
    settings: .shared, minimumColumns: Int(PaneSize.smallestUsable.columns),
    minimumRows: Int(PaneSize.smallestUsable.rows))

  static var font: NSFont { preferences.font }
  static var cellSize: CGSize { preferences.cellSize }
}
