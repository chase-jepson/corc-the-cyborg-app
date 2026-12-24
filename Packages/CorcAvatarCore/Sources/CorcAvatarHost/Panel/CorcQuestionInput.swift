import AppKit

/// The editable question and its native field editor. The view owns draft state; this control reports only
/// committed text and keeps AppKit in charge of selection, paste, undo and input-method composition.
@MainActor
public final class CorcQuestionInput: NSTextField, NSTextFieldDelegate {
  public static let prompt = "Ask Corc a question"

  public var onFocus: (Bool) -> Void = { _ in }
  public var onChange: (String) -> Void = { _ in }
  /// Marked IME text is still in the editor, but must not enter the committed draft.
  public var onCompositionChange: (Bool) -> Void = { _ in }
  public var onSubmit: (String) -> Bool = { _ in false }
  public var onEscape: () -> Void = {}

  private var isEditingInKeyWindow = false

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    delegate = self
    isEditable = true
    isSelectable = true
    isEnabled = true
    isBezeled = true
    bezelStyle = .roundedBezel
    placeholderString = Self.prompt
    setAccessibilityLabel(Self.prompt)
    setAccessibilityRole(.textField)
    contentType = CorcQuestionField.contentType
    identifier = CorcQuestionField.editorIdentifier
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
    center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    guard let window else { setEditingInKeyWindow(false); return }
    center.addObserver(self, selector: #selector(windowKeyDidChange(_:)), name: NSWindow.didBecomeKeyNotification, object: window)
    center.addObserver(self, selector: #selector(windowKeyDidChange(_:)), name: NSWindow.didResignKeyNotification, object: window)
    setEditingInKeyWindow(window.isKeyWindow && currentEditor() != nil)
  }

  @objc private func windowKeyDidChange(_ notification: Notification) {
    setEditingInKeyWindow(notification.name == NSWindow.didBecomeKeyNotification && currentEditor() != nil)
  }

  private func setEditingInKeyWindow(_ focused: Bool) {
    guard focused != isEditingInKeyWindow else { return }
    isEditingInKeyWindow = focused
    onFocus(focused)
  }

  public override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    // AppKit can install the field editor without sending controlTextDidBeginEditing, notably when the
    // nonactivating panel was already key. The editor is ready when NSTextField returns here.
    if became { setEditingInKeyWindow(window?.isKeyWindow == true && currentEditor() != nil) }
    return became
  }

  /// SwiftUI can update while AppKit is editing. The field editor remains the authority until editing ends.
  public func synchronize(draft: String) {
    if let editor = currentEditor(), window?.firstResponder === editor { return }
    if stringValue != draft { stringValue = draft }
  }

  public func controlTextDidBeginEditing(_ obj: Notification) {
    setEditingInKeyWindow(window?.isKeyWindow == true)
  }

  public func controlTextDidEndEditing(_ obj: Notification) { setEditingInKeyWindow(false) }

  public func controlTextDidChange(_ obj: Notification) {
    guard let editor = currentEditor() as? NSTextView else { return }
    editorInputChanged(editor)
  }

  func editorInputChanged(_ editor: NSTextView) {
    let isComposing = editor.hasMarkedText()
    onCompositionChange(isComposing)
    guard !isComposing else { return }
    onChange(editor.string)
  }

  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.insertNewline(_:)) {
      if let event = (window as? CorcPanelWindow)?.dispatchedQuestionKey,
        !CorcPanelWindow.questionModifiers(event).isEmpty { return false }
      if textView.hasMarkedText() { return false }
      let text = textView.string
      // A rejected submit, including a snapshot or whitespace-only draft, leaves the native edit intact.
      if onSubmit(text) {
        textView.string = ""
        textView.selectedRange = NSRange(location: 0, length: 0)
        stringValue = ""
        // This field editor is reused for the next question. Its previous edit must not be undoable there.
        textView.undoManager?.removeAllActions()
      }
      return true
    }
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      let panel = window as? CorcPanelWindow
      let event = panel?.dispatchedQuestionKey
      if let event, !CorcPanelWindow.questionModifiers(event).isEmpty { return false }
      if textView.hasMarkedText() { return false }
      if let panel, let event, event.type == .keyDown, event.keyCode == 53, event.windowNumber == panel.windowNumber,
        control === self, currentEditor() === textView, panel.firstResponder === textView {
        panel.closeQuestionWithEscape(onEscape)
      } else {
        onEscape()
      }
      return true
    }
    return false
  }

  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  public override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { window?.parent != nil }
  public override func mouseDown(with event: NSEvent) {
    if window?.parent != nil { NSApp.preventWindowOrdering() }
    super.mouseDown(with: event)
  }
}
