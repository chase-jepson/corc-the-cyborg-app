import AppKit

/// Esc in the editor's text closes the Find bar while it is open, as in VS Code (corc ruling,
/// 2026-10-02). It is answered by the text view's delegate (`textView(_:doCommandBy:)`), never by a
/// window-wide key: Esc in a terminal must still reach the agent there. Everything else Esc does in the
/// text is left alone: while an input method is composing, the key is the input method's; with the bar
/// closed, Esc does what it always did. Typing stays in the text.
public enum EditorEscapeKey {
  /// For `NSTextViewDelegate.textView(_:doCommandBy:)`: true when `selector` is Esc's and
  /// `closeFindBar` closed an open Find bar (it returns false when the bar is closed).
  @MainActor
  public static func handle(_ selector: Selector, in textView: NSTextView, closeFindBar: () -> Bool) -> Bool {
    guard selector == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText() else { return false }
    return closeFindBar()
  }
}
