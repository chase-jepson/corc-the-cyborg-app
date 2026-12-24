import AppKit

/// Where typing goes after a project switch, after Quick Open or Go to Line closes (QA pass 5 B3), after
/// an editor tab is clicked (QA pass 6 BUG-3), or after a file in the Files tree is clicked (owner ruling
/// R31). Each could leave the window itself as first responder, so typed keys were dropped until a
/// click. The rule, as in VS Code: the editor's text when an editor tab is shown, else the focused
/// session pane's terminal. A sheet closed with nothing done gives focus back to where it was instead.
///
/// It never takes focus from a view the user chose (review MED-1). Only lost focus moves: the window
/// itself holds it, or a view that is gone, hidden or folded. A field being typed in keeps it, as does
/// any other shown view — except where the app, not the user, put focus (`placedByApp`), or the user
/// chose the editor by clicking its tab or a file in the tree, and the user has pressed no key or mouse
/// button in the window since (review LOW-A).
@MainActor
public enum KeyboardFocusReturn {
  /// What just happened in the window.
  public enum Occasion {
    /// The window's project changed.
    case projectSwitch
    /// Quick Open opened a file, or Go to Line jumped to a line: typing goes to the editor.
    case sheetCommitted(origin: FocusOrigin)
    /// Quick Open or Go to Line closed with nothing done: typing goes back to `origin`, where it was
    /// when the sheet opened, if that is still shown.
    case sheetCancelled(origin: FocusOrigin)
    /// An editor tab was clicked: typing goes to its text, as in Xcode and VS Code — from wherever it
    /// was. Never to a session.
    case tabChosen
    /// A file in the Files tree was clicked: it is shown, and typing goes to its text, as after a tab
    /// click — from wherever it was, the tree included (owner ruling R31). Never to a session. An arrow
    /// key in the tree is not this (`TreeRowClicks`).
    case treeFileClicked
    /// An editor tab closed (⌘W, its ×, Window ▸ Close Tab). If it took focus with it, typing goes to
    /// the tab shown next (QA pass 6 review L5). Only lost focus moves. With no tab left it stays where it
    /// is, never on a session: ⌘W is often pressed again, and that or a stray key would reach the agent
    /// (corc2 ruling).
    case tabClosed
    /// A bar is about to go (the Find bar's Esc or ×). If focus is in it — its field, or one of its
    /// buttons with Full Keyboard Access — or nowhere, it goes to the editor's text now, while the bar
    /// is still there, so the window itself never keeps it. Focus anywhere else stays where it is.
    case barClosing(NSView?)
  }

  /// `editor` when it is shown, else `sessionPane` when it is shown; nil when neither is.
  public static func target(editor: NSView?, sessionPane: NSView?) -> NSView? {
    [editor, sessionPane].compactMap { $0 }.first(where: isShown)
  }

  /// Moves focus in `window` after `occasion`. False, with focus left where it is, when focus is the
  /// user's, there is nowhere shown in `window` to put it, or the view refuses. `userActed`: a key or a
  /// mouse button was pressed in `window` since `occasion` began (`WindowInputWatch`), so a shown view
  /// that has focus may be one the user clicked or typed in. Lost focus still moves: those keys went
  /// nowhere.
  @discardableResult
  public static func apply(
    in window: NSWindow, editor: NSView?, sessionPane: NSView?, after occasion: Occasion, userActed: Bool = false
  ) -> Bool {
    let held = window.firstResponder
    if !isLost(held, in: window) {
      guard !userActed, movable(held, sessionPane: sessionPane, after: occasion) else { return false }
    }
    let next: NSView?
    switch occasion {
    case .projectSwitch, .sheetCommitted:
      next = target(editor: editor, sessionPane: sessionPane)
    case .sheetCancelled(let origin):
      next = origin.view
    case .tabChosen, .treeFileClicked, .tabClosed, .barClosing:
      next = editor
    }
    guard let next, next.window === window, isShown(next), window.makeFirstResponder(next) else { return false }
    if case .sheetCancelled(let origin) = occasion {
      origin.restoreFieldSelection(in: window)
    }
    return true
  }

  /// In a window, not hidden, with room on screen: a folded editor keeps its views, at zero height.
  static func isShown(_ view: NSView) -> Bool {
    view.window != nil && !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty
  }

  /// No view of `window` that is shown has focus: the window itself (or nothing) holds it, or a view
  /// that left the window, is hidden or is folded.
  static func isLost(_ held: NSResponder?, in window: NSWindow) -> Bool {
    guard let held, held !== window else { return true }
    guard let view = held as? NSView else { return false }
    return view.window !== window || !isShown(view)
  }

  /// Focus on a shown view that may move after `occasion`: the app put it there (`placedByApp`), or the
  /// user has just chosen the editor by clicking its tab or a file in the tree.
  private static func movable(_ held: NSResponder?, sessionPane: NSView?, after occasion: Occasion) -> Bool {
    switch occasion {
    case .tabChosen, .treeFileClicked:
      return true
    default:
      return placedByApp(held, sessionPane: sessionPane, after: occasion)
    }
  }

  /// Focus on a shown view that the app put there, so it may move: after a switch, the session's
  /// terminal (the new grid's focused terminal takes focus as the grid is built, `GridTerminalFocus`,
  /// and an open file still wins — owner ruling, QA pass 5 B3); after a sheet opened a file or jumped,
  /// the view that had focus when it opened (the sheet gave it back); a control of the bar that is
  /// closing. A field given back has the window's shared field editor as first responder, never the
  /// field itself (review LOW-B).
  private static func placedByApp(_ held: NSResponder?, sessionPane: NSView?, after occasion: Occasion) -> Bool {
    switch occasion {
    case .projectSwitch:
      return held === sessionPane
    case .sheetCommitted(let origin):
      guard let origin = origin.view else { return false }
      return held === origin || field(editedBy: held) === origin
    case .barClosing(let bar):
      guard let bar else { return false }
      return isIn(bar, held)
    case .sheetCancelled, .tabChosen, .treeFileClicked, .tabClosed:
      return false
    }
  }

  /// `held` — or the field it edits — sits inside `bar` in the bar's window: the bar's own field or one
  /// of its buttons (Full Keyboard Access gives each SwiftUI button a key view in its place). Judged by
  /// the part of the view that shows: a terminal scrolled mostly out of the grid can have its whole
  /// frame's center inside the bar (review round 2 LOW-1). The part that shows is cut to the view's own
  /// bounds: a view that does not clip reports its clipping ancestor's visible area (measured: a grid
  /// cell, and a button's key view, which reports the whole hosting view's).
  static func isIn(_ bar: NSView, _ held: NSResponder?) -> Bool {
    guard let view = field(editedBy: held) ?? held as? NSView, let window = bar.window, view.window === window
    else { return false }
    let shown = view.visibleRect.intersection(view.bounds)
    guard !shown.isEmpty else { return false }
    let frame = view.convert(shown, to: nil)
    return bar.convert(bar.bounds, to: nil).contains(NSPoint(x: frame.midX, y: frame.midY))
  }

  /// The field that `responder` edits when it is a window's shared field editor, else nil.
  static func field(editedBy responder: NSResponder?) -> NSView? {
    guard let fieldEditor = responder as? NSTextView, fieldEditor.isFieldEditor else { return nil }
    return fieldEditor.delegate as? NSView
  }
}

/// The view that had keyboard focus at one moment (`KeyboardFocusReturn`), held weakly. A field being
/// typed in is held as the field: its first responder is the window's shared field editor, which every
/// field uses in turn.
public struct FocusOrigin {
  weak var view: NSView?
  /// A field's selection or insertion point at that moment. A field selects all its text when it takes
  /// focus again, so the next key would replace the whole query (review LOW-C).
  private var fieldSelection: NSRange?

  /// No view.
  public init() {}

  /// The view that has focus in `window` now; none when the window itself holds it.
  @MainActor
  public init(capturing window: NSWindow?) {
    let held = window?.firstResponder
    if let field = KeyboardFocusReturn.field(editedBy: held), let fieldEditor = held as? NSTextView {
      view = field
      fieldSelection = fieldEditor.selectedRange()
    } else {
      view = held as? NSView
    }
  }

  /// Puts back the field's selection once the field has focus again in `window`. AppKit keeps it inside
  /// the field's text as it is now: past the end, the caret goes to the end (measured, and pinned by a
  /// test).
  @MainActor
  func restoreFieldSelection(in window: NSWindow) {
    guard let fieldSelection, let view, let fieldEditor = window.firstResponder as? NSTextView,
      KeyboardFocusReturn.field(editedBy: fieldEditor) === view
    else { return }
    fieldEditor.setSelectedRange(fieldSelection)
  }
}
