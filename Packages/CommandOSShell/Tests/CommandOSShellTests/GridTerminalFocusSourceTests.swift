import Foundation
import XCTest

/// lane-hosthop (2026-10-02): a cell's terminal takes keyboard focus by the grid's rule, which outlives
/// the cell's hosts (`GridTerminalFocusTests` cover the rule). The App has no test target, so pin the
/// wiring in the source. Line comments are removed first.
final class GridTerminalFocusSourceTests: XCTestCase {
  private static let sessions = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Sessions")

  private func code(_ file: String) throws -> String {
    try String(contentsOf: Self.sessions.appendingPathComponent(file), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// The body of the function `signature` opens, up to its closing brace at two spaces' indent.
  private func body(of signature: String, in code: String) throws -> Substring {
    let start = try XCTUnwrap(code.range(of: signature), "no \(signature)")
    let end = try XCTUnwrap(code.range(of: "\n  }\n", range: start.upperBound..<code.endIndex), "no end")
    return code[start.upperBound..<end.lowerBound]
  }

  /// ⟲ The host never takes focus itself: the old hop made every new host of the focused cell take it.
  func testTheHostNeverTakesFocusOnItsOwn() throws {
    let host = try code("SessionTerminalView.swift")
    XCTAssertFalse(host.contains("makeFirstResponder"), "a host takes focus past the grid's rule")
    XCTAssertEqual(host.components(separatedBy: "focusRule.show(").count - 1, 1)
  }

  /// ⟲ One rule per grid, kept by the grid's model: every host SwiftUI builds for its cells shares it.
  /// Outside the grid (the Agents sheet) a host keeps its own.
  func testEveryHostOfTheGridSharesItsRule() throws {
    XCTAssertTrue(try code("SessionGridModel.swift").contains("let terminalFocus = GridTerminalFocus()"))
    let grid = try code("SessionGridView.swift")
    XCTAssertTrue(grid.contains("terminalFocus: grid.terminalFocus,\n      focusChoice: grid.focusChoices,"))
    XCTAssertTrue(try code("SessionCellView.swift").contains("terminalFocus: terminalFocus, focusChoice: focusChoice)"))
    let host = try code("SessionTerminalView.swift")
    XCTAssertTrue(
      try body(of: "func makeNSView(context: Context) -> PaneHostView {", in: host).contains(
        "let host = PaneHostView()\n    if let terminalFocus { host.focusRule = terminalFocus }\n    return host"))
    XCTAssertTrue(host.contains("var focusRule = GridTerminalFocus()"))
  }

  /// ⟲ Every way the terminal leaves its host tells the rule first, while it is still in the window: the
  /// next host takes it from this one, this host is torn down, or this host leaves the window.
  func testTheTerminalLeavingItsHostTellsTheRule() throws {
    let host = try code("SessionTerminalView.swift")
    let embed = try body(of: "func embed(_ view: TerminalView) {", in: host)
    XCTAssertTrue(embed.contains("focusRule.terminalWillLeave(previous)\n      previous.removeFromSuperview()"))
    XCTAssertTrue(embed.contains("focusRule.terminalWillLeave(view)\n    view.removeFromSuperview()"))
    XCTAssertTrue(
      try body(of: "func releaseTerminal() {", in: host).contains(
        "focusRule.terminalWillLeave(terminal)\n      terminal.removeFromSuperview()"))
    XCTAssertTrue(
      try body(of: "override func viewWillMove(toWindow newWindow: NSWindow?) {", in: host).contains(
        "super.viewWillMove(toWindow: newWindow)\n"
          + "    if newWindow !== window, let terminal, terminal.superview === self {\n"
          + "      focusRule.terminalWillLeave(terminal)"))
    let paneHost = host[try XCTUnwrap(host.range(of: "final class PaneHostView: NSView {")).lowerBound...]
    let removals = paneHost.components(separatedBy: ".removeFromSuperview()").count - 1
    let tellings = paneHost.components(separatedBy: "focusRule.terminalWillLeave(").count - 1
    XCTAssertEqual(removals + 1, tellings, "a terminal leaves its host without telling the rule")
  }

  /// ⟲ A click, ⌘1–9 and Go to are the user choosing a pane — the focused one too — so its terminal
  /// takes typing. A pane not in the grid is no choice. Nothing else counts as one.
  func testChoosingAPaneIsANewRequest() throws {
    let model = try code("SessionGridModel.swift")
    XCTAssertTrue(
      try body(of: "func focus(_ id: UUID) {", in: model).contains(
        "layout.focus(id)\n    if layout.focusedID == id { focusChoices += 1 }"))
    XCTAssertTrue(
      try body(of: "func focus(index: Int) {", in: model).contains(
        "guard layout.ids.indices.contains(index) else { return }\n    focus(layout.ids[index])"))
    XCTAssertEqual(model.components(separatedBy: "focusChoices += 1").count - 1, 1)
    XCTAssertTrue(model.contains("func toggleMaximize() { layout.toggleMaximize() }"), "maximize takes typing")
  }

  /// ⟲ Review INFO-7 (corc): focus the grid moves on its own — the focused pane closed, stopped or
  /// relaunched from the Agents sheet, pruned, or the first pane of an empty grid — takes typing only
  /// from the grid. Each move begins before any terminal goes and ends once the layout has moved. The
  /// grid's first build is no such move: its focused terminal takes typing after a project switch.
  func testTheGridsOwnFocusMovesTakeTypingOnlyFromTheGrid() throws {
    let model = try code("SessionGridModel.swift")
    let refresh = try body(of: "func refresh() {", in: model)
    XCTAssertTrue(
      refresh.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("let move = hasRefreshed ? appFocusMove() : nil"),
      "the move begins after the layout moved: an Agents-sheet relaunch takes typing from the file")
    let begin = try XCTUnwrap(
      refresh.range(of: "let move = hasRefreshed ? appFocusMove() : nil\n    hasRefreshed = true"),
      "the first build counts as a move, or no move begins")
    let replaced = try XCTUnwrap(refresh.range(of: "store.release(replacement.old)"))
    let finish = try XCTUnwrap(
      refresh.range(
        of: "layout.reconcile(liveIDs: live.map(\\.id))\n    if let move { terminalFocus.finish(move, at: focusRequest) }"))
    let prune = try XCTUnwrap(refresh.range(of: "store.prune("))
    XCTAssertLessThan(begin.lowerBound, replaced.lowerBound, "a replaced pane's terminal goes before the move begins")
    XCTAssertLessThan(finish.upperBound, prune.lowerBound, "a pruned terminal goes before the move ends")

    let close = try body(of: "func close(_ id: UUID) {", in: model)
    let closeBegin = try XCTUnwrap(close.range(of: "let move = appFocusMove()"))
    let closeFinish = try XCTUnwrap(
      close.range(of: "store.release(id)\n    layout.remove(id)\n    terminalFocus.finish(move, at: focusRequest)\n    refresh()"))
    XCTAssertLessThan(closeBegin.lowerBound, closeFinish.lowerBound, "the closed terminal goes before the move begins")
    XCTAssertEqual(model.components(separatedBy: "terminalFocus.finish(").count - 1, 2)

    XCTAssertTrue(
      model.contains(
        "terminalFocus.beginAppMove(from: layout.focusedID, terminal: layout.focusedID.flatMap(store.terminal(of:)))"))
    XCTAssertTrue(model.contains("layout.focusedID.map { GridTerminalFocus.Request(paneID: $0, choice: focusChoices) }"))
    XCTAssertTrue(
      try code("TerminalViewStore.swift").contains("func terminal(of id: UUID) -> NSView? {\n    entries[id]?.view\n  }"))
  }
}
