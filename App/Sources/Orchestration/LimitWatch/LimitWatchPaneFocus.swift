import AppKit
import Foundation

/// Show Pane and Resume after a limit (core-three §6, A1, A2): the pane's window comes forward and its
/// terminal takes the keyboard. Nothing is ever written to the pane — the owner chooses on Claude's limit
/// screen, whose options can include paid ones under Enter. The cell the banner sits in moves the grid's
/// own focus (F1, the grid files).
@MainActor
enum LimitWatchPaneFocus {
  static func focus(_ pane: UUID) {
    NSApp.activate()
    guard let window = TerminalViewStore.shared.window(of: pane), let terminal = TerminalViewStore.shared.terminal(of: pane)
    else { return }
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(terminal)
  }
}
