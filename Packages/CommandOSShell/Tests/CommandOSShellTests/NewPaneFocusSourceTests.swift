import Foundation
import XCTest

/// Owner rulings R2 and R3 (2026-10-02): a shell or agent pane the user starts takes keyboard focus once
/// its terminal is in the window, unless the user moved on since the click (`NewPaneFocusTests` cover
/// the rule); the empty pane's New Shell starts a shell in one click. The App has no test target, so pin
/// the wiring in the source. Line comments are removed first.
final class NewPaneFocusSourceTests: XCTestCase {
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

  /// ⟲ Each start — a shell (the form's or New Shell's), an agent in the folder or in its own copy, a
  /// sign-in, a new sign-in in place of another project's — begins its claim at the click, after the
  /// checks that may refuse it, and hands it to the grid with the pane; a start that fails cancels it.
  func testEveryStartBeginsAClaimAndHandsItOn() throws {
    let lane = try code("SessionsLane.swift")
    XCTAssertEqual(lane.components(separatedBy: "NewPaneFocus()").count - 1, 5, "a start with no claim, or a new one")
    XCTAssertTrue(
      lane.contains(
        "private func didLaunch(_ id: UUID, warning: String?, focus: NewPaneFocus) {\n    grid.didLaunch(id, focus: focus)"))

    let shell = try body(of: "private func launchShell(_ command: String) {", in: lane)
    let refused = try XCTUnwrap(shell.range(of: "case .failure(let problem):"))
    let claim = try XCTUnwrap(shell.range(of: "let focus = NewPaneFocus()"))
    let wait = try XCTUnwrap(shell.range(of: "isStartingShell = true"))
    XCTAssertLessThan(refused.lowerBound, claim.lowerBound, "a refused name begins a claim")
    XCTAssertLessThan(claim.lowerBound, wait.lowerBound, "\"Starting shell…\" is not counted from the click")
    XCTAssertTrue(
      try body(
        of: "private func startShell(_ commandName: String, baseEnvironment: [String: String], focus: NewPaneFocus) {",
        in: lane
      ).contains("didLaunch(id, warning: nil, focus: focus)\n    } catch {\n      focus.cancel()"))

    // An agent's start — the form's pick, or a Relaunch ask's "Use <other>" (R23) — runs in one place, off the main
    // thread (K1c), with its claim begun at the click.
    let folder = try body(
      of: "private func launchAgentInFolder(\n    _ subscription: Subscription, model: String, onStarted: @escaping () -> Void = {}\n  ) {",
      in: lane)
    XCTAssertTrue(
      folder.contains(
        "let focus = NewPaneFocus()\n    Task {\n      defer { state.finish() }\n      do {\n"
          + "        let outcome = try await agentLauncher.launch(subscription: subscription, model: model, project: project)\n"))
    XCTAssertTrue(
      folder.contains(
        "        onStarted()\n"
          + "        didLaunch(outcome.id, warning: outcome.persistenceWarning, focus: focus)\n      } catch {\n        focus.cancel()"))
    // review-kickoff LOW-4: a project removed from Recents while its agent started never gets the pane, and its
    // claim ends; the pane's process ends with it (its saved entry stays).
    XCTAssertTrue(
      folder.contains(
        "guard app.recentProjects.contains(where: { $0.id == project.id }) else {\n          focus.cancel()\n"
          + "          agentLauncher.close(outcome.id)\n          return\n        }\n        onStarted()"))
    XCTAssertTrue(
      try body(of: "private func launchAgentInFolder() {", in: lane).hasSuffix(
        "\n    launchAgentInFolder(subscription, model: draft.model)"))

    let copy = try body(
      of: "private func launchAgentInOwnCopy(\n    _ subscription: Subscription, model: String, taskName: String?,", in: lane)
    let copyClaim = try XCTUnwrap(copy.range(of: "let focus = NewPaneFocus()\n    Task {"), "\"Creating copy…\" is not counted")
    XCTAssertLessThan(
      try XCTUnwrap(copy.range(of: "guard !ownCopyLaunch.isBusy else {")).lowerBound, copyClaim.lowerBound,
      "a start refused while another copy is made begins a claim")
    XCTAssertLessThan(try XCTUnwrap(copy.range(of: "state.begin()")).lowerBound, copyClaim.lowerBound)
    XCTAssertTrue(copy.contains("didLaunch(outcome.id, warning: outcome.persistenceWarning, focus: focus)\n      } catch {\n        focus.cancel()"))
    XCTAssertTrue(
      try body(of: "private func launchAgentInOwnCopy() {", in: lane).contains(
        "launchAgentInOwnCopy(subscription, model: draft.model, taskName: name.isEmpty ? nil : name) {"))

    let newSignIn = try body(of: "private func startNewSignIn(_ ask: SignInElsewhereAsk) {", in: lane)
    XCTAssertTrue(newSignIn.contains("guard isFolderThere() else { return }\n    let focus = NewPaneFocus()\n    Task {"))
    XCTAssertTrue(newSignIn.contains("else {\n          focus.cancel()"), "a sign-in that did not stop keeps a claim")
    XCTAssertTrue(newSignIn.contains("didLaunch(id, warning: nil, focus: focus)\n      } catch {\n        focus.cancel()"))
    XCTAssertFalse(lane.contains("grid.focus(id)\n"), "a start focuses through its claim, not past it")
  }

  /// ⟲ R3: the empty pane's New Shell starts the shell from Settings ▸ General at once, never the
  /// popover; New Agent still opens the popover on Agent. New Shell is off while a launch runs — a shell
  /// starting or an Own copy being made — as Launch is (review NIT-4).
  func testNewShellStartsAShellInOneClick() throws {
    let lane = try code("SessionsLane.swift")
    let open = try body(of: "private func openNewSession(_ kind: LaunchKind) {", in: lane)
    XCTAssertTrue(
      open.contains(
        "case .shell:\n      launchShell(app.settings.launchDefaults.shellProgram)\n"
          + "    case .agent:\n      draft.launchKind = kind\n      presentPopover($isShowingNewSession)"))
    XCTAssertEqual(open.components(separatedBy: "presentPopover(").count - 1, 1, "New Shell opens the popover")
    XCTAssertTrue(lane.contains("case .shell:\n      launchShell(draft.commandName)"), "the form's shell is not the form's")
    XCTAssertTrue(
      lane.contains(
        "SessionGridView(\n        grid: grid, onNewSession: openNewSession,\n"
          + "        isLaunching: isStartingShell || ownCopyLaunch.isBusy || folderLaunch.isBusy)"))
    let grid = try code("SessionGridView.swift")
    XCTAssertTrue(grid.contains("Button(\"New Shell\") { onNewSession(.shell) }\n            .buttonStyle(.bordered)\n            .disabled(isLaunching)"))
    XCTAssertTrue(grid.contains("Button(\"New Agent\") { onNewSession(.agent) }"))
  }

  /// ⟲ The grid keeps each claim with its pane: a launch focuses the pane only while the claim wants
  /// it, and clears its waiting notification as any focusing does (review NIT-3); the user's own focus
  /// choice drops the claim; a closed pane's claim ends; and refresh lets go of a claim once it is over
  /// and its cell saw it (until then it keeps the first cell from taking focus). Review MED-1: nothing
  /// moves the grid's focus back when a claim lapses — that would flip the old pane's cell to focused,
  /// and its terminal would take typing from where the user went.
  func testTheGridKeepsEachClaimWithItsPane() throws {
    let model = try code("SessionGridModel.swift")
    XCTAssertTrue(
      try body(of: "func didLaunch(_ id: UUID, focus claim: NewPaneFocus) {", in: model).contains(
        "focusClaims[id] = claim\n    if claim.wantsFocus {\n      layout.append(id)\n      layout.focus(id)\n"
          + "      waitingAlerts.paneFocused(id)\n    }\n    refresh()"))
    XCTAssertFalse(model.contains("onLapse"), "a lapsed claim moves the grid's focus, and with it the typing")
    XCTAssertTrue(model.contains("func focusClaim(for id: UUID) -> NewPaneFocus? {\n    focusClaims[id]\n  }"))
    XCTAssertTrue(
      model.contains(
        "for (id, claim) in focusClaims where !liveIDs.contains(id) || claim.isSettled {\n"
          + "      claim.cancel()\n      focusClaims[id] = nil\n    }"))
    XCTAssertTrue(try body(of: "func close(_ id: UUID) {", in: model).contains("focusClaims.removeValue(forKey: id)?.cancel()"))
    let focus = try body(of: "func focus(_ id: UUID) {", in: model)
    XCTAssertTrue(focus.contains("focusClaims.removeValue(forKey: id)?.cancel()\n    layout.focus(id)"))
    XCTAssertTrue(
      try body(of: "func focus(index: Int) {", in: model).hasSuffix("\n    focus(layout.ids[index])"),
      "⌘1–9 keeps the chosen pane's claim")
  }

  /// ⟲ Relaunch is a start too: the click begins a claim, the relaunched pane takes the slot and, while
  /// the claim wants it, the grid's focus; every way the relaunch ends without a pane cancels it.
  func testRelaunchTakesFocusLikeAStart() throws {
    let model = try code("SessionGridModel.swift")
    let relaunch = try body(of: "func relaunch(_ id: UUID) {", in: model)
    XCTAssertTrue(relaunch.hasPrefix("\n    let claim = NewPaneFocus()\n"))
    XCTAssertTrue(relaunch.contains("didRelaunch(id, as: try registry.relaunch(id), warning: nil, focus: claim)"))
    XCTAssertTrue(relaunch.contains("didRelaunch(id, as: outcome.id, warning: outcome.persistenceWarning, focus: claim)"))
    XCTAssertEqual(relaunch.components(separatedBy: "claim.cancel()").count - 1, 5, "a relaunch that ends with no pane keeps its claim")
    XCTAssertTrue(
      model.contains(
        "layout.replace(id, with: newID)\n    focusClaims[newID] = claim\n    if claim.wantsFocus { layout.focus(newID) }\n    closeOld()"))
  }

  /// ⟲ Each cell hands its pane's claim to the terminal's host, and the host hands it to the grid's rule,
  /// which lets the claim decide before the cell could take focus on its own (`GridTerminalFocusTests`)
  /// — on each update and as the host lands in a window.
  func testTheCellLetsTheClaimDecide() throws {
    XCTAssertTrue(try code("SessionGridView.swift").contains("newPaneFocus: grid.focusClaim(for: pane.id),"))
    XCTAssertTrue(
      try code("SessionCellView.swift").contains(
        "SessionTerminalView(\n        pane: pane, store: store, isFocused: isFocused, onClick: onFocus, newPaneFocus: newPaneFocus,\n"))
    let host = try code("SessionTerminalView.swift")
    XCTAssertTrue(
      host.contains(
        "host.embed(store.view(for: pane))\n"
          + "    host.setFocus(isFocused ? GridTerminalFocus.Request(paneID: pane.id, choice: focusChoice) : nil, claim: newPaneFocus)"))
    XCTAssertTrue(
      try body(of: "func setFocus(_ request: GridTerminalFocus.Request?, claim: NewPaneFocus?) {", in: host).contains(
        "focusRequest = request\n    self.claim = claim\n    showTerminal()"))
    XCTAssertTrue(
      try body(of: "private func showTerminal() {", in: host).contains(
        "guard let self, let terminal = self.terminal, terminal.superview === self else { return }\n"
          + "      self.focusRule.show(terminal, request: self.focusRequest, claim: self.claim)"))
    XCTAssertTrue(
      try body(of: "override func viewDidMoveToWindow() {", in: host).contains(
        "guard window != nil else { return }\n    showTerminal()"))
  }
}
