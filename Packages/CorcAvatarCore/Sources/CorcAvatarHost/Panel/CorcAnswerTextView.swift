import AppKit

/// Selectable answer words. Clicking them keeps the panel's existing click-through behavior; keyboard traversal
/// follows AppKit's key-view loop, and Escape closes the question part through the panel.
public final class CorcAnswerTextView: NSTextView {
  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  public override var needsPanelToBecomeKey: Bool { false }
  public override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { window?.parent != nil }
  public override func mouseDown(with event: NSEvent) {
    if window?.parent != nil { NSApp.preventWindowOrdering() }
    super.mouseDown(with: event)
  }
  public override func rightMouseDown(with event: NSEvent) {
    if window?.parent != nil { NSApp.preventWindowOrdering() }
    super.rightMouseDown(with: event)
  }
  public override func insertTab(_ sender: Any?) { window?.selectNextKeyView(sender) }
  public override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(sender) }
  public override func cancelOperation(_ sender: Any?) {
    if let panel = window as? CorcPanelWindow {
      if let event = panel.dispatchedQuestionKey, !CorcPanelWindow.questionModifiers(event).isEmpty { return }
      panel.escapeFromBubble()
    } else { super.cancelOperation(sender) }
  }
}
