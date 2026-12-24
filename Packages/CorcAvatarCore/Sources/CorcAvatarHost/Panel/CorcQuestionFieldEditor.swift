import AppKit

/// The public field-editor seam for the question field alone. Native NSTextView still owns selection, undo, and IME.
final class CorcQuestionFieldEditor: NSTextView {
  var onInputChange: ((NSTextView) -> Void)?

  /// AppKit does not send controlTextDidChange for every marked-text update. Report the editor's actual
  /// composition state at its native input boundary so the bubble can keep a marked-only question open.
  private func reportInputState() {
    onInputChange?(self)
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    reportInputState()
  }

  override func unmarkText() {
    super.unmarkText()
    reportInputState()
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    super.insertText(string, replacementRange: replacementRange)
    reportInputState()
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isFieldEditor = true
    isRichText = false
    allowsUndo = true
  }

  override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
    super.init(frame: frameRect, textContainer: container)
    isFieldEditor = true
    isRichText = false
    allowsUndo = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { window?.parent != nil }
  override func mouseDown(with event: NSEvent) {
    if window?.parent != nil { NSApp.preventWindowOrdering() }
    super.mouseDown(with: event)
  }
}
