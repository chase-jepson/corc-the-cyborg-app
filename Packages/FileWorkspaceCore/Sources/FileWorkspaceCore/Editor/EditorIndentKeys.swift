import AppKit

/// Tab, Shift-Tab and Return in the editor's text, answered from the text view's delegate
/// (`textView(_:doCommandBy:)`) with `EditorIndentation`'s rules. Each change goes through the text
/// view's own change path, so undo and the model's text report see it like typing. A key held by an
/// input method's composition, or in a read-only view, is left to AppKit.
public enum EditorIndentKeys {
  /// True when `selector` was Tab, Shift-Tab or Return and the text view took it.
  @MainActor
  public static func handle(_ selector: Selector, in textView: NSTextView, style: EditorIndentStyle) -> Bool {
    guard textView.isEditable, !textView.hasMarkedText() else { return false }
    let text = textView.string
    let selection = textView.selectedRange()
    switch selector {
    case #selector(NSResponder.insertTab(_:)):
      return apply(EditorIndentation.tab(in: text, selection: selection, style: style), to: textView)
    case #selector(NSResponder.insertBacktab(_:)):
      return apply(EditorIndentation.backtab(in: text, selection: selection, style: style), to: textView)
    case #selector(NSResponder.insertNewline(_:)):
      let insert = EditorIndentation.newline(in: text, selection: selection)
      let edit = EditorIndentation.Edit(
        range: selection, replacement: insert,
        selection: NSRange(location: selection.location + insert.utf16.count, length: 0))
      return apply(edit, to: textView)
    default:
      return false
    }
  }

  @MainActor
  private static func apply(_ edit: EditorIndentation.Edit, to textView: NSTextView) -> Bool {
    // Shift-Tab on a line with nothing to remove: no change, so no empty undo step and no dirty file.
    if (textView.string as NSString).substring(with: edit.range) == edit.replacement {
      textView.setSelectedRange(edit.selection)
      return true
    }
    guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return true }
    textView.replaceCharacters(in: edit.range, with: edit.replacement)
    textView.didChangeText()
    textView.setSelectedRange(edit.selection)
    return true
  }
}
