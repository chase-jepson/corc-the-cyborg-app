import AppKit

/// A plain click on the empty last line — the one after a trailing line break — or anywhere below it
/// puts the caret at the end of the text, as TextEdit and Xcode do (QA pass 6 BUG-1). In the app,
/// AppKit left the caret on the line above at the click's column, so typed text landed mid-word. An
/// off-screen text view gets the end right, so this is applied after AppKit's own click handling
/// (`HighlightingTextView.mouseDown`) and changes nothing when AppKit already put the caret there.
public enum EmptyLastLineClick {
  /// The caret a click at `point` (in `textView`'s coordinates) should leave, once AppKit has handled
  /// it; nil when AppKit's selection stands. Only a plain single click that left a caret is corrected:
  /// shift-, ⌘- and ⌥-clicks, double clicks, drags and clicks during an input method's composition keep
  /// theirs. And only when the text ends with a line break and `point` is below its last line of text:
  /// without that break there is no empty line, and AppKit's column on the last line is right.
  ///
  /// The checks that need no layout come first. The live misplacement leaves the caret on the last line
  /// of text, which is then on screen and laid out; any other caret returns before `layOut`, so a click
  /// in a large file never lays the whole file out (review L6: 0.6 s for 3.6 M characters).
  @MainActor
  public static func caret(
    afterClickAt point: NSPoint, in textView: NSTextView, clickCount: Int, modifiers: NSEvent.ModifierFlags,
    layOut: (NSLayoutManager, NSTextContainer) -> Void = { $0.ensureLayout(for: $1) }
  ) -> Int? {
    let held = modifiers.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
    guard clickCount == 1, held.isEmpty, !textView.hasMarkedText() else { return nil }
    let selection = textView.selectedRange()
    let text = textView.string as NSString
    let length = text.length
    guard selection.length == 0, selection.location != length, endsWithLineBreak(text) else { return nil }
    let lastLineStart = text.lineRange(for: NSRange(location: length - 1, length: 0)).location
    guard selection.location >= lastLineStart else { return nil }
    guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return nil }
    layOut(layoutManager, container)
    guard layoutManager.numberOfGlyphs > 0 else { return nil }
    // The last glyph is the trailing break, on the last row of text.
    let lastRow = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil)
    guard point.y >= lastRow.maxY + textView.textContainerOrigin.y else { return nil }
    return length
  }

  private static func endsWithLineBreak(_ text: NSString) -> Bool {
    guard text.length > 0 else { return false }
    let last = text.character(at: text.length - 1)
    return [0x0A, 0x0D, 0x85, 0x2028, 0x2029].contains(last)
  }
}
