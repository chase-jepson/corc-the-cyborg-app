import AppKit
import SwiftUI

/// Owner ruling R31 (2026-10-03): a click on a file in the Files tree puts typing in its text, so the
/// user can type at once, as after Quick Open or a tab click (`.treeFileClicked`). Every click counts,
/// whether or not it changes the tree's selection: a click on the row of the file already shown, and
/// the second click of a double-click, hand typing to it too (corc2 ruling). A folder never moves
/// typing. Neither does the keyboard: the arrow keys go through the tree and open each file they
/// reach, and typing stays in the tree so the next arrow key moves on.
///
/// Each row carries a `TreeRowMark` behind its label: the file it opens, if any. The watch sees each
/// press of the main mouse button before the window acts on it, and reads the mark of the row under
/// it. A click on the file already shown hands typing on as soon as the press has gone to the window; a
/// click on another file waits until the tree's selection change has opened it (`clickOpened`). So
/// each click hands typing on once. A key press, or another click, forgets a click still waiting.
@MainActor
public final class TreeRowClicks {
  /// What a click on a row does to typing.
  enum Handoff: Equatable {
    /// The row's file is the one shown: typing goes to it now.
    case now
    /// The row's file opens when the tree's selection moves to it: typing follows then.
    case whenOpened
    /// A folder, or anything else that does not open: typing stays where it is.
    case none
  }

  /// The events the watch reads.
  static let presses: NSEvent.EventTypeMask = [.leftMouseDown, .keyDown]

  /// Removed by `stop`, or when the watch goes.
  nonisolated(unsafe) private var monitor: Any?
  /// The file a click chose, until the selection change that opens it.
  private var waiting: URL?
  private var shown: (@MainActor () -> URL?)?
  private var handOff: (@MainActor () -> Void)?

  /// Does nothing until `start`, so a view may build one on every update.
  public init() {}

  deinit {
    if let monitor {
      NSEvent.removeMonitor(monitor)
    }
  }

  /// What a click on a row marked `clicked` does while the editor shows `shown`.
  static func handoff(clicked: URL?, shown: URL?) -> Handoff {
    guard let clicked else { return .none }
    return clicked == shown ? .now : .whenOpened
  }

  /// AppKit gives a press in `window` to its views: no sheet is on it (Quick Open, Go to Line, an alert,
  /// a save question) and no window is modal. A press it refuses chooses no file (review LOW-3).
  static func takesPresses(_ window: NSWindow?, modal: NSWindow?) -> Bool {
    window?.attachedSheet == nil && modal == nil
  }

  /// Begins watching every press the app dispatches. `shown`: the file the editor shows now.
  /// `handOff`: hands typing to that file. Starting again replaces both.
  public func start(shown: @escaping @MainActor () -> URL?, handOff: @escaping @MainActor () -> Void) {
    stop()
    self.shown = shown
    self.handOff = handOff
    monitor = NSEvent.addLocalMonitorForEvents(matching: Self.presses, handler: Self.reader(for: self))
  }

  /// The monitor's handler: `watch` reads the press, and the same event goes on to the window
  /// unchanged (review LOW-1). A watch that is gone reads nothing.
  static func reader(for watch: TreeRowClicks) -> (NSEvent) -> NSEvent? {
    { [weak watch] event in
      watch?.note(event)
      return event
    }
  }

  /// Ends the watch.
  public func stop() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
    }
    monitor = nil
    shown = nil
    handOff = nil
    waiting = nil
  }

  /// The tree's selection moved to `url` and opened it: true, once, when a click on its row did it.
  public func clickOpened(_ url: URL) -> Bool {
    defer { waiting = nil }
    return waiting == url
  }

  /// A press, before the window acts on it. A ⌃-click opens the row's menu: it is not a click on the
  /// file. Nor is a press AppKit refuses while a sheet or a modal window is up. The hand-off runs once
  /// the press has gone to the window, so a `WindowInputWatch` it starts never counts this press as the
  /// user acting.
  func note(_ event: NSEvent) {
    waiting = nil
    guard Self.takesPresses(event.window, modal: NSApp.modalWindow) else { return }
    guard event.type == .leftMouseDown, !event.modifierFlags.contains(.control) else { return }
    let clicked = file(clickedBy: event)
    switch Self.handoff(clicked: clicked, shown: shown?()) {
    case .now:
      Task { @MainActor [handOff] in handOff?() }
    case .whenOpened:
      waiting = clicked
    case .none:
      break
    }
  }

  /// The file of this tree's row under `event`, found as the window finds the view a press goes to: the
  /// row (AppKit's `NSTableRowView`) around that view holds the row's mark. Nil off the rows, on a
  /// folder, and on another tree's row.
  func file(clickedBy event: NSEvent) -> URL? {
    guard let window = event.window, let frame = window.contentView?.superview ?? window.contentView,
      let hit = frame.hitTest(event.locationInWindow),
      let row = sequence(first: hit, next: \.superview).first(where: { $0 is NSTableRowView })
    else { return nil }
    return Self.marks(in: row).first { $0.clicks === self }?.file
  }

  private static func marks(in view: NSView) -> [TreeRowMark] {
    (view as? TreeRowMark).map { [$0] } ?? view.subviews.flatMap(marks(in:))
  }
}

/// The AppKit stand-in behind a tree row's label (`TreeRowClicks`): the file the row opens, or nil. It
/// takes no click and is not read by VoiceOver.
public final class TreeRowMark: NSView {
  public internal(set) var file: URL?
  weak var clicks: TreeRowClicks?

  override public func hitTest(_ point: NSPoint) -> NSView? { nil }

  override public func isAccessibilityElement() -> Bool { false }
}

private struct TreeRowMarkView: NSViewRepresentable {
  let file: URL?
  let clicks: TreeRowClicks

  func makeNSView(context: Context) -> TreeRowMark {
    TreeRowMark()
  }

  func updateNSView(_ mark: TreeRowMark, context: Context) {
    mark.file = file
    mark.clicks = clicks
  }
}

extension View {
  /// Marks a row of a tree that `clicks` watches: `file` is what the row opens, nil for a folder or
  /// anything that does not open. The mark is out of hit testing, so a press goes where it went before
  /// (measured: the same view at every point of a row).
  public func treeRowMark(_ file: URL?, clicks: TreeRowClicks) -> some View {
    background(
      TreeRowMarkView(file: file, clicks: clicks)
        .allowsHitTesting(false)
        .accessibilityHidden(true))
  }
}
