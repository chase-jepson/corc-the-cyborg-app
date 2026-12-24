import Foundation
import XCTest

/// Chase's ruling R23 (2026-10-02) in the app: a Relaunch — a grid cell's, and a Previous sessions row's
/// — whose agent's account is known not ready shows New Session's ask in a popover on its Relaunch
/// button, and its relaunch never runs while the ask is up. Sign In takes New Session's path, so a
/// sign-in open in another project raises R15's alert; "Use <other>" starts a new session in the same
/// kind of place. corc's review round: the popover never closes on its own (MED-2), keeps the system's
/// styles (LOW-1), and a gone Own copy says why before any ask. `RelaunchProviderPromptTests`
/// (SessionAllocation) cover the decisions. The App has no test target, so pin the wiring in the
/// source. Line comments are removed first.
final class RelaunchAskWiringSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // OrchestrationCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // OrchestrationCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private func source(_ path: String) throws -> String {
    try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  private func app(_ path: String) throws -> String {
    try source("App/Sources/\(path)")
  }

  /// The one Relaunch popover presenter, in SessionPaneCore so where it points is tested
  /// (`RelaunchAskPresenterAnchorTests`).
  private func presenterSource() throws -> String {
    try source("Packages/SessionPaneCore/Sources/SessionPaneCore/UI/RelaunchAskPresenter.swift")
  }

  /// The body of the function `signature` opens, up to its closing brace at two spaces' indent.
  private func body(of signature: String, in code: String) throws -> Substring {
    let start = try XCTUnwrap(code.range(of: signature), "no \(signature)")
    let end = try XCTUnwrap(code.range(of: "\n  }\n", range: start.upperBound..<code.endIndex), "no end")
    return code[start.upperBound..<end.lowerBound]
  }

  // MARK: A Codex pane with no conversation

  /// ⟲ #87: Chase's 2026-09-24 ruling stands: a Relaunch resumes a conversation and never starts a fresh one. `AgentLaunchMessageTests` holds the words it fails with.
  func testARelaunchNeverStartsAFreshConversation() throws {
    let launcher = try app("Orchestration/AgentLauncher.swift")
    let start = try XCTUnwrap(launcher.range(of: "private func resume("))
    let end = try XCTUnwrap(launcher.range(of: "private func codexResumeRoute(", range: start.upperBound..<launcher.endIndex))
    XCTAssertFalse(launcher[start.lowerBound..<end.lowerBound].contains(".new("), "a Relaunch that starts fresh")
  }

  // MARK: The relaunch never runs while the ask is up

  /// ⟲ A cell's Relaunch goes through the ask: the grid's relaunch is private, and only a click the ask
  /// lets through, a pane with no agent account (a shell), a gone Own copy, or "ready now"'s or "can't
  /// tell"'s Relaunch reaches it — and that one checks the facts of now first (review-relaunch2 MED-1).
  /// An ask that opens, or comes back, reads usage again (R2).
  func testAGridRelaunchRunsOnlyWhenTheAskLetsItThrough() throws {
    let grid = try app("Sessions/SessionGridView.swift")
    XCTAssertTrue(grid.contains("onRelaunch: { grid.relaunchClicked(pane.id) },"))
    XCTAssertFalse(grid.contains("grid.relaunch("), "a Relaunch past the ask")

    let model = try app("Sessions/SessionGridModel.swift")
    XCTAssertTrue(model.contains("private func relaunch(_ id: UUID) {"))
    let decide = try body(of: "private func askOrRelaunch(_ id: UUID, subscription: Subscription) {", in: model)
    XCTAssertTrue(
      decide.contains(
        "    case .relaunch:\n      relaunch(id)\n    case .ask(let opened):\n      if opened { refreshUsage() }\n    }"))
    let fromAsk = try body(of: "func relaunchFromAsk() {", in: model)
    XCTAssertTrue(fromAsk.hasPrefix("\n    guard let id = relaunchAsk.session else { return }\n"))
    XCTAssertTrue(fromAsk.contains("\n    if case .ask = relaunchAsk.shown { return }\n"), "the ask has no Relaunch")
    XCTAssertTrue(
      try body(of: "private func relaunchNowFromAsk(_ id: UUID) {", in: model).contains(
        "guard relaunchAsk.isShowing(about: id), let subscription = relaunchAsk.subscription,\n"
          + "      let click = relaunchAsk.relaunchNow(now: relaunchReadiness(subscription))\n    else { return }\n"
          + "    switch click {\n    case .relaunch:\n      DispatchQueue.main.async { self.relaunch(id) }\n"
          + "    case .ask(let opened):\n      if opened { refreshUsage() }\n    }"))
    XCTAssertEqual(model.components(separatedBy: "relaunchAsk.relaunchNow(").count - 1, 1, "a Relaunch past the gate")
    XCTAssertEqual(model.components(separatedBy: " relaunch(id)").count - 1, 3, "another way to relaunch")
    XCTAssertEqual(model.components(separatedBy: "self.relaunch(id)").count - 1, 1, "another way to relaunch")

    let lane = try app("Sessions/SessionsLane.swift")
    XCTAssertTrue(
      lane.contains(
        "store: store, relaunchReadiness: { ProviderReadinessSource(usage: usage).relaunchReadiness(for: $0) },\n"
          + "        refreshUsage: { Task { await usage.refresh() } }))"))
    XCTAssertTrue(lane.contains("onRelaunch: grid.relaunchFromAsk)"))
  }

  /// ⟲ corc NIT: an Own copy whose folder is gone cannot resume, whatever the account — the Relaunch says
  /// why (its banner) before any ask, as Previous sessions' "Copy removed" row is off, and its ask closes.
  /// The check is the resume's own rule, and it reads the disk on a thread of its own. review-relaunch2
  /// r3 NIT: the popover's Relaunch passes the same gate, in the same order, before its facts can bring
  /// the ask back — one gate for both, so they cannot drift.
  func testAGoneOwnCopySaysWhyBeforeAnyAsk() throws {
    let model = try app("Sessions/SessionGridModel.swift")
    XCTAssertEqual(
      try body(of: "private func unlessOwnCopyIsGone(_ id: UUID, decide: @escaping @MainActor () -> Void) {", in: model)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "guard agentLauncher.worktree(of: id) != nil else { return decide() }\n"
        + "    Task {\n"
        + "      let isGone = await OwnThread.run { [agentLauncher] in agentLauncher.ownCopyIsGone(id) }\n"
        + "      guard agentLauncher.pane(id) != nil else { return }\n"
        + "      guard isGone else { return decide() }\n"
        + "      relaunchAskClosed(id)\n"
        + "      relaunch(id)\n"
        + "    }",
      "the gate: the check first, then the banner or the decision")
    XCTAssertTrue(
      try body(of: "func relaunchClicked(_ id: UUID) {", in: model).hasSuffix(
        "\n    unlessOwnCopyIsGone(id) { self.askOrRelaunch(id, subscription: subscription) }"),
      "the ⟲ asks only past the gate")
    XCTAssertTrue(
      try body(of: "func relaunchFromAsk() {", in: model).hasSuffix("\n    unlessOwnCopyIsGone(id) { self.relaunchNowFromAsk(id) }"),
      "the popover's Relaunch asks again only past the gate")
    XCTAssertEqual(model.components(separatedBy: "askOrRelaunch(").count - 1, 2, "an ask that skips the gate")
    XCTAssertEqual(model.components(separatedBy: "relaunchNowFromAsk(").count - 1, 2, "an ask that skips the gate")
    let launcher = try app("Orchestration/AgentLauncher.swift")
    XCTAssertTrue(
      try body(of: "public func ownCopyIsGone(_ id: UUID) -> Bool {", in: launcher).contains(
        "try? AgentResumePlanner.resumeDirectory(\n"
          + "      project: record.project, worktree: record.worktree, directoryExists: SessionLauncher.isDirectory)"))
  }

  /// ⟲ nits review: a pane closed while the gate reads the disk gets nothing from it — no ask, and no
  /// "Relaunch failed" banner about a pane that is gone. Once the check is back, the pane must still be
  /// there before either branch runs; a closed agent pane leaves `AgentLauncher`.
  func testAPaneClosedDuringTheCopyCheckGetsNoAskAndNoBanner() throws {
    let model = try app("Sessions/SessionGridModel.swift")
    let gate = try body(
      of: "private func unlessOwnCopyIsGone(_ id: UUID, decide: @escaping @MainActor () -> Void) {", in: model)
    let check = try XCTUnwrap(gate.range(of: "await OwnThread.run"), "no disk check")
    let stillThere = try XCTUnwrap(
      gate.range(of: "\n      guard agentLauncher.pane(id) != nil else { return }\n"), "no check that the pane is still there")
    let decide = try XCTUnwrap(gate.range(of: "return decide()", range: check.upperBound..<gate.endIndex))
    let banner = try XCTUnwrap(gate.range(of: "relaunch(id)"))
    XCTAssertLessThan(check.upperBound, stillThere.lowerBound, "checked before the disk hop, not after it")
    XCTAssertLessThan(stillThere.upperBound, decide.lowerBound, "the ask can run for a closed pane")
    XCTAssertLessThan(stillThere.upperBound, banner.lowerBound, "the banner can show for a closed pane")
    let close = try body(of: "func close(_ id: UUID) {", in: model)
    XCTAssertTrue(close.contains("agentLauncher.close(id)"), "a closed agent pane stays in the launcher")
  }

  /// ⟲ A Previous sessions row's Relaunch goes through the same ask: only its `.relaunch`, and "ready
  /// now"'s or "can't tell"'s Relaunch — checked against the facts of now (review-relaunch2 MED-1) —
  /// relaunch. r3 NIT: when the session has left the saved list meanwhile, that Relaunch says so in the
  /// sheet's error line, worded as its other failures, and reads the list again — never a silent click.
  /// nits review: it checks the saved list as it is at the click, read again from the launcher, never the
  /// sheet's last read; a list that can't be read says why.
  func testAPreviousSessionsRelaunchRunsOnlyWhenTheAskLetsItThrough() throws {
    let sessions = try app("Orchestration/AgentSessionsView.swift")
    XCTAssertTrue(sessions.contains("Button(\"Relaunch\") { relaunchClicked(descriptor) }"))
    XCTAssertEqual(sessions.components(separatedBy: "relaunch(descriptor)").count - 1, 1, "a Relaunch past the ask")
    XCTAssertEqual(sessions.components(separatedBy: "relaunch(saved)").count - 1, 1, "a Relaunch past the ask")
    XCTAssertTrue(
      try body(of: "private func relaunchClicked(_ descriptor: AgentSessionDescriptor) {", in: sessions).contains(
        "case .relaunch:\n      relaunch(descriptor)\n    case .ask(let opened):\n      if opened { Task { await usage.refresh() } }"))
    XCTAssertTrue(
      try body(of: "private func relaunchFromAsk() {", in: sessions).contains(
        "guard let id = relaunchAsk.session, let subscription = relaunchAsk.subscription,\n"
          + "      let click = relaunchAsk.relaunchNow(now: readiness(for: subscription))\n    else { return }\n"
          + "    switch click {\n    case .relaunch:\n"
          + "      let saved: AgentSessionDescriptor?\n"
          + "      do {\n        saved = try launcher.previousDescriptors().first { $0.id == id }\n"
          + "      } catch {\n        actionError = \"Relaunch failed: \\(launcher.message(for: error))\"\n"
          + "        refresh()\n        return\n      }\n"
          + "      guard let saved else {\n"
          + "        actionError = \"Relaunch failed: This session is no longer in Previous sessions.\"\n"
          + "        refresh()\n        return\n      }\n"
          + "      relaunch(saved)\n    case .ask(let opened):\n      if opened { Task { await usage.refresh() } }\n    }"))
    XCTAssertFalse(
      try body(of: "private func relaunchFromAsk() {", in: sessions).contains("previousDescriptors.first"),
      "the click reads the sheet's last list")
    XCTAssertTrue(sessions.contains("if let actionError {\n        Text(actionError)"), "the sheet shows the error line")
  }

  /// ⟲ A resume runs on the session's own account, so that account's readiness decides — not its
  /// provider's best account's — and the ask names it when the provider has more than one here.
  func testTheSessionsOwnAccountDecides() throws {
    let source = try app("Orchestration/ProviderReadinessSource.swift")
    XCTAssertTrue(
      source.contains(
        "return launchReadiness(board).relaunching(subscription, accountReadiness: board.accounts[subscription] ?? .unknown)"))
    for (file, call) in [
      ("Sessions/SessionsLane.swift", "grid.relaunchAsk.subscription.map { ProviderReadinessSource(usage: usage).relaunchReadiness(for: $0) }"),
      ("Orchestration/AgentSessionsView.swift", "ProviderReadinessSource(usage: usage).relaunchReadiness(for: subscription)"),
      ("Sessions/SessionGridModel.swift", "let accounts = AgentToolchainConfiguration.current.workspaces(for: subscription.provider).count"),
      ("Orchestration/AgentSessionsView.swift", "let accounts = AgentToolchainConfiguration.current.workspaces(for: descriptor.subscription.provider).count"),
    ] {
      XCTAssertTrue(try app(file).contains(call), "\(file): \(call)")
    }
    XCTAssertTrue(try app("Sessions/SessionGridModel.swift").contains("id, subscription: subscription, providerAccounts: accounts,"))
    XCTAssertTrue(try app("Orchestration/AgentSessionsView.swift").contains("descriptor.id, subscription: descriptor.subscription, providerAccounts: accounts,"))
  }

  /// ⟲ Newer facts reach a shown ask in both places (R2, R13). The popover closes only on the user's
  /// action (`onDismiss`), a closed or gone pane, or a hidden Sessions tab — never on its own (MED-2).
  /// review-relaunch2 MED-2: each session's popover has a host of its own, and its dismissal names its
  /// session; the owners close only that session's ask, so A's closing popover never closes B's.
  func testTheAskFollowsNewerFactsAndClosesOnlyWhenItShould() throws {
    let isOnly = "if relaunchAsk.isShowing(about: id) { relaunchAsk.closed() }"
    let lane = try app("Sessions/SessionsLane.swift")
    XCTAssertTrue(
      lane.contains(
        ".onChange(of: relaunchAskReadiness) { _, readiness in\n      if let readiness { grid.relaunchReadinessChanged(readiness) }"))
    XCTAssertTrue(lane.contains("RelaunchAskPresenter(anchors: anchors, session: grid.relaunchAsk.session, onDismiss: grid.relaunchAskClosed) {"))
    XCTAssertEqual(
      lane.components(separatedBy: "grid.closeRelaunchAsk").count - 1, 1, "an unscoped close besides Install and Set Up")
    let sessions = try app("Orchestration/AgentSessionsView.swift")
    XCTAssertTrue(
      sessions.contains(
        ".onChange(of: relaunchAskReadiness) { _, readiness in\n      if let readiness { relaunchAsk.readinessChanged(readiness) }"))
    XCTAssertTrue(sessions.contains("if shown { refresh() } else { relaunchAsk.closed() }"))
    XCTAssertTrue(sessions.contains("RelaunchAskPresenter(anchors: anchors, session: relaunchAsk.session, onDismiss: relaunchAskClosed) {"))
    XCTAssertEqual(
      try body(of: "private func relaunchAskClosed(_ id: UUID) {", in: sessions).trimmingCharacters(in: .whitespacesAndNewlines),
      isOnly, "the sheet's dismissal closes another row's ask")

    let model = try app("Sessions/SessionGridModel.swift")
    XCTAssertTrue(try body(of: "func close(_ id: UUID) {", in: model).contains("relaunchAskClosed(id)"))
    XCTAssertEqual(
      try body(of: "func relaunchAskClosed(_ id: UUID) {", in: model).trimmingCharacters(in: .whitespacesAndNewlines),
      isOnly, "the grid's dismissal closes another cell's ask")
    XCTAssertTrue(model.contains("if let asked = relaunchAsk.session, panes[asked] == nil { relaunchAsk.closed() }"))
    XCTAssertTrue(
      try body(of: "func relaunchReadinessChanged(_ readiness: LaunchReadiness) {", in: model).trimmingCharacters(
        in: .whitespacesAndNewlines) == "relaunchAsk.readinessChanged(readiness)",
      "newer facts close the popover")

    let presenter = try presenterSource()
    XCTAssertTrue(presenter.contains("let onDismiss: (_ session: UUID) -> Void"))
    XCTAssertTrue(
      presenter.contains(
        "isPresented: Binding(get: { anchor != nil }, set: { if !$0, let id = session { onDismiss(id) } }),\n"
          + "          attachmentAnchor: .rect(.rect(frame)), arrowEdge: .bottom, content: relayedContent)\n        .id(session)"),
      "one host for every session")
    // QA pass 9 BUG-3: Return runs the action the popover's default button names, whichever window
    // takes the key (`RelaunchAskReturnKeyTests`).
    XCTAssertTrue(
      presenter.contains(
        "  private func relayedContent() -> some View {\n"
          + "    content().backgroundPreferenceValue(PopoverReturnActionKey.self) { action in\n"
          + "      PopoverReturnRelayAnchor(relay: returnRelay, returnAction: action)\n    }\n  }"),
      "the popover's content takes no Return for its owner's window")
    XCTAssertTrue(presenter.contains(".background(PopoverOwnerWindowReader(relay: returnRelay))"), "no owner window")
    XCTAssertEqual(presenter.components(separatedBy: ".id(").count - 1, 1, "an identity around the popover's content")
  }

  /// ⟲ QA pass 9 BUG-3, round 4: the Agents sheet stays the key window while its popover shows (headed
  /// QA10), and SwiftUI keeps the popover's shortcut in the main window's root hosting view (headed
  /// 2026-10-07), so a key monitor runs the action the default button names on a plain Return
  /// (`RelaunchAskReturnKeyTests`, `RelaunchAskReturnDispatchTests`). One monitor, whose handler stops a
  /// Return it ran (review HIGH-1: `self?.relay(event) ?? event` never did); the window it hangs on only
  /// when that window is a sheet, never the main window's terminals or editor (MED-2); never during an
  /// input method's composition; never with no enabled default button. The popover's window is not made
  /// key: that did nothing on screen.
  func testReturnReachesThePopoverFromItsSheetOnly() throws {
    let relay = try source("Packages/SessionPaneCore/Sources/SessionPaneCore/UI/PopoverReturnRelay.swift")
    XCTAssertEqual(relay.components(separatedBy: "addLocalMonitorForEvents").count - 1, 1, "more than one key monitor")
    XCTAssertTrue(
      relay.contains(
        "monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in\n"
          + "      guard let self else { return event }\n      return relay(event)\n    }"),
      "the monitor's handler is not the tested one")
    XCTAssertFalse(relay.contains("?? event"), "a handler that turns a taken Return back into the event")
    XCTAssertTrue(
      relay.contains(
        "let window = event.window, window === popover || (window === ownerWindow && window.sheetParent != nil),\n"
          + "      !Self.isComposing(in: window), let action = content.returnAction\n"
          + "    else { return event }\n    action()\n    return nil"),
      "the relay takes a Return from a window that is not the popover's or its sheet, or during a composition")
    let packages = Self.root.appendingPathComponent("Packages")
    let sources =
      [Self.root.appendingPathComponent("App/Sources")]
      + (try FileManager.default.contentsOfDirectory(atPath: packages.path))
      .map { packages.appendingPathComponent($0).appendingPathComponent("Sources") }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
    XCTAssertGreaterThan(sources.count, 10, "no package sources found")
    for folder in sources {
      let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
      for file in files {
        let code = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        XCTAssertFalse(code.contains("PopoverKeyWindow"), "\(file): the key-window anchor came back")
      }
    }
  }

  // MARK: Where the popover shows, and its styles

  /// ⟲ The popover points at the Relaunch button — the cell's header and the row's button send their
  /// bounds up as `RelaunchButtonAnchors` — and neither holds a popover itself. QA pass 9: the popover
  /// pointed at the whole grid, as a `.position` before `.popover` made its source as big as the grid. It
  /// names the button's frame as its attachment rect now. `RelaunchAskPresenterAnchorTests` (SessionPaneCore)
  /// reads the rect the popover is shown at; the app has no presenter of its own beside that tested one.
  func testThePopoverPointsAtTheRelaunchButton() throws {
    let header = try source("Packages/SessionPaneCore/Sources/SessionPaneCore/UI/SessionCellHeader.swift")
    XCTAssertTrue(
      header.contains(
        ".help(relaunchHelp)\n    .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { anchor in\n"
          + "      relaunchAnchorID.map { [$0: anchor] } ?? [:]"))
    XCTAssertTrue(try app("Sessions/SessionCellView.swift").contains("relaunchAnchorID: pane.id,"))
    let sessions = try app("Orchestration/AgentSessionsView.swift")
    XCTAssertTrue(sessions.contains(".anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [descriptor.id: $0] }"))
    let presenter = try presenterSource()
    XCTAssertTrue(
      presenter.contains(
        "let anchor = session.flatMap { anchors[$0] }\n      let frame = anchor.map { proxy[$0] } ?? .zero\n"
          + "      Color.clear\n        .popover(\n"))
    XCTAssertTrue(presenter.contains("attachmentAnchor: .rect(.rect(frame)), arrowEdge: .bottom"), "the button's frame")
    XCTAssertFalse(presenter.contains(".position("), "a source as big as the grid")
    XCTAssertEqual(presenter.components(separatedBy: ".popover(").count - 1, 1)

    let appSources = Self.root.appendingPathComponent("App/Sources")
    let appFiles = try FileManager.default.subpathsOfDirectory(atPath: appSources.path)
      .filter { $0.hasSuffix(".swift") }
    XCTAssertGreaterThan(appFiles.count, 50, "no App sources found")
    for file in appFiles {
      XCTAssertFalse(try app(file).contains("struct RelaunchAskPresenter"), "\(file): an untested presenter")
    }
  }

  /// ⟲ corc LOW-1: both popovers are presented from a background added AFTER `.cockpitContentForeground()`,
  /// so they take the system's styles, not the content's three levels (whose third fills a bordered
  /// bezel). No view inside the content presents one.
  func testThePopoverKeepsTheSystemsStyles() throws {
    for file in ["Sessions/SessionsLane.swift", "Orchestration/AgentSessionsView.swift"] {
      let code = try app(file)
      let colors = try XCTUnwrap(code.range(of: ".cockpitContentForeground()\n"), file)
      let presenter = try XCTUnwrap(code.range(of: ".backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in"), file)
      // Slice only in order: a reversed range would trap and end the whole test run (review-relaunch2 NIT-1).
      guard colors.upperBound < presenter.lowerBound else {
        XCTFail("\(file): the popover takes the content's colors")
        continue
      }
      XCTAssertTrue(
        code[colors.upperBound..<presenter.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        "\(file): a modifier between them")
    }
    XCTAssertFalse(try app("Orchestration/AgentSessionsView.swift").contains(".popover("))
    for file in ["Sessions/SessionGridView.swift", "Sessions/SessionCellView.swift"] {
      XCTAssertFalse(try app(file).contains(".popover("), file)
    }
    XCTAssertFalse(
      try source("Packages/SessionPaneCore/Sources/SessionPaneCore/UI/SessionCellHeader.swift").contains(".popover("))
  }

  /// ⟲ The popover's content: New Session's ask plus the Relaunch note (naming an account on the other
  /// side, LOW-4) and R13's why; once the ask has gone, "… is ready now." or "CommandOS can't tell …"
  /// (review-relaunch2 MED-1), each with Relaunch as the default button.
  func testThePopoverShowsTheAskOrReadyNow() throws {
    let ask = try app("Orchestration/RelaunchAskView.swift")
    XCTAssertTrue(
      ask.contains(
        "ProviderAskView(\n          ask: ask, currentDefault: currentDefault, canSignIn: canSignIn,\n"
          + "          switchHelp: ask.relaunchSwitchHelp(inOwnCopy: isOwnCopy, otherSideAccount: otherSideAccount),"))
    XCTAssertTrue(ask.contains("ask.relaunchSwitchNote(inOwnCopy: isOwnCopy, otherSideAccount: otherSideAccount)"))
    XCTAssertTrue(ask.contains("switchFailure.map { Line(text: $0, isWarning: true) }"), "R13's why")
    XCTAssertTrue(ask.contains("case .readyNow(let line), .cannotTell(let line):\n        relaunchNow(line)"))
    XCTAssertTrue(
      ask.contains(
        "Button(\"Relaunch\", action: onRelaunch)\n          .buttonStyle(.borderedProminent)\n          .keyboardShortcut(.defaultAction)"))
    for (file, from) in [
      ("Sessions/SessionsLane.swift", "old"), ("Orchestration/AgentSessionsView.swift", "descriptor.subscription"),
    ] {
      XCTAssertTrue(
        try app(file).contains("otherSideAccount: ProviderReadinessSource(usage: usage).otherSideAccount(for: shown, from: \(from)),"),
        file)
    }
    // review-relaunch2 LOW-2: the pick is SessionAllocation's (`RelaunchAskShown.otherSideAccount`, tested
    // there), on the account "Use <other>" really starts on.
    XCTAssertTrue(
      try app("Orchestration/ProviderReadinessSource.swift").contains(
        "shown.otherSideAccount(from: subscription) { newSessionAccount(on: $0, keeping: subscription.workspace) }"))
  }

  /// ⟲ review-relaunch2 LOW-1: the popover's Relaunch keeps the gates of the session's own Relaunch — the
  /// cell's (a missing project folder, or an Own copy's missing repository folder) and the row's (its
  /// `.disabled` gates) — and its help tag says why, as theirs does. r3 NIT: the cell's gate is one
  /// function on the grid's model, which the cell and the popover both call with the same facts — no
  /// second copy to drift.
  func testThePopoversRelaunchKeepsTheButtonsGates() throws {
    let ask = try app("Orchestration/RelaunchAskView.swift")
    // BUG-3: the action Return runs from the Agents sheet is the button's own, named inside its
    // `.disabled`, so a Relaunch that is off names none.
    XCTAssertTrue(
      ask.contains(
        "Button(\"Relaunch\", action: onRelaunch)\n          .buttonStyle(.borderedProminent)\n"
          + "          .keyboardShortcut(.defaultAction)\n          .popoverReturnAction(onRelaunch)\n"
          + "          .disabled(!canRelaunch)\n          .help(relaunchHelp)"))

    let facts = "offersNewSessions: offersNewSessions, missingFolders: app.missingRepositoryFolders)"
    let lane = try app("Sessions/SessionsLane.swift")
    XCTAssertTrue(
      lane.contains(
        "let blocked = grid.relaunchBlockedReason(\n        of: id, \(facts)\n      RelaunchAskView(\n"
          + "        shown: shown, currentDefault: app.settings.defaultProvider, canSignIn: folderBlockedReason == nil,\n"
          + "        canRelaunch: blocked == nil, relaunchHelp: blocked ?? \"Resume this conversation\","))
    XCTAssertTrue(
      try app("Sessions/SessionGridView.swift").contains(
        "relaunchBlockedReason: grid.relaunchBlockedReason(\n        of: pane.id, \(facts),"),
      "the cell's ⟲ asks the same function")
    XCTAssertEqual(
      try body(
        of: "func relaunchBlockedReason(of id: UUID, offersNewSessions: Bool, missingFolders: Set<String>) -> String? {",
        in: app("Sessions/SessionGridModel.swift")
      ).trimmingCharacters(in: .whitespacesAndNewlines),
      "MissingFolderLaunchGate.relaunchBlockedReason(\n"
        + "      offersNewSessions: offersNewSessions, projectName: project.name,\n"
        + "      copyRepositoryFolder: agentLauncher.worktree(of: id)?.repositoryToplevel, missingFolders: missingFolders)",
      "the one gate")
    for file in ["Sessions/SessionsLane.swift", "Sessions/SessionGridView.swift"] {
      let view = try app(file)
      XCTAssertFalse(view.contains("MissingFolderLaunchGate.relaunchBlockedReason("), "\(file): a second copy of the gate")
      XCTAssertFalse(view.contains("func relaunchBlockedReason("), "\(file): a second copy of the gate")
    }

    let sessions = try app("Orchestration/AgentSessionsView.swift")
    XCTAssertTrue(
      sessions.contains(
        "canRelaunch: canRelaunch(asked.row, folderBlockedReason: asked.folderBlockedReason),\n"
          + "        relaunchHelp: asked.folderBlockedReason ?? relaunchHelp(asked.row),"))
    XCTAssertTrue(sessions.contains(".disabled(!canRelaunch(row, folderBlockedReason: folderBlockedReason))"), "the row's own")
    XCTAssertTrue(
      try body(of: "private var askedRow: (row: PreviousSessionRow, folderBlockedReason: String?)? {", in: sessions).contains(
        "if let row = sessions.thisProject.first(where: { $0.descriptor.id == id }) { return (row, folderBlockedReason) }\n"
          + "    return sessions.otherProjects.first { $0.descriptor.id == id }.map { ($0, nil) }"),
      "only this project's rows take its folder's reason, as the list passes it")
  }

  // MARK: The actions

  /// ⟲ R15: the cell's Sign In takes New Session's sign-in path — the one place that looks for the
  /// account's sign-in elsewhere first and raises the alert — never a sign-in of its own.
  func testTheGridsSignInRaisesR15sAlert() throws {
    let lane = try app("Sessions/SessionsLane.swift")
    let fix = try body(of: "private func fixFromRelaunchAsk() {", in: lane)
    XCTAssertTrue(fix.contains("case .signIn:\n      guard let subscription = grid.relaunchAskSignIn() else { return }\n      signInAfterPopover(subscription)"))
    XCTAssertTrue(
      fix.contains("case .install, .setUp:\n      grid.closeRelaunchAsk()\n      NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))"))
    XCTAssertTrue(try body(of: "private func signInFromPopover() {", in: lane).hasSuffix("\n    signInAfterPopover(subscription)"))

    let path = try body(of: "private func signInAfterPopover(_ subscription: Subscription) {", in: lane)
    let elsewhere = try XCTUnwrap(path.range(of: "if let running = SignInPane.running(subscription, registry: registry) {"))
    let alert = try XCTUnwrap(
      path.range(
        of: "case .elsewhere(let alert):\n          signInElsewhere = SignInElsewhereAsk(alert: alert, subscription: subscription, paneID: running)\n          return"))
    let start = try XCTUnwrap(path.range(of: "startSignIn(subscription)"))
    XCTAssertLessThan(elsewhere.lowerBound, alert.lowerBound)
    XCTAssertLessThan(alert.upperBound, start.lowerBound, "a sign-in starts before the check")
    XCTAssertEqual(lane.components(separatedBy: "startSignIn(").count - 1, 2, "a sign-in that skips the check")
    XCTAssertEqual(
      lane.components(separatedBy: "SignInPane.launch(").count - 1, 2, "the grid's (startSignIn) and the sheet's only")
  }

  /// ⟲ The sheet's Sign In shows the account's sign-in in its Launch tab, as the tab's own Sign In does:
  /// the running one wherever it runs (Help: "whichever project it runs in"), else a new one.
  func testTheSheetsSignInShowsInTheLaunchTab() throws {
    let sessions = try app("Orchestration/AgentSessionsView.swift")
    XCTAssertTrue(
      sessions.contains("case .signIn:\n      guard let subscription = relaunchAsk.signIn() else { return }\n      onSignIn(subscription)"))
    let sheet = try app("Orchestration/AgentsSheet.swift")
    XCTAssertTrue(sheet.contains("signInRequest = subscription\n            self.tab = .launch"))
    XCTAssertTrue(sheet.contains("isShown: isShown, signInRequest: $signInRequest)"))
    let launch = try app("Orchestration/AgentLaunchView.swift")
    XCTAssertTrue(
      launch.contains(
        ".onChange(of: signInRequest.wrappedValue) { _, request in\n      guard let request else { return }\n"
          + "      signInRequest.wrappedValue = nil\n      signIn(request)"))
    XCTAssertTrue(launch.contains("guard let pane = try sessions.launchSignIn(subscription, project: project) else {"))
  }

  /// ⟲ review-relaunch2 r3 NIT: the "Make <other> my default" box keeps its check while the popover turns
  /// into "can't tell" and back to the ask for the same session. The ask's view is built anew each time,
  /// so its owner's prompt keeps the box (`RelaunchProviderPrompt.makesDefault`, tested there: unchecked
  /// whenever a popover opens) — the grid's and the sheet's alike — and the view reads and writes only
  /// that. A launch form passes none and keeps its own.
  func testTheBoxKeepsItsCheckForTheSessionsPopover() throws {
    let ask = try app("Orchestration/ProviderAskView.swift")
    XCTAssertTrue(ask.contains("var makesDefault: Binding<Bool>?"))
    XCTAssertTrue(ask.contains("private var makesDefaultChoice: Binding<Bool> {\n    makesDefault ?? $makesDefaultHere\n  }"))
    XCTAssertTrue(ask.contains("Button(switchTitle) { onSwitch(makesDefaultChoice.wrappedValue) }"), "Use <other> reads another box")
    XCTAssertTrue(ask.contains("Toggle(makeDefaultTitle, isOn: makesDefaultChoice)"), "the box shows another state")
    XCTAssertEqual(ask.components(separatedBy: "makesDefaultHere").count - 1, 2, "the view's own state used past the owner's")

    let popover = try app("Orchestration/RelaunchAskView.swift")
    XCTAssertTrue(popover.contains("@Binding var makesDefault: Bool"))
    XCTAssertTrue(popover.contains("makesDefault: $makesDefault, onFix: onFix, onSwitch: onSwitch)"), "the ask keeps its own box")

    XCTAssertTrue(try app("Sessions/SessionsLane.swift").contains("makesDefault: $grid.relaunchAskMakesDefault,"))
    XCTAssertTrue(
      try app("Sessions/SessionGridModel.swift").contains(
        "var relaunchAskMakesDefault: Bool {\n    get { relaunchAsk.makesDefault }\n    set { relaunchAsk.makesDefault = newValue }\n  }"))
    XCTAssertTrue(try app("Orchestration/AgentSessionsView.swift").contains("makesDefault: $relaunchAsk.makesDefault,"))
  }

  /// ⟲ "Use <other>" checks the facts now (R13) and starts a NEW session in the same kind of place: the
  /// grid's through the form's own starts, which claim focus (R2). Its checkbox makes the provider the
  /// default (R14) only once the new session has started (corc NIT). The grid's goes through the start
  /// History's ask uses too (`startOther`), at the place `useOtherStart` decides.
  func testUseOtherStartsANewSessionInTheSameKindOfPlace() throws {
    let lane = try app("Sessions/SessionsLane.swift")
    let use = try body(of: "private func useOtherFromRelaunchAsk(makeDefault: Bool) {", in: lane)
    XCTAssertTrue(use.contains("guard let change = grid.relaunchAskUseOther(now: source.relaunchReadiness(for: old)) else { return }"))
    XCTAssertTrue(
      use.contains(
        "startOther(change, at: useOtherStart(agentOf: change.session, replacing: change.session), makeDefault: makeDefault)"))
    let start = try body(
      of: "private func startOther(_ change: RelaunchSwitch, at start: UseOtherStart, makeDefault: Bool) {", in: lane)
    XCTAssertTrue(start.contains("let makesDefault = { if makeDefault { settings.defaultProvider = change.to } }"))
    XCTAssertEqual(start.components(separatedBy: "defaultProvider = ").count - 1, 1, "the default moves before the start")
    XCTAssertTrue(start.contains("source.newSessionAccount(on: change.to, keeping: change.from.workspace)"))
    XCTAssertTrue(
      start.contains(
        "case .at(.ownCopy):\n        launchAgentInOwnCopy(subscription, model: model, taskName: nil, onStarted: makesDefault)\n"
          + "      case .at(.folder):\n        launchAgentInFolder(subscription, model: model, onStarted: makesDefault)"))
    XCTAssertTrue(
      try body(of: "private func useOtherStart(agentOf pane: UUID, replacing: UUID?) -> UseOtherStart {", in: lane).contains(
        "UseOtherStart.of(\n      inOwnCopy: agentLauncher.worktree(of: pane) != nil, folder: project.url.path,\n"
          + "      liveLaunchDirectories: agentLauncher.liveLaunchDirectories(excluding: replacing))"))
    let folder = try body(
      of: "private func launchAgentInFolder(\n    _ subscription: Subscription, model: String, onStarted: @escaping () -> Void = {}\n  ) {",
      in: lane)
    let started = try XCTUnwrap(folder.range(of: "onStarted()"))
    XCTAssertLessThan(
      try XCTUnwrap(folder.range(of: "let outcome = try await agentLauncher.launch(")).upperBound, started.lowerBound)

    let sessions = try app("Orchestration/AgentSessionsView.swift")
    let row = try body(
      of: "private func useOtherFromRelaunchAsk(_ descriptor: AgentSessionDescriptor, makeDefault: Bool) {", in: sessions)
    XCTAssertTrue(row.contains("relaunchAsk.useOther(now: source.relaunchReadiness(for: descriptor.subscription))"))
    // The start itself is `startOther` (the Agents sheet's P7 question comes before it, CT-174).
    let sheetStart = try body(of: "private func startOther(_ ask: UseOtherAsk, at place: UseOtherPlace) {", in: sessions)
    let launched = try XCTUnwrap(sheetStart.range(of: "outcome = try await launcher.launchInOwnCopy("))
    let makesDefault = try XCTUnwrap(
      sheetStart.range(of: "if ask.makeDefault { app.settings.defaultProvider = ask.subscription.provider }"))
    XCTAssertLessThan(launched.upperBound, makesDefault.lowerBound, "the default moves before the start")
    // R14: the default moves in one place in the whole file, after the start (never before the question).
    XCTAssertEqual(sessions.components(separatedBy: "defaultProvider = ").count - 1, 1, "a default set past the start")
    XCTAssertTrue(
      sheetStart.contains(
        "case .folder:\n          outcome = try await launcher.launch(\n"
          + "            subscription: ask.subscription, model: ask.model, project: descriptor.project)"))
  }

  /// ⟲ review-hres S7 (P7): the grid's "Use <other>" into a folder another live agent works in asks New
  /// Session's question first, and only its answer starts the session; Cancel starts nothing. The cell's
  /// exited session never counts: the new one takes its place (`UseOtherStart`).
  func testUseOtherIntoASharedFolderAsksNewSessionsQuestionFirst() throws {
    let lane = try app("Sessions/SessionsLane.swift")
    let start = try body(
      of: "private func startOther(_ change: RelaunchSwitch, at start: UseOtherStart, makeDefault: Bool) {", in: lane)
    let asks = try XCTUnwrap(
      start.range(
        of: "case .confirmSharedFolder:\n        askSharedFolder(.useOther(subscription, model: model, onStarted: makesDefault))\n      }"))
    XCTAssertFalse(start[asks.lowerBound...].contains("launchAgentIn"), "the question starts a session itself")
    XCTAssertEqual(start.components(separatedBy: "launchAgentIn").count - 1, 2, "a start past the decision")
    XCTAssertTrue(
      try body(of: "private func launchInFolder(_ start: SharedFolderStart) {", in: lane).contains(
        "case .useOther(let subscription, let model, let onStarted):\n      launchAgentInFolder(subscription, model: model, onStarted: onStarted)"))
    XCTAssertTrue(
      try body(of: "private func launchInOwnCopy(_ start: SharedFolderStart) {", in: lane).contains(
        "case .useOther(let subscription, let model, let onStarted):\n"
          + "      launchAgentInOwnCopy(subscription, model: model, taskName: nil, onStarted: onStarted)"))
    let launcher = try app("Orchestration/AgentLauncher.swift")
    XCTAssertTrue(
      try body(of: "public func liveLaunchDirectories(excluding excluded: UUID? = nil) -> [String] {", in: launcher).contains(
        "tracker.allRecords.filter { live.contains($0.id) && $0.id != excluded }.map(\\.launchDirectory)"))
  }

  /// ⟲ review-hres SH1: New Session's own question keeps its buttons through the shared dialog — Use Own Copy
  /// makes the form's copy, Launch in Your Folder Anyway starts in the folder, Cancel starts nothing.
  func testNewSessionsOwnQuestionKeepsItsButtons() throws {
    let lane = try app("Sessions/SessionsLane.swift")
    XCTAssertTrue(
      lane.contains(
        ".confirmationDialog(\n      WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: sharedFolder.start\n"
          + "    ) { start in\n      Button(WorkspaceOverlap.useOwnCopyTitle) { launchInOwnCopy(start) }\n"
          + "      Button(WorkspaceOverlap.launchInFolderAnywayTitle) { launchInFolder(start) }\n"
          + "      Button(\"Cancel\", role: .cancel) { sharedFolder.closed() }\n"))
    XCTAssertTrue(
      try body(of: "private func launchInFolder(_ start: SharedFolderStart) {", in: lane).contains(
        "    switch start {\n    case .form:\n      launchAgentInFolder()\n    case .useOther("))
    XCTAssertTrue(
      try body(of: "private func launchInOwnCopy(_ start: SharedFolderStart) {", in: lane).contains(
        "    switch start {\n    case .form:\n      launchAgentInOwnCopy()\n    case .useOther("))
    let launch = try body(of: "private func launch() {", in: lane)
    XCTAssertTrue(launch.contains("if isOccupied {\n        askSharedFolder(.form)\n      } else {\n        launchAgentInFolder()\n      }"))
  }

  /// ⟲ review-hres SH2: every P7 ask in the lane goes through `askSharedFolder`, so a question SwiftUI dropped
  /// never blocks the next one (New Session's included): it goes down first and the new one goes up on the
  /// next run-loop turn (`SharedFolderQuestion`). An answer, Cancel or a dismissal takes it down.
  func testEveryLaneAskIsANewPresentation() throws {
    let lane = try app("Sessions/SessionsLane.swift")
    XCTAssertTrue(lane.contains("@State private var sharedFolder = SharedFolderQuestion<SharedFolderStart>()"))
    XCTAssertTrue(
      lane.contains(
        "private func askSharedFolder(_ start: SharedFolderStart) {\n    guard !sharedFolder.ask(start) else { return }\n"
          + "    DispatchQueue.main.async { askSharedFolder(start) }\n  }"))
    XCTAssertTrue(
      lane.contains("Binding(get: { sharedFolder.start != nil }, set: { if !$0 { sharedFolder.closed() } })"))
    XCTAssertEqual(lane.components(separatedBy: "sharedFolder.ask(").count - 1, 1, "an ask past the helper")
    XCTAssertEqual(lane.components(separatedBy: "askSharedFolder(").count - 1, 4, "the form's, the cell's, the helper's two")
  }

  // MARK: The Debug override (corc LOW-2, LOW-3)

  /// ⟲ The override is Debug-only, applies from its start, and with no delay that start is before the
  /// first read (`ReadinessOverride.start`).
  func testTheDebugOverrideWiring() throws {
    let source = try app("Orchestration/ProviderReadinessSource.swift")
    XCTAssertTrue(source.contains("return ReadinessBoard(facts: facts, forced: Date() >= Self.forcedFrom ? Self.forced : [:])"))
    XCTAssertTrue(source.contains("private static let forced = ReadinessOverride.parse(CommandLine.arguments, isAllowed: isOverrideAllowed)"))
    XCTAssertTrue(
      source.contains(
        "private static let forcedFrom = ReadinessOverride.start(\n"
          + "    delay: ReadinessOverride.delay(CommandLine.arguments, isAllowed: isOverrideAllowed), firstRead: Date())"))
    XCTAssertTrue(
      source.contains(
        "#if DEBUG\n    private static let isOverrideAllowed = true\n  #else\n    private static let isOverrideAllowed = false\n  #endif"))
  }
}
