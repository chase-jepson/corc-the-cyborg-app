import AppKit

/// Ends the text view's typing-undo coalescing at each save, so ⌘Z after a save undoes only what was
/// typed since. Without it, "AAA", ⌘S, "BBB", ⌘Z removes "AAABBB" — typing coalesces across the save.
/// The editor's model counts successful saves of the buffer on screen; this acts when the count moves.
@MainActor
public final class SaveUndoBoundary {
  private var seenSaveCount: Int

  public init(saveCount: Int) {
    seenSaveCount = saveCount
  }

  public func update(saveCount: Int, textView: NSTextView) {
    guard saveCount != seenSaveCount else { return }
    seenSaveCount = saveCount
    textView.breakUndoCoalescing()
  }
}
