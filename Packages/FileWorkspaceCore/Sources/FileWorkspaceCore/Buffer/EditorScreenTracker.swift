import Foundation

/// Decides when the editor's text view must adopt the active buffer's text wholesale.
///
/// Normally the text view is where the buffer's text comes from: it reports its text on every change,
/// and styling only recolors what is on screen. When something else replaces the buffer's text —
/// Reload From Disk, Merge, a clean tab following the disk — the text view still holds the old text,
/// and the next keystroke would report that old text back as an edit, silently undoing the
/// replacement. So this compares the active buffer's text with the text the screen is known to hold,
/// and moves `generation` when they differ. `CodeEditorView` adopts the buffer's text on each move.
///
/// A keystroke never moves it: the screen reports its text before the buffer takes it, so the two
/// agree. Switching to another file never moves it either: each file gets a fresh text view built from
/// its buffer.
public struct EditorScreenTracker: Sendable, Equatable {
  public private(set) var generation = 0
  private var shown: Shown?

  private struct Shown: Sendable, Equatable {
    let url: URL
    let text: String
  }

  public init() {}

  /// The text the screen holds, or must adopt, for the active buffer.
  public var expectedText: String? { shown?.text }

  /// The editor bound to `url` holds `text` (it reported a change, or a composition ended).
  public mutating func screenReported(_ text: String, for url: URL) {
    shown = Shown(url: url, text: text)
  }

  /// Call after every change to the open tabs, with the active buffer's URL and text (nil when no tab
  /// is active). Afterwards the screen holds that text — adopted when `generation` moved.
  public mutating func sync(activeURL: URL?, activeText: String?) {
    guard let activeURL, let activeText else {
      shown = nil
      return
    }
    // Byte comparison: String equality treats two Unicode normalization forms as equal, so a change
    // that only renormalized the text would go unnoticed and the next keystroke would undo it.
    if let shown, shown.url == activeURL, !shown.text.utf8.elementsEqual(activeText.utf8) {
      generation += 1
    }
    shown = Shown(url: activeURL, text: activeText)
  }
}
