import AppKit

/// An `NSTextView` that says when an input method's composition ends, however it ends. A commit
/// (`insertText`) posts a text change, but a cancel — `setMarkedText` with an empty string, or
/// `unmarkText` — posts none, even when the composition had replaced a selection that is now gone.
/// `EditorTextSync` listens, so the model learns the text on screen and a style skipped while
/// composing gets applied.
open class CompositionTrackingTextView: NSTextView {
  public var onCompositionEnd: (() -> Void)?

  open override func setMarkedText(
    _ string: Any, selectedRange: NSRange, replacementRange: NSRange
  ) {
    let wasComposing = hasMarkedText()
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    if wasComposing, !hasMarkedText() { onCompositionEnd?() }
  }

  open override func unmarkText() {
    let wasComposing = hasMarkedText()
    super.unmarkText()
    if wasComposing, !hasMarkedText() { onCompositionEnd?() }
  }
}
