import AppKit
import XCTest

@testable import CommandOSShell

/// QA pass 5 B3: after ⌃⌘1–9 or Quick Open the window itself had keyboard focus, so typed keys were
/// dropped until a click. Focus goes to the editor's text when an editor tab is shown, else to the
/// focused session pane's terminal. Review MED-1: it never takes focus from a view the user chose. An
/// off-screen window that is never shown.
@MainActor
final class KeyboardFocusReturnTests: XCTestCase {
  private var window: NSWindow!
  private var editorScroll: NSScrollView!
  private var editor: NSTextView!
  private var terminal: Terminal!
  private var field: NSTextField!
  private var tree: Terminal!

  /// A stand-in for SwiftTerm's view (and, as `tree`, for any other view that takes keyboard focus).
  final class Terminal: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    window.contentView = content
    terminal = Terminal(frame: NSRect(x: 0, y: 300, width: 600, height: 260))
    content.addSubview(terminal)
    field = NSTextField(frame: NSRect(x: 0, y: 570, width: 200, height: 24))
    content.addSubview(field)
    tree = Terminal(frame: NSRect(x: 600, y: 300, width: 200, height: 260))
    content.addSubview(tree)
    editorScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    editorScroll.documentView = editor
    content.addSubview(editorScroll)
    window.makeFirstResponder(nil)
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    try await super.tearDown()
  }

  private func apply(after occasion: KeyboardFocusReturn.Occasion, userActed: Bool = false) -> Bool {
    KeyboardFocusReturn.apply(
      in: window, editor: editor, sessionPane: terminal, after: occasion, userActed: userActed)
  }

  /// The window's field editor, while a field has focus.
  private var fieldEditor: NSTextView? {
    (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil }
  }

  /// The field the window's shared field editor is editing, while that editor has focus.
  private var fieldBeingTypedIn: NSView? {
    guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
    return editor.delegate as? NSView
  }

  // MARK: - Where lost focus goes

  func testTheShownEditorTakesFocus() {
    XCTAssertTrue(apply(after: .projectSwitch))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// No tab open: the editor is folded to zero height, so the focused session takes focus.
  func testAFoldedEditorLeavesFocusToTheSession() {
    editorScroll.frame.size.height = 0

    XCTAssertTrue(apply(after: .projectSwitch))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  func testAHiddenEditorLeavesFocusToTheSession() {
    editorScroll.isHidden = true

    _ = apply(after: .projectSwitch)
    XCTAssertTrue(window.firstResponder === terminal)
  }

  func testWithNoEditorTheSessionTakesFocus() {
    KeyboardFocusReturn.apply(in: window, editor: nil, sessionPane: terminal, after: .projectSwitch)
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// No editor and no session: focus stays where it is.
  func testWithNeitherFocusIsLeftAlone() {
    XCTAssertFalse(KeyboardFocusReturn.apply(in: window, editor: nil, sessionPane: nil, after: .projectSwitch))
    XCTAssertTrue(window.firstResponder === window)
  }

  /// A view from another window is never made this window's first responder.
  func testAViewInAnotherWindowIsNotUsed() {
    let other = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 200, height: 200), styleMask: [.titled], backing: .buffered,
      defer: false)
    other.isReleasedWhenClosed = false
    defer { other.close() }
    let elsewhere = Terminal(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    other.contentView?.addSubview(elsewhere)

    XCTAssertFalse(
      KeyboardFocusReturn.apply(in: window, editor: nil, sessionPane: elsewhere, after: .projectSwitch))
    XCTAssertTrue(window.firstResponder === window)
  }

  /// Focus on a view that is no longer shown — here the editor, folded when its last tab closed — is
  /// lost, so it still returns.
  func testFocusOnAFoldedViewIsLostAndReturns() {
    window.makeFirstResponder(editor)
    editorScroll.frame.size.height = 0

    XCTAssertTrue(apply(after: .projectSwitch))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  // MARK: - Review MED-1: focus the user chose is kept

  /// ⌘F or ⇧⌘F pressed while the switch settles: the find or search field keeps the typing.
  func testAFieldBeingTypedInKeepsFocusAfterASwitch() {
    XCTAssertTrue(window.makeFirstResponder(field))

    XCTAssertFalse(apply(after: .projectSwitch))
    XCTAssertTrue(fieldBeingTypedIn === field)
  }

  /// The same, after Quick Open opened a file.
  func testAFieldBeingTypedInKeepsFocusAfterQuickOpenOpensAFile() {
    window.makeFirstResponder(terminal)
    let origin = FocusOrigin(capturing: window)
    XCTAssertTrue(window.makeFirstResponder(field))

    XCTAssertFalse(apply(after: .sheetCommitted(origin: origin)))
    XCTAssertTrue(fieldBeingTypedIn === field)
  }

  /// Any other shown view the user focused keeps focus after a switch.
  func testAnotherShownViewKeepsFocusAfterASwitch() {
    window.makeFirstResponder(tree)

    XCTAssertFalse(apply(after: .projectSwitch))
    XCTAssertTrue(window.firstResponder === tree)
  }

  /// A session's terminal had focus; ⌘P then Esc (or ⌘L then Esc). Typing stays in the session, never
  /// in the open file.
  func testAFocusedTerminalKeepsFocusWhenQuickOpenIsCancelled() {
    window.makeFirstResponder(terminal)
    let origin = FocusOrigin(capturing: window)

    XCTAssertFalse(apply(after: .sheetCancelled(origin: origin)))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// The sheet left the window itself holding focus: Esc gives it back to where it was, not the editor.
  func testCancellingReturnsLostFocusToWhereItWas() {
    window.makeFirstResponder(terminal)
    let origin = FocusOrigin(capturing: window)
    window.makeFirstResponder(nil)

    XCTAssertTrue(apply(after: .sheetCancelled(origin: origin)))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// A field being typed in is remembered as the field, so Esc puts the typing back in it.
  func testCancellingReturnsLostFocusToTheFieldItCameFrom() {
    XCTAssertTrue(window.makeFirstResponder(field))
    let origin = FocusOrigin(capturing: window)
    window.makeFirstResponder(nil)

    XCTAssertTrue(apply(after: .sheetCancelled(origin: origin)))
    XCTAssertTrue(fieldBeingTypedIn === field)
  }

  /// Where focus was is gone now: Esc leaves focus alone.
  func testCancellingWithWhereItWasGoneLeavesFocusAlone() {
    window.makeFirstResponder(terminal)
    let origin = FocusOrigin(capturing: window)
    window.makeFirstResponder(nil)
    terminal.removeFromSuperview()

    XCTAssertFalse(apply(after: .sheetCancelled(origin: origin)))
    XCTAssertTrue(window.firstResponder === window)
  }

  // MARK: - Focus the app put on a shown view

  /// After a switch, the shown project's session takes focus as its new grid is built
  /// (`GridTerminalFocus`). That is the app's doing, so an open file still wins (owner ruling, QA pass 5
  /// B3).
  func testAfterASwitchTheSessionsOwnFocusYieldsToAShownEditor() {
    window.makeFirstResponder(terminal)

    XCTAssertTrue(apply(after: .projectSwitch))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// Quick Open opened a file while focus came back to the session it was in: typing goes to the file.
  func testOpeningAFileMovesFocusFromWhereItWasToTheEditor() {
    window.makeFirstResponder(terminal)
    let origin = FocusOrigin(capturing: window)

    XCTAssertTrue(apply(after: .sheetCommitted(origin: origin)))
    XCTAssertTrue(window.firstResponder === editor)
  }

  func testOpeningAFileAfterFocusWasLostGoesToTheEditor() {
    window.makeFirstResponder(terminal)
    let origin = FocusOrigin(capturing: window)
    window.makeFirstResponder(nil)

    XCTAssertTrue(apply(after: .sheetCommitted(origin: origin)))
    XCTAssertTrue(window.firstResponder === editor)
  }

  // MARK: - Review LOW-A: a key or a click after the occasion makes focus the user's

  /// ⌃⌘2, then at once a click in the session and "ls": the session the user picked keeps the typing,
  /// even with a file open.
  func testAfterASwitchASessionTheUserClickedOrTypedInKeepsFocus() {
    window.makeFirstResponder(terminal)

    XCTAssertFalse(apply(after: .projectSwitch, userActed: true))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// The same after Quick Open opened a file: where the user clicked or typed keeps focus.
  func testAfterOpeningAFileWhereTheUserClickedOrTypedKeepsFocus() {
    window.makeFirstResponder(terminal)
    let origin = FocusOrigin(capturing: window)

    XCTAssertFalse(apply(after: .sheetCommitted(origin: origin), userActed: true))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// Keys pressed while the window itself held focus went nowhere: focus still gets a home.
  func testLostFocusStillReturnsAfterTheUserPressedAKey() {
    XCTAssertTrue(apply(after: .projectSwitch, userActed: true))
    XCTAssertTrue(window.firstResponder === editor)
  }

  // MARK: - Review LOW-B: a field that a committed sheet gave focus back to

  /// A search field had focus and the sheet gave it back. The first responder is the window's field
  /// editor, not the field: typing still goes to the opened file.
  func testOpeningAFileMovesFocusFromTheFieldItCameFromToTheEditor() {
    XCTAssertTrue(window.makeFirstResponder(field))
    let origin = FocusOrigin(capturing: window)

    XCTAssertTrue(apply(after: .sheetCommitted(origin: origin)))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// Quick Open opened while the window itself held focus, so nothing was remembered. A view that has
  /// focus now is not "where it was".
  func testOpeningAFileWithNothingRememberedLeavesAShownViewAlone() {
    window.makeFirstResponder(tree)

    XCTAssertFalse(apply(after: .sheetCommitted(origin: FocusOrigin())))
    XCTAssertTrue(window.firstResponder === tree)
  }

  // MARK: - QA pass 6 BUG-3: clicking an editor tab

  /// Clicking a tab rebuilt the editor's text view and left the window itself holding focus: typed
  /// keys went nowhere until the text was clicked.
  func testAChosenTabsEditorTakesLostFocus() {
    XCTAssertTrue(apply(after: .tabChosen))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// The click on the tab is the user choosing the editor, as in Xcode and VS Code: a field or a
  /// session that had focus before it gives it up.
  func testAChosenTabTakesFocusFromAField() {
    XCTAssertTrue(window.makeFirstResponder(field))

    XCTAssertTrue(apply(after: .tabChosen))
    XCTAssertTrue(window.firstResponder === editor)
  }

  func testAChosenTabTakesFocusFromTheSession() {
    window.makeFirstResponder(terminal)

    XCTAssertTrue(apply(after: .tabChosen))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// A click or a key somewhere else after the tab click, while the editor was being built: focus is
  /// where the user put it last.
  func testAViewTheUserClickedAfterTheTabKeepsFocus() {
    window.makeFirstResponder(tree)

    XCTAssertFalse(apply(after: .tabChosen, userActed: true))
    XCTAssertTrue(window.firstResponder === tree)
  }

  /// A tab click is about the editor only: with no editor shown, focus never goes to the session.
  func testAChosenTabNeverFocusesTheSession() {
    editorScroll.isHidden = true

    XCTAssertFalse(apply(after: .tabChosen))
    XCTAssertTrue(window.firstResponder === window)
  }

  // MARK: - Owner ruling R31: a click on a file in the Files tree

  /// Scroll mode: the click left the window itself holding focus, and the typed "R1" was dropped.
  func testAClickedTreeFilesEditorTakesLostFocus() {
    XCTAssertTrue(apply(after: .treeFileClicked))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// The click left focus on a shown view — the tree's own list, or (outside scroll mode) the toolbar's
  /// Hide Sidebar button with Full Keyboard Access on: the opened file takes it.
  func testAClickedTreeFileTakesFocusFromTheTree() {
    window.makeFirstResponder(tree)

    XCTAssertTrue(apply(after: .treeFileClicked))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// The click is the user choosing the file, from wherever typing was: a session gives it up.
  func testAClickedTreeFileTakesFocusFromTheSession() {
    window.makeFirstResponder(terminal)

    XCTAssertTrue(apply(after: .treeFileClicked))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// A click or a key somewhere else while the editor was being built: focus is where the user put it
  /// last (R5).
  func testAViewTheUserClickedAfterTheTreeFileKeepsFocus() {
    window.makeFirstResponder(tree)

    XCTAssertFalse(apply(after: .treeFileClicked, userActed: true))
    XCTAssertTrue(window.firstResponder === tree)
  }

  /// A tree click is about the editor only: with no editor shown, focus never goes to the session.
  func testAClickedTreeFileNeverFocusesTheSession() {
    editorScroll.isHidden = true

    XCTAssertFalse(apply(after: .treeFileClicked))
    XCTAssertTrue(window.firstResponder === window)
  }

  // MARK: - QA pass 6 review L5: closing the active editor tab

  /// ⌘W (or the ×) closed the tab whose text had focus: the window itself held it and typed keys were
  /// dropped. The tab shown next takes it.
  func testAClosedTabsLostFocusGoesToTheNextTab() {
    XCTAssertTrue(apply(after: .tabClosed))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// The last tab closed and the editor folded: focus stays where it is, never on the agent's session —
  /// a second ⌘W or a stray key would reach the agent (corc2 ruling).
  func testClosingTheLastTabNeverFocusesTheSession() {
    editorScroll.frame.size.height = 0

    XCTAssertFalse(apply(after: .tabClosed))
    XCTAssertTrue(window.firstResponder === window)
  }

  /// ⌘W closes the active tab even while a terminal has focus: typing stays in the terminal.
  func testClosingATabNeverTakesFocusFromTheSession() {
    window.makeFirstResponder(terminal)

    XCTAssertFalse(apply(after: .tabClosed))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  func testClosingATabNeverTakesFocusFromAField() {
    XCTAssertTrue(window.makeFirstResponder(field))

    XCTAssertFalse(apply(after: .tabClosed))
    XCTAssertTrue(fieldBeingTypedIn === field)
  }

  // MARK: - QA pass 7 BUG-A: a bar closing (the Find bar's Esc or ×)

  /// The bar across the top: the field sits in it.
  private func addBar() -> NSView {
    let bar = NSView(frame: NSRect(x: 0, y: 560, width: 800, height: 40))
    window.contentView?.addSubview(bar, positioned: .below, relativeTo: nil)
    return bar
  }

  /// Typing in the closing bar's field goes to the editor's text while the bar is still there.
  func testABarClosingHandsItsFieldsTypingToTheEditor() {
    let bar = addBar()
    XCTAssertTrue(window.makeFirstResponder(field))

    XCTAssertTrue(apply(after: .barClosing(bar)))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// Review LOW (2026-10-02): Full Keyboard Access put focus on one of the bar's buttons (a key view in
  /// its place); closing hands it to the editor too.
  func testABarClosingHandsFocusOnOneOfItsButtonsToTheEditor() {
    let bar = addBar()
    let button = Terminal(frame: NSRect(x: 700, y: 568, width: 30, height: 24))
    window.contentView?.addSubview(button)
    XCTAssertTrue(window.makeFirstResponder(button))

    XCTAssertTrue(apply(after: .barClosing(bar)))
    XCTAssertTrue(window.firstResponder === editor)
  }

  func testABarClosingTakesLostFocusToTheEditor() {
    XCTAssertTrue(apply(after: .barClosing(addBar())))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// × clicked while a terminal has focus: typing stays in the terminal.
  func testABarClosingLeavesTypingElsewhere() {
    let bar = addBar()
    window.makeFirstResponder(terminal)

    XCTAssertFalse(apply(after: .barClosing(bar)))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// A field outside the closing bar keeps its typing.
  func testABarClosingLeavesAFieldOutsideIt() {
    XCTAssertTrue(window.makeFirstResponder(field))
    let bar = NSView(frame: NSRect(x: 300, y: 0, width: 200, height: 40))
    window.contentView?.addSubview(bar)

    XCTAssertFalse(apply(after: .barClosing(bar)))
    XCTAssertTrue(fieldBeingTypedIn === field)
  }

  /// Review round 2 LOW-1: a terminal cell scrolled mostly out of the grid (40 pt of it shows) whose
  /// whole frame's center falls inside the bar keeps its typing when the bar closes: only the part that
  /// shows counts.
  func testABarClosingLeavesATerminalScrolledMostlyOutOfView() {
    let bar = NSView(frame: NSRect(x: 0, y: 250, width: 800, height: 40))
    // The grid scrolls its cells in a clip view; only clipping ancestors cut a view's visible part.
    let grid = NSView(frame: NSRect(x: 0, y: 300, width: 800, height: 300))
    grid.clipsToBounds = true
    let cell = Terminal(frame: NSRect(x: 0, y: -100, width: 800, height: 140))
    grid.addSubview(cell)
    window.contentView?.addSubview(grid)
    window.contentView?.addSubview(bar)
    XCTAssertEqual(cell.convert(cell.bounds, to: nil), NSRect(x: 0, y: 200, width: 800, height: 140))
    XCTAssertEqual(cell.visibleRect.intersection(cell.bounds).height, 40, "40 pt of the cell shows")
    XCTAssertTrue(window.makeFirstResponder(cell))

    XCTAssertFalse(apply(after: .barClosing(bar)))
    XCTAssertTrue(window.firstResponder === cell)
  }

  /// No bar known (it never showed): only lost focus moves.
  func testWithNoClosingBarOnlyLostFocusMoves() {
    XCTAssertTrue(window.makeFirstResponder(field))

    XCTAssertFalse(apply(after: .barClosing(nil)))
    XCTAssertTrue(fieldBeingTypedIn === field)
  }

  // MARK: - Review LOW-C: Esc back to a field keeps its caret

  /// Making a field first responder selects all its text, so the next key replaced the whole query.
  func testCancellingBackToAFieldPutsBackItsSelection() throws {
    field.stringValue = "needle"
    XCTAssertTrue(window.makeFirstResponder(field))
    try XCTUnwrap(fieldEditor).setSelectedRange(NSRange(location: 2, length: 3))
    let origin = FocusOrigin(capturing: window)
    window.makeFirstResponder(nil)

    XCTAssertTrue(apply(after: .sheetCancelled(origin: origin)))
    XCTAssertTrue(fieldBeingTypedIn === field)
    XCTAssertEqual(fieldEditor?.selectedRange(), NSRange(location: 2, length: 3))
  }

  /// The field's text got shorter meanwhile: the caret goes to its end.
  func testCancellingBackToAFieldWithShorterTextPutsTheCaretAtItsEnd() throws {
    field.stringValue = "needle"
    XCTAssertTrue(window.makeFirstResponder(field))
    try XCTUnwrap(fieldEditor).setSelectedRange(NSRange(location: 6, length: 0))
    let origin = FocusOrigin(capturing: window)
    window.makeFirstResponder(nil)
    field.stringValue = "ne"

    XCTAssertTrue(apply(after: .sheetCancelled(origin: origin)))
    XCTAssertEqual(fieldEditor?.selectedRange(), NSRange(location: 2, length: 0))
  }
}
