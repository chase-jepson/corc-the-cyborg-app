import Foundation

/// The set of files open in the editor at once, plus which one is active. An immutable value type:
/// every operation returns a NEW `EditorTabs`, never mutating the receiver, matching the coding-style
/// immutability rule and the value semantics the rest of the workspace core already uses.
///
/// Edit routing is the load-bearing guarantee. `applyingEdit(from:text:)` finds the tab whose URL
/// matches the editor's reported origin URL and routes the change through `EditorBuffer`'s fail-closed
/// `replacingFullText(from:with:)`. A change can only ever reach the buffer whose URL it is tagged
/// with — never the active tab by assumption, never a different tab. This is the multi-tab
/// continuation of the single-buffer write guard added on main.
public struct EditorTabs: Sendable, Equatable {
  /// Open tabs in display (left-to-right) order. URLs are unique — a file is open in at most one tab.
  public private(set) var buffers: [EditorBuffer]
  /// The URL of the active tab, or nil when no tab is open.
  public private(set) var activeURL: URL?

  public init() {
    self.buffers = []
    self.activeURL = nil
  }

  private init(buffers: [EditorBuffer], activeURL: URL?) {
    self.buffers = buffers
    self.activeURL = activeURL
  }

  public var isEmpty: Bool { buffers.isEmpty }

  /// The open tabs' URLs, in tab order.
  public var urls: [URL] { buffers.map(\.url) }

  /// The active buffer, if any.
  public var active: EditorBuffer? {
    guard let activeURL else { return nil }
    return buffers.first { $0.url == activeURL }
  }

  /// The open buffer for `url`, if that file is open.
  public func buffer(for url: URL) -> EditorBuffer? {
    buffers.first { $0.url == url }
  }

  /// True when any open tab has unsaved edits.
  public var hasDirtyTabs: Bool { buffers.contains { $0.isDirty } }

  /// Closes the tab for `url` only when it has no unsaved edits. A tab with unsaved edits stays open,
  /// so a trashed file never takes its unsaved text with it. A no-op when `url` is not open.
  public func closingIfClean(_ url: URL) -> EditorTabs {
    isDirty(url) ? self : closing(url)
  }

  /// True when the tab for `url` has unsaved edits. False when `url` is not open.
  public func isDirty(_ url: URL) -> Bool {
    buffer(for: url)?.isDirty ?? false
  }

  /// Opens `buffer` and makes it active. If a tab for the same URL is already open, the incoming
  /// buffer is IGNORED and the existing tab is re-activated — re-opening a file from the tree must
  /// never discard that tab's unsaved edits by resetting it to a freshly-read-from-disk buffer.
  public func opening(_ buffer: EditorBuffer) -> EditorTabs {
    if buffers.contains(where: { $0.url == buffer.url }) {
      return activating(buffer.url)
    }
    return EditorTabs(buffers: buffers + [buffer], activeURL: buffer.url)
  }

  /// Makes the tab for `url` active. A no-op when `url` is not open.
  public func activating(_ url: URL) -> EditorTabs {
    guard buffers.contains(where: { $0.url == url }) else { return self }
    return EditorTabs(buffers: buffers, activeURL: url)
  }

  /// Closes the tab for `url`. If it was the active tab, the right neighbor becomes active (or the
  /// left neighbor when the closed tab was last, or nothing when it was the only tab). A no-op when
  /// `url` is not open.
  public func closing(_ url: URL) -> EditorTabs {
    guard let index = buffers.firstIndex(where: { $0.url == url }) else { return self }
    var remaining = buffers
    remaining.remove(at: index)

    if activeURL != url {
      // Closing a background tab never changes which tab is active.
      return EditorTabs(buffers: remaining, activeURL: activeURL)
    }
    guard !remaining.isEmpty else {
      return EditorTabs(buffers: remaining, activeURL: nil)
    }
    // The tab that slid into the closed slot (the old right neighbor); clamp for a closed last tab.
    let newActiveIndex = Swift.min(index, remaining.count - 1)
    return EditorTabs(buffers: remaining, activeURL: remaining[newActiveIndex].url)
  }

  /// Applies a whole-buffer text change reported by the editor bound to `originURL`. The change is
  /// routed to the tab whose URL equals `originURL` and run through that buffer's fail-closed
  /// `replacingFullText` guard. If no open tab matches `originURL`, or the guard refuses the change
  /// (origin mismatch, or a non-UTF-8 buffer), nothing changes — the edit is dropped, never
  /// misrouted. Active-tab selection is never changed by an edit.
  public func applyingEdit(from originURL: URL, text: String) -> EditorTabs {
    guard let index = buffers.firstIndex(where: { $0.url == originURL }) else { return self }
    guard case .success(let updated) = buffers[index].replacingFullText(from: originURL, with: text)
    else { return self }
    var next = buffers
    next[index] = updated
    return EditorTabs(buffers: next, activeURL: activeURL)
  }

  /// Follows a rename or move of `old` — a file, or a folder holding open files — to `new`. Every open
  /// tab at or under `old` keeps its buffer, unsaved edits included, at the matching path under `new`;
  /// the active tab follows it. Other tabs are untouched.
  public func retargeting(movedFrom old: URL, to new: URL) -> EditorTabs {
    func movedURL(_ url: URL) -> URL? { MovedURL.url(url, movedFrom: old, to: new) }
    let moved = buffers.map { buffer in movedURL(buffer.url).map { buffer.retargeted(to: $0) } ?? buffer }
    return EditorTabs(buffers: moved, activeURL: activeURL.map { movedURL($0) ?? $0 })
  }

  /// Replaces the open buffer whose URL matches `buffer.url` (e.g. after a save advances its base, or
  /// a conflict is reconciled). A no-op when that URL is not open. Active-tab selection is preserved.
  public func replacing(_ buffer: EditorBuffer) -> EditorTabs {
    guard let index = buffers.firstIndex(where: { $0.url == buffer.url }) else { return self }
    var next = buffers
    next[index] = buffer
    return EditorTabs(buffers: next, activeURL: activeURL)
  }

  /// The tab for `url` holds `buffer` from now on: the same text, saved as another file (Save As). It
  /// keeps its place in the strip, and stays active if it was. A no-op when `url` is not open.
  func replacing(_ url: URL, with buffer: EditorBuffer) -> EditorTabs {
    guard let index = buffers.firstIndex(where: { $0.url == url }) else { return self }
    var next = buffers
    next[index] = buffer
    return EditorTabs(buffers: next, activeURL: activeURL == url ? buffer.url : activeURL)
  }
}
