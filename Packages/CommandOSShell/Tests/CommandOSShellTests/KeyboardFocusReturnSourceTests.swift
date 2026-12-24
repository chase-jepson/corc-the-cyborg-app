import Foundation
import XCTest

/// The App has no test target: pin that a project switch and closing Quick Open or Go to Line hand
/// typing back through `KeyboardFocusReturn` (QA pass 5 B3; `KeyboardFocusReturnTests` covers where it
/// goes). Line comments are removed first.
final class KeyboardFocusReturnSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func code(_ path: String) throws -> String {
    try String(contentsOf: Self.appSources.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// The body of the function declared by `signature` in `source`: up to the next function.
  private func body(of signature: String, in source: String) throws -> String {
    let start = try XCTUnwrap(source.range(of: signature), "no \(signature)")
    let rest = source[start.upperBound...]
    let end = rest.range(of: "\n  (private )?func ", options: .regularExpression)?.lowerBound ?? rest.endIndex
    return String(rest[..<end])
  }

  func testASwitchAndClosingQuickOpenOrGoToLineReturnFocus() throws {
    let scope = try code("Files/FileWorkspaceScope.swift")
    XCTAssertTrue(
      scope.contains(".onChange(of: project.id) { returnKeyboardFocus(after: .projectSwitch) }"),
      "a switch no longer returns focus")
    XCTAssertTrue(
      scope.contains(".sheet(isPresented: quickOpenPresented(model), onDismiss: { sheetClosed(model) })"),
      "closing Quick Open no longer returns focus")
    XCTAssertTrue(
      scope.contains(".sheet(isPresented: goToLinePresented(model), onDismiss: { sheetClosed(model) })"),
      "closing Go to Line no longer returns focus")
    XCTAssertTrue(scope.contains("returnKeyboardFocus(after: model.focusAfterSheet)"))
    XCTAssertTrue(scope.contains("WorkspaceKeyboardFocus.returnFocus(after: occasion)"))
  }

  func testFocusGoesToTheEditorElseTheFocusedTerminal() throws {
    let glue = try code("Files/WorkspaceKeyboardFocus.swift")
    XCTAssertTrue(glue.contains("KeyboardFocusReturn.apply("))
    XCTAssertTrue(glue.contains("editor: views.first { $0 is HighlightingTextView }"), "the editor's text view is not the editor")
    XCTAssertTrue(
      glue.contains("($0 as? PaneHostView)?.focusedTerminal }.first, after: occasion,"),
      "the focused session's terminal is not the session")
    let host = try code("Sessions/SessionTerminalView.swift")
    XCTAssertTrue(host.contains("guard isFocused, let terminal, terminal.superview === self else { return nil }"))
  }

  /// Review LOW-A: keys and clicks are watched from the moment the switch or the sheet's close begins
  /// until the settle, and a press in the window makes the focused view the user's.
  func testKeysAndClicksAreWatchedThroughTheSettle() throws {
    let glue = try body(of: "static func returnFocus(", in: try code("Files/WorkspaceKeyboardFocus.swift"))
    let watch = try XCTUnwrap(glue.range(of: "let input = WindowInputWatch()"), "no watch")
    let task = try XCTUnwrap(glue.range(of: "Task { @MainActor in"))
    XCTAssertLessThan(watch.lowerBound, task.lowerBound, "the watch begins only after the settle")
    let settled = try XCTUnwrap(glue.range(of: "try? await Task.sleep(for: settleDelay)"))
    let stop = try XCTUnwrap(glue.range(of: "input.stop()"), "the watch is never stopped")
    let early = try XCTUnwrap(glue.range(of: "guard let window = window()"))
    XCTAssertTrue(settled.upperBound <= stop.lowerBound && stop.upperBound <= early.lowerBound,
      "the watch stops before the settle, or not before an early return")
    XCTAssertTrue(glue.contains("after: occasion,\n        userActed: input.sawInput(in: window))"))
  }

  /// QA pass 6 BUG-3: a click on an editor tab (or VoiceOver's press) shows its file, then hands typing
  /// to its text (`KeyboardFocusReturnTests`, "clicking an editor tab").
  func testChoosingAnEditorTabReturnsFocusToTheEditor() throws {
    let tabs = try code("Files/EditorTabBarView.swift")
    XCTAssertTrue(tabs.contains(".onTapGesture { choose() }"), "a click on a tab no longer focuses the editor")
    XCTAssertTrue(tabs.contains(".accessibilityAction { choose() }"), "VoiceOver's press no longer focuses the editor")
    let choose = try body(of: "private func choose()", in: tabs)
    let activate = try XCTUnwrap(choose.range(of: "model.activate(url)"), "choosing no longer shows the file")
    let focus = try XCTUnwrap(
      choose.range(of: "WorkspaceKeyboardFocus.returnFocus(after: .tabChosen) { model.hostWindow }"),
      "choosing no longer returns focus")
    XCTAssertLessThan(activate.lowerBound, focus.lowerBound, "focus is read before the file is shown")
  }

  /// Owner ruling R31 + corc2 ruling: every click on a file in the Files tree hands typing to its text,
  /// through the same `WorkspaceKeyboardFocus.returnFocus` as Quick Open's close and a tab click
  /// (`KeyboardFocusReturnTests`, "a click on a file in the Files tree"). The row's mark tells the
  /// watch which file a press is on (`TreeRowClicksTests`): a click on the file shown hands typing on
  /// from the watch; a click on another file, from the selection change that opens it — once either
  /// way. A folder opens nothing and moves no typing; an arrow key leaves typing in the tree; a file
  /// that failed to open leaves it where it is.
  func testClickingAFileInTheTreeHandsTypingToIt() throws {
    let tree = try code("Files/FileTreeView.swift")
    XCTAssertTrue(tree.contains("@State private var rowClicks = TreeRowClicks()"))
    XCTAssertTrue(
      tree.contains(".treeRowMark(node.kind == .file ? node.url : nil, clicks: rowClicks)"),
      "a row no longer tells the watch its file, or marks a folder as one")
    XCTAssertTrue(tree.contains(".onAppear { watchRowClicks() }"), "the watch never starts")
    XCTAssertTrue(
      tree.contains(".onChange(of: ObjectIdentifier(model)) { watchRowClicks() }"),
      "after a project switch the watch reads the last project's model")
    XCTAssertTrue(tree.contains(".onDisappear { rowClicks.stop() }"), "the watch outlives the tree")

    let set = try XCTUnwrap(tree.range(of: "set: { newValue in"), "the tree's selection has no setter")
    let fileOnly = try XCTUnwrap(
      tree.range(of: "guard let url = newValue, model.root?.node(at: url)?.kind == .file else { return }"),
      "a folder or a link to one opens")
    let open = try XCTUnwrap(
      tree.range(of: "open(url, typingFollows: rowClicks.clickOpened(url))"),
      "the selection's open no longer asks whether a click on the row chose it")
    XCTAssertTrue(set.upperBound <= fileOnly.lowerBound && fileOnly.upperBound <= open.lowerBound)
    XCTAssertEqual(tree.components(separatedBy: "model.open(").count, 2, "another way to open skips the hand-off")

    let opening = try body(of: "private func open(_ url: URL, typingFollows: Bool)", in: tree)
    let shown = try XCTUnwrap(opening.range(of: "model.open(url)"), "the click no longer opens the file")
    let opened = try XCTUnwrap(
      opening.range(of: "guard typingFollows, model.activeBuffer?.url == url else { return }"),
      "typing follows a key, or a file that failed to open")
    let handOff = try XCTUnwrap(opening.range(of: "Self.handTypingToFile(in: model)"), "an opening click hands nothing on")
    XCTAssertTrue(shown.upperBound <= opened.lowerBound && opened.upperBound <= handOff.lowerBound,
      "focus is read before the file is shown")
    XCTAssertTrue(
      try body(of: "private func watchRowClicks()", in: tree).contains(
        "shown: { [model] in model.activeBuffer?.url }, handOff: { [model] in Self.handTypingToFile(in: model) })"),
      "a click on the file shown no longer hands typing to it")
    XCTAssertEqual(tree.components(separatedBy: "Self.handTypingToFile(in: model)").count, 3)
    XCTAssertTrue(
      try body(of: "private static func handTypingToFile(in model: FileWorkspaceViewModel)", in: tree)
        .contains("WorkspaceKeyboardFocus.returnFocus(after: .treeFileClicked) { model.hostWindow }"))
    XCTAssertEqual(tree.components(separatedBy: "WorkspaceKeyboardFocus.returnFocus(").count, 2)
    XCTAssertTrue(
      try code("Files/FileWorkspaceScope.swift").contains("WorkspaceKeyboardFocus.returnFocus(after: occasion)"),
      "Quick Open no longer hands typing on through the same path")
  }

  /// Review L5: every closed tab — ⌘W, the ×, Window ▸ Close Tab, the close prompt, a deleted file —
  /// goes through `showClosed`, which hands lost focus on (`KeyboardFocusReturnTests`, "closing").
  func testClosingATabReturnsLostFocus() throws {
    let model = try code("Files/FileWorkspaceViewModel.swift")
    XCTAssertTrue(
      try body(of: "func showClosed(", in: model)
        .contains("WorkspaceKeyboardFocus.returnFocus(after: .tabClosed) { [weak self] in self?.hostWindow }"),
      "closing a tab no longer returns focus")
    XCTAssertTrue(try body(of: "func close(_ url: URL)", in: model).contains("showClosed(tabs.closing(url))"))
    XCTAssertTrue(try body(of: "func answerClosePrompt(", in: model).contains("showClosed(answered)"))
  }

  /// Review MED-1: each sheet remembers where focus was when it opened, and only a file opened or a
  /// line jumped counts as done — so Esc, or a file that fails to open, gives focus back.
  func testEachSheetRemembersWhereFocusWasAndWhetherItWasDone() throws {
    let model = try code("Files/FileWorkspaceViewModel.swift")
    XCTAssertTrue(
      model.contains(
        "sheetCommitted ? .sheetCommitted(origin: sheetFocusOrigin) : .sheetCancelled(origin: sheetFocusOrigin)"))
    let begin = try body(of: "func beginSheetFocus()", in: model)
    XCTAssertTrue(begin.contains("sheetFocusOrigin = FocusOrigin(capturing: hostWindow)"))
    XCTAssertTrue(begin.contains("sheetCommitted = false"))
    XCTAssertTrue(try body(of: "func presentQuickOpen()", in: model).contains("beginSheetFocus()"))
    XCTAssertTrue(try body(of: "func presentGoToLine()", in: model).contains("beginSheetFocus()"))
    XCTAssertTrue(
      try body(of: "func openFromQuickOpen(", in: model).contains("sheetCommitted = tabs.active?.url == node.url"),
      "a file that failed to open counts as opened")
    let jump = try body(of: "func commitGoToLine()", in: model)
    let jumped = try XCTUnwrap(jump.range(of: "editorSelection = offset..<offset"))
    XCTAssertTrue(jump[jumped.upperBound...].contains("sheetCommitted = true"), "a jump is not marked done")
    XCTAssertFalse(try body(of: "func cancelGoToLine()", in: model).contains("sheetCommitted"))
    XCTAssertEqual(model.components(separatedBy: "sheetCommitted = true").count, 2, "only a jump marks it done")
  }

  /// QA pass 7 BUG-A: ⌘F puts typing in the Find field from AppKit (`FocusRequestFieldTests`), never
  /// through `@FocusState`, whose request lost to a button with Full Keyboard Access on.
  func testFindTakesTypingThroughTheFocusRequestField() throws {
    let bar = try code("Files/FindBarView.swift")
    XCTAssertTrue(bar.contains("FindBar("), "the Find bar is not FindBar (its field: FocusRequestField)")
    XCTAssertTrue(bar.contains("focus: model.findFieldFocus"))
    XCTAssertFalse(bar.contains("@FocusState"), "the Find field's focus goes through @FocusState again")
    XCTAssertFalse(bar.contains(".focused("), "the Find field's focus goes through @FocusState again")
    XCTAssertFalse(bar.contains("TextField("), "a SwiftUI text field in the Find bar")
    XCTAssertTrue(
      try code("Commands/FileWorkspaceCommands.swift").contains("CatalogMenuButton(.find) { workspace?.showFind() }"))
  }

  /// ⌘F with the bar open goes back to its field (`FocusRequestFieldTests`, "find again"): it never
  /// closes the bar.
  func testFindAgainKeepsTheBarAndAsksForTheField() throws {
    let model = try code("Files/FileWorkspaceViewModel.swift")
    let show = try body(of: "func showFind()", in: model)
    XCTAssertTrue(show.contains("findFieldFocus.ask()"), "⌘F no longer asks for the Find field")
    XCTAssertFalse(show.contains("isFindPresented = false"), "⌘F closes the bar")
    XCTAssertFalse(show.contains("toggle()"), "⌘F closes the bar")
    XCTAssertFalse(model.contains("func toggleFind()"))
  }

  /// Esc in the bar and its × hand focus in the bar (its field, or one of its buttons) to the editor's
  /// text BEFORE the bar goes (`FocusRequestFieldTests`, "closing"; `KeyboardFocusReturnTests`, "a bar
  /// closing").
  func testClosingTheBarHandsTypingToTheTextFirst() throws {
    let model = try code("Files/FileWorkspaceViewModel.swift")
    let close = try body(of: "func closeFind()", in: model)
    let leave = try XCTUnwrap(
      close.range(of: "WorkspaceKeyboardFocus.leaveBar(findFieldFocus.bar, in: hostWindow)"),
      "closing no longer hands focus on")
    let hide = try XCTUnwrap(close.range(of: "isFindPresented = false"))
    XCTAssertLessThan(leave.lowerBound, hide.lowerBound, "the bar goes before focus is handed on")
    let bar = try code("Files/FindBarView.swift")
    XCTAssertTrue(bar.contains("onClose: { model.closeFind() }"), "Esc and × do not close through closeFind")
    let glue = try body(of: "static func leaveBar(", in: try code("Files/WorkspaceKeyboardFocus.swift"))
    XCTAssertTrue(glue.contains("after: .barClosing(bar))"))
    XCTAssertTrue(glue.contains("editor: descendants(of: root).first { $0 is HighlightingTextView }"))
  }

  /// Review INFO (2026-10-02): Esc belongs to the bar (`FocusRequestFieldTests`, "Esc elsewhere"). No
  /// window-wide Esc: it would take the key before a focused terminal (an agent) got it. `FindBar` is in
  /// this package, out of reach of the app's shortcut lint, so it is pinned here.
  func testTheFindBarBindsNoWindowWideKey() throws {
    XCTAssertFalse(try code("Files/FindBarView.swift").contains(".keyboardShortcut("))
    let findBar = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // CommandOSShellTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // CommandOSShell
        .appendingPathComponent("Sources/CommandOSShell/FindBar.swift"),
      encoding: .utf8)
    XCTAssertFalse(findBar.contains(".keyboardShortcut("), "FindBar binds a window-wide key")
    XCTAssertTrue(findBar.contains(".onExitCommand(perform: onClose)"), "Esc on the bar's buttons no longer closes it")
  }
}
