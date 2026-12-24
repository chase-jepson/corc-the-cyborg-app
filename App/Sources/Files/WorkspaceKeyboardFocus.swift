import AppKit
import CommandOSShell

/// Gives typing a home after a project switch, after Quick Open or Go to Line closes, after an editor
/// tab is clicked, or after a file in the Files tree is clicked (`KeyboardFocusReturn`, QA pass 5 B3,
/// QA pass 6 BUG-3, owner ruling R31): the editor's text when a tab is shown, else the focused session's
/// terminal; a sheet closed with nothing done gives focus back where it was. Before, the window itself
/// kept focus and typed keys were dropped until a click. Focus the user chose — a search field, the
/// session they were typing in, or one they clicked or typed in while the views settled — is never
/// taken (review MED-1, LOW-A), except by a click on a tab or on a file in the tree.
@MainActor
enum WorkspaceKeyboardFocus {
  /// Long enough for SwiftUI to build the shown project's editor and terminals, and for the new grid's
  /// focused terminal to have taken focus (`GridTerminalFocus`), so the rule holds in whichever order
  /// those land.
  static let settleDelay: Duration = .milliseconds(100)

  /// Returns focus in `window()` after `occasion`, read once the views have settled. Keys and clicks
  /// are watched from now, as `occasion` begins.
  static func returnFocus(
    after occasion: KeyboardFocusReturn.Occasion, in window: @escaping @MainActor () -> NSWindow?
  ) {
    let input = WindowInputWatch()
    Task { @MainActor in
      try? await Task.sleep(for: settleDelay)
      input.stop()
      guard let window = window(), let root = window.contentView else { return }
      let views = descendants(of: root)
      KeyboardFocusReturn.apply(
        in: window, editor: views.first { $0 is HighlightingTextView },
        sessionPane: views.lazy.compactMap { ($0 as? PaneHostView)?.focusedTerminal }.first, after: occasion,
        userActed: input.sawInput(in: window))
    }
  }

  /// `bar` is about to go (the Find bar closing): focus in it moves to the editor's text now, at once —
  /// never through the window itself. Focus anywhere else stays.
  static func leaveBar(_ bar: NSView?, in window: NSWindow?) {
    guard let window, let root = window.contentView else { return }
    KeyboardFocusReturn.apply(
      in: window, editor: descendants(of: root).first { $0 is HighlightingTextView }, sessionPane: nil,
      after: .barClosing(bar))
  }

  private static func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants(of:))
  }
}
