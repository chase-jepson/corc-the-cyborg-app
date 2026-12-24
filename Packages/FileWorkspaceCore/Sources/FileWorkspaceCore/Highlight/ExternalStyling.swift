import AppKit

/// Puts a styled representation computed elsewhere (the plain seed, or a highlight result landing)
/// onto the editor's text view. The bytes on screen are the user's; styling only ever recolors them.
@MainActor
public enum ExternalStyling {
  /// Applies `styled` without disturbing the cursor/selection, and returns whether it did. It is
  /// skipped — the next highlight applies instead — when:
  /// - an input method is composing (marked text). Replacing the storage commits the half-typed
  ///   characters, and the composition then lands beside them ("abcにほ日本" for "abc日本"). When the
  ///   composition ends, `EditorTextSync` applies the latest style; a commit also schedules a fresh
  ///   highlight;
  /// - the text view's text no longer matches what `styled` was computed from: the user kept typing
  ///   past it;
  /// - nothing would change.
  ///
  /// A result computed for the other appearance never gets here: `EditorHighlightController` drops it,
  /// since it knows the style each result was computed for.
  @discardableResult
  public static func apply(_ styled: NSAttributedString, to textView: NSTextView) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    // Bytes, not String equality: a styled string in another Unicode normalization form would replace
    // the user's characters with different bytes.
    guard textView.string.utf8.elementsEqual(styled.string.utf8) else { return false }
    guard textView.attributedString() != styled else { return false }
    let ranges = textView.selectedRanges
    textView.textStorage?.setAttributedString(styled)
    textView.selectedRanges = ranges
    return true
  }
}
