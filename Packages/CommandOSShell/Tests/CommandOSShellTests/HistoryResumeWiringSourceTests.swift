import Foundation
import XCTest

/// The App has no test target: pins of History's Resume This Session (CT-151, Q116). The decision — which
/// rows get the button, on or off and why, and what a click resumes — is tested in OrchestrationCore
/// (`HistoryResumeTests`); these pin that the App asks it, and that the resume is Relaunch's own, as a new
/// agent. Comments are removed first.
final class HistoryResumeWiringSourceTests: XCTestCase {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private static func code(_ file: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  private static func assertOrder(
    _ first: String, _ second: String, in body: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let a = try XCTUnwrap(body.range(of: first), "no \(first)", file: file, line: line)
    let b = try XCTUnwrap(body.range(of: second), "no \(second)", file: file, line: line)
    XCTAssertTrue(a.lowerBound < b.lowerBound, "\(first) must come before \(second)", file: file, line: line)
  }

  /// ⟲ The resume goes through Relaunch's own `resume` (its claim, transcript check and Codex route), from a
  /// NEW saved entry, as a new agent's first launch: the running agent's lineage is never read for it, its
  /// rotation never rolls back, its opt-out never carries, and nothing is rebuilt onto the running session.
  func testAResumeIsANewAgentThroughRelaunchsResume() throws {
    let launcher = try Self.code("Orchestration/AgentLauncher.swift")
    let entry = try Self.body(after: "public func resumeFromHistory(_ old: HistoryResume.Resume, besides runningPane: UUID)", in: launcher)
    XCTAssertTrue(entry.contains("let saved = old.savedEntry(id: UUID(), besides: running)"))
    XCTAssertTrue(entry.contains("try await resume("))
    XCTAssertTrue(entry.contains("asNewAgent: true"))
    XCTAssertFalse(entry.contains("RecoveredDescriptor"))
    let resume = try Self.body(after: "private func resume(", in: launcher)
    try Self.assertOrder("if asNewAgent {", "decision = .firstLaunch(paneID: newPaneID)", in: resume)
    try Self.assertOrder("decision = .firstLaunch(paneID: newPaneID)", "} else {", in: resume)
    try Self.assertOrder("} else {", "await automation?.relaunching(saved.agent)", in: resume)
    XCTAssertTrue(resume.contains("if !asNewAgent, case .newAgent(let agent) = decision.identity {"))
  }

  /// ⟲ The facts are the grids' agent panes (never a hidden successor's), the live ones, the saved sessions
  /// and this Mac's accounts; the service decides on the lineage read again at the click.
  func testTheServiceDecidesByTheFactsOfTheClick() throws {
    let facts = try Self.code("Orchestration/Rotation/AgentLauncher+HistoryResume.swift")
    XCTAssertTrue(facts.contains("shown: tracker.allRecords.filter { paneCollection.pane($0.id) != nil }"))
    XCTAssertTrue(facts.contains("live: paneCollection.livePaneIDs"))
    XCTAssertTrue(facts.contains("accounts: toolchain.accounts"))
    let service = try Self.code("Orchestration/Rotation/RotationService+HistoryResume.swift")
    let click = try Self.body(
      after: "func resumeSession(_ generation: Generation, pane: UUID, sharedFolderConfirmed: Bool) async -> HistoryResume.Outcome",
      in: service)
    try Self.assertOrder("case .loaded(let lineage) = await history(pane: pane)", "HistoryResume.action(for: generation", in: click)
    XCTAssertTrue(click.contains("launcher.resumeFromHistory(old, besides: pane)"))
    try Self.assertOrder("case .focus(let open):", "return .focus(open)", in: click)
    let display = try Self.body(after: "func historyDisplay(pane: UUID, lineage: AgentLineage)", in: service)
    XCTAssertTrue(display.contains("HistoryResume.display(lineage, facts: $0)"))
  }

  /// ⟲ Each row shows the decision's button inside the rows' loop (review-hres S3): off says why under it,
  /// and "Resuming…" while it runs. A conversation open in a pane is focused by the grid after the sheet
  /// closes; a new pane joins the grid with the click's focus claim.
  func testTheSheetShowsEachRowsButtonAndTheGridShowsThePane() throws {
    let views = try Self.code("Orchestration/Rotation/HistoryResumeViews.swift")
    let rows = try Self.body(after: "ForEach(rows) { row in", in: views)
    XCTAssertTrue(
      rows.contains("if let button = buttons[row.generation] {\n              resumeButton(button, generation: row.generation)"))
    let button = try Self.body(
      after: "private func resumeButton(_ button: HistoryResume.Button, generation: Generation) -> some View", in: views)
    XCTAssertTrue(button.contains("Button(\"Resume This Session\") { onResume(generation) }"))
    XCTAssertTrue(button.contains(".disabled(button != .available || resuming != nil)"))
    try Self.assertOrder("if case .unavailable(let reason) = button {", "Text(reason).font(.caption)", in: button)
    try Self.assertOrder("if resuming == generation {", "Text(\"Resuming…\")", in: button)
    let sheets = try Self.code("Orchestration/Rotation/RotationSheets.swift")
    XCTAssertTrue(sheets.contains("let display = await automation.historyDisplay(pane: pane, lineage: lineage)"))
    let click = try Self.body(after: "private func resume(_ generation: Generation, sharedFolderConfirmed: Bool = false)", in: sheets)
    try Self.assertOrder("let claim = NewPaneFocus()", "await automation.resumeSession(", in: click)
    try Self.assertOrder("case .focus(let open):", "onFocus(open)", in: click)
    try Self.assertOrder("onDone()", "onFocus(open)", in: click)
    XCTAssertTrue(click.contains("onLaunched(pane, warning, claim)"))
    let grid = try Self.code("Sessions/SessionGridView.swift")
    XCTAssertTrue(grid.contains("onFocus: { grid.focus($0) }"))
    XCTAssertTrue(grid.contains("onLaunched: { grid.didLaunch($0, warning: $1, focus: $2) }"))
  }

  /// ⟲ review-hres S4 (R23): a click on an account known not ready asks first with Relaunch's own prompt and
  /// popover, and resumes nothing while the ask shows; its Sign In and "Use <other>" go by the lane's paths.
  func testAResumeAsksFirstAsARelaunchDoes() throws {
    let sheets = try Self.code("Orchestration/Rotation/RotationSheets.swift")
    XCTAssertTrue(sheets.contains("@State private var resumeAsk = RelaunchProviderPrompt()"))
    let clicked = try Self.body(after: "private func resumeClicked(_ generation: Generation)", in: sheets)
    try Self.assertOrder("switch resumeAsk.clicked(", "case .relaunch:\n      resume(generation)", in: clicked)
    let ask = try XCTUnwrap(clicked.range(of: "case .ask(let opened):"))
    XCTAssertFalse(clicked[ask.lowerBound...].contains("resume("), "the ask resumes nothing")
    XCTAssertTrue(sheets.contains("RelaunchAskPresenter(anchors: anchors, session: resumeAsk.session"))
    XCTAssertTrue(sheets.contains("RelaunchAskView("))
    let now = try Self.body(after: "private func resumeFromAsk()", in: sheets)
    XCTAssertTrue(now.contains("resumeAsk.relaunchNow(now: readiness(for: account))"))
    XCTAssertTrue(try Self.body(after: "private func fixFromAsk()", in: sheets).contains("askActions.signIn(subscription)"))
    XCTAssertTrue(
      try Self.body(after: "private func startOther(_ change: RelaunchSwitch, at place: UseOtherPlace, makeDefault: Bool)", in: sheets)
        .contains("askActions.useOther(change, place, makeDefault)"))
    let lane = try Self.code("Sessions/SessionsLane.swift")
    XCTAssertTrue(lane.contains("signIn: signInAfterPopover,"))
    XCTAssertTrue(lane.contains("useOtherStart: { useOtherStart(agentOf: $0, replacing: nil) }, useOther: useOtherFromHistory))"))
  }

  /// ⟲ review-hres M1 (P7): a folder another live agent uses gets New Session's shared-folder question
  /// first; only its Resume in Your Folder Anyway resumes, and Cancel starts nothing. L10: each button gets
  /// its ask from `presenting:`, never by reading `confirming`, which SwiftUI may clear first. SH2: the ask
  /// is a new presentation (`askSharedFolder`).
  func testASharedFolderAsksNewSessionsQuestionFirst() throws {
    let sheets = try Self.code("Orchestration/Rotation/RotationSheets.swift")
    let click = try Self.body(after: "private func resume(_ generation: Generation, sharedFolderConfirmed: Bool = false)", in: sheets)
    try Self.assertOrder("case .confirmSharedFolder:", "askSharedFolder(.resume(generation))", in: click)
    XCTAssertTrue(
      sheets.contains(
        ".confirmationDialog(\n      WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: confirming.start\n"
          + "    ) { ask in\n      switch ask {\n      case .resume(let generation):\n"
          + "        Button(HistoryResume.resumeInFolderAnyway) { resume(generation, sharedFolderConfirmed: true) }\n"
          + "      case .useOther(let change, let makeDefault):\n"
          + "        Button(WorkspaceOverlap.useOwnCopyTitle) { startOther(change, at: .ownCopy, makeDefault: makeDefault) }\n"
          + "        Button(WorkspaceOverlap.launchInFolderAnywayTitle) { startOther(change, at: .folder, makeDefault: makeDefault) }\n"
          + "      }\n      Button(\"Cancel\", role: .cancel) { confirming.closed() }\n"
          + "    } message: { _ in\n      Text(WorkspaceOverlap.warningMessage)\n    }"))
    XCTAssertFalse(sheets.contains("= confirming"), "an action reads the state")
    XCTAssertEqual(sheets.components(separatedBy: "sharedFolderConfirmed: true)").count - 1, 1)
    XCTAssertTrue(
      sheets.contains(
        "private func askSharedFolder(_ ask: HistorySharedFolderAsk) {\n    guard !confirming.ask(ask) else { return }\n"
          + "    DispatchQueue.main.async { askSharedFolder(ask) }\n  }"))
    XCTAssertEqual(sheets.components(separatedBy: "confirming.ask(").count - 1, 1, "an ask past the helper")
    let service = try Self.code("Orchestration/Rotation/RotationService+HistoryResume.swift")
    XCTAssertTrue(
      service.contains("HistoryResume.action(for: generation, in: lineage, facts: $0, sharedFolderConfirmed: sharedFolderConfirmed)"))
  }

  /// ⟲ review-hres S7 + SH2 (P7): the Resume ask's "Use <other>" into a folder another live agent works in asks
  /// New Session's question INSIDE the sheet, before it closes; only an answer closes the sheet, and the lane
  /// then starts at the answer's place with no second question. The agent's running session counts: the lane
  /// decides with nothing excluded.
  func testUseOtherFromTheAskAsksTheSharedFolderQuestionInTheSheet() throws {
    let sheets = try Self.code("Orchestration/Rotation/RotationSheets.swift")
    let use = try Self.body(after: "private func useOtherFromAsk(makeDefault: Bool)", in: sheets)
    XCTAssertTrue(
      use.contains(
        "switch askActions.useOtherStart(sheet.pane) {\n    case .at(let place):\n"
          + "      startOther(change, at: place, makeDefault: makeDefault)\n    case .confirmSharedFolder:\n"
          + "      DispatchQueue.main.async { askSharedFolder(.useOther(change, makeDefault: makeDefault)) }\n    }"))
    let asks = try XCTUnwrap(use.range(of: "case .confirmSharedFolder:"))
    XCTAssertFalse(use[asks.lowerBound...].contains("startOther("), "a start past P7's question")
    XCTAssertFalse(use.contains("onDone"), "the sheet closes before its question")
    XCTAssertEqual(
      try Self.body(after: "private func startOther(_ change: RelaunchSwitch, at place: UseOtherPlace, makeDefault: Bool)", in: sheets)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "onDoneThen { askActions.useOther(change, place, makeDefault) }")
    let lane = try Self.code("Sessions/SessionsLane.swift")
    XCTAssertTrue(
      try Self.body(after: "private func useOtherFromHistory(_ change: RelaunchSwitch, place: UseOtherPlace, makeDefault: Bool)", in: lane)
        .contains("startOther(change, at: .at(place), makeDefault: makeDefault)"))
    XCTAssertFalse(lane.contains("useOtherStart(agentOf: $0, replacing: $0)"), "History's running session excluded")
    let views = try Self.code("Orchestration/Rotation/HistoryResumeViews.swift")
    XCTAssertTrue(views.contains("var useOtherStart: (UUID) -> UseOtherStart = { _ in .confirmSharedFolder }"))
    XCTAssertTrue(
      views.contains("var useOther: (_ change: RelaunchSwitch, _ place: UseOtherPlace, _ makeDefault: Bool) -> Void"))
  }

  /// ⟲ review-hres SH2: the ask's Sign In and "Use <other>" run in the lane only once the sheet has CLOSED —
  /// the grid's onDismiss — so the R15 alert or a launch problem they bring up never comes while the sheet
  /// animates out, when SwiftUI may drop it. What a close leaves runs once, and only at that sheet's close.
  func testTheAsksActionsRunOnceTheSheetHasClosed() throws {
    let sheets = try Self.code("Orchestration/Rotation/RotationSheets.swift")
    let fix = try Self.body(after: "private func fixFromAsk()", in: sheets)
    XCTAssertTrue(fix.contains("guard let subscription = resumeAsk.signIn() else { return }\n      onDoneThen { askActions.signIn(subscription) }"))
    XCTAssertFalse(fix.contains("onDone()"), "the sign-in starts while the sheet goes")
    XCTAssertEqual(sheets.components(separatedBy: "askActions.signIn(").count - 1, 1)
    XCTAssertEqual(sheets.components(separatedBy: "askActions.useOther(").count - 1, 1)
    let grid = try Self.code("Sessions/SessionGridView.swift")
    XCTAssertTrue(grid.contains(".sheet(item: automationSheet, onDismiss: grid.automationSheetClosed) { sheet in"))
    XCTAssertTrue(grid.contains("onDoneThen: { if isCurrent() { grid.closeAutomationSheet(then: $0) } },"))
    // LO4: tied to its showing (`SheetFollowUp`): each new sheet is a new showing that drops what an earlier
    // one left, and the onDismiss runs only what this showing left.
    let model = try Self.code("Sessions/SessionGridModel.swift")
    XCTAssertTrue(model.contains("@ObservationIgnored private var afterAutomationSheet = SheetFollowUp<() -> Void>()"))
    XCTAssertTrue(
      try Self.body(after: "var automationSheet: PaneAutomationSheet?", in: model).contains(
        "if automationSheet != nil, automationSheet?.id != oldValue?.id {\n        shownSheet = afterAutomationSheet.presented()\n      }"))
    let close = try Self.body(after: "func closeAutomationSheet(then action: @escaping () -> Void)", in: model)
    try Self.assertOrder(
      "if let shownSheet { afterAutomationSheet.leave(action, by: shownSheet) }", "automationSheet = nil", in: close)
    XCTAssertEqual(
      try Self.body(after: "func automationSheetClosed()", in: model).trimmingCharacters(in: .whitespacesAndNewlines),
      "guard let shownSheet else { return }\n    afterAutomationSheet.dismissed(shownSheet)?()")
    for (call, count) in [("shownSheet = ", 1), ("afterAutomationSheet.presented()", 1), ("afterAutomationSheet.leave(", 1)] {
      XCTAssertEqual(model.components(separatedBy: call).count - 1, count, call)
    }
  }

  /// A History replacement gets fresh row, button and ask state before its async read. A cutover keeps
  /// the outer sheet showing but resets the History child for the successor pane. Late Resume results
  /// cannot close or focus the replacement's panel. A completed launch still enters the grid. An automatic
  /// cutover preserves the owner’s focus claim, while a different opening cancels it.
  func testHistoryPresentationIdentityAndLateResumeGuard() throws {
    let sheet = try Self.code("Orchestration/Context/PaneAutomationSheet.swift")
    XCTAssertTrue(sheet.contains("kind == .history ? \"\\(kind.rawValue):\\(presentation.uuidString)\" : kind.rawValue"))
    let follow = try Self.code("Orchestration/Rotation/PaneAutomationSheet+Follow.swift")
    XCTAssertTrue(follow.contains("presentation: presentation"), "a cutover keeps the showing")
    let grid = try Self.code("Sessions/SessionGridView.swift")
    let history = try Self.body(after: "private func automationSheetBody(_ sheet: PaneAutomationSheet) -> some View", in: grid)
    XCTAssertTrue(history.contains("grid.automationSheet?.id == sheet.id && grid.automationSheet?.pane == sheet.pane"))
    XCTAssertTrue(history.contains(".id(\"\\(sheet.id):\\(sheet.pane.uuidString)\")"))
    XCTAssertTrue(history.contains("onDone: { if isCurrent() { done() } }"))
    XCTAssertTrue(history.contains("onDoneThen: { if isCurrent() { grid.closeAutomationSheet(then: $0) } }"))
    let sheets = try Self.code("Orchestration/Rotation/RotationSheets.swift")
    let resume = try Self.body(after: "private func resume(_ generation: Generation, sharedFolderConfirmed: Bool = false)", in: sheets)
    XCTAssertTrue(resume.contains("guard isCurrent(), resuming == nil else { return }"))
    try Self.assertOrder(
      "await automation.resumeSession(", "HistoryResumeDestination(opened: sheet, showing: showing())", in: resume)
    XCTAssertTrue(resume.contains("case .left: claim.cancel()"))
    XCTAssertTrue(resume.contains("if claim.wantsFocus {\n            onDoneShowing()"))
    XCTAssertTrue(resume.contains("onLaunched(pane, warning, claim)"))
    XCTAssertTrue(resume.contains("case .followed: onContinuedNotice(text, nil)"))
    XCTAssertTrue(resume.contains("case .samePane: askSharedFolder(.resume(generation))"))
    XCTAssertTrue(history.contains("showing: { grid.historyResumeShowing() }"))
    XCTAssertTrue(history.contains("grid.keepRowResume($0, presentation: sheet.presentation)"))
    XCTAssertTrue(history.contains("grid.showContinuedResume($0, confirmation: $1, presentation: sheet.presentation)"))
    XCTAssertTrue(resume.contains("onProblem(sheet.pane, text)"))
    XCTAssertTrue(history.contains("onProblem: { grid.showResumeProblem($1, about: $0) }"))
    let model = try Self.code("Sessions/SessionGridModel.swift")
    let boundary = try Self.body(after: "func historyResumeShowing() -> PaneAutomationSheet?", in: model)
    try Self.assertOrder("refresh()", "return automationSheet", in: boundary)
    let refresh = try Self.body(after: "func refresh()", in: model)
    try Self.assertOrder("agentLauncher.takeCellReplacements(projectID: project.id)",
                         "automationSheet?.following(replacements)", in: refresh)
    XCTAssertTrue(refresh.contains("showContinuedResume(pendingRowResume.message"))
    let launch = try Self.body(after: "func didLaunch(_ id: UUID, warning: String?, focus claim: NewPaneFocus)", in: model)
    try Self.assertOrder("didLaunch(id, focus: claim)", "actionBanner.show(warning, about: id)", in: launch)
    XCTAssertTrue(launch.contains("if panes[id] != nil"))
    let problem = try Self.body(after: "func showResumeProblem(_ message: String, about id: UUID)", in: model)
    XCTAssertTrue(problem.contains("refresh()\n    if panes[id] != nil && actionBanner.message == nil { actionBanner.show(message, about: id) }"))
  }

  /// ⟲ review-hres S5: the resumed agent starts with "Don't Rotate This Session" on, saved like the menu's.
  /// L13: on for this run before its save is tried, so a save that fails never leaves it rotating, and the
  /// row's warning then says so.
  func testAResumedAgentStartsWithRotationOff() throws {
    let service = try Self.code("Orchestration/Rotation/RotationService+HistoryResume.swift")
    let click = try Self.body(
      after: "func resumeSession(_ generation: Generation, pane: UUID, sharedFolderConfirmed: Bool) async -> HistoryResume.Outcome",
      in: service)
    try Self.assertOrder(
      "let outcome = try await launcher.resumeFromHistory(old, besides: pane)",
      "let isOptOutSaved = hub.agent(ofPane: outcome.id).map { hub.startOptedOut($0.agentID) } ?? true", in: click)
    XCTAssertTrue(
      click.contains(
        "return .launched(\n          outcome.id, warning: HistoryResume.launchedWarning(outcome.persistenceWarning, isOptOutSaved: isOptOutSaved))"))
    let hub = try Self.code("Orchestration/Automation/AgentAutomationHub.swift")
    let start = try Self.body(after: "func startOptedOut(_ agent: AgentID) -> Bool", in: hub)
    try Self.assertOrder("planner.holdRotationOptOut(agent: agent)", "guard let launcher else { return false }", in: start)
    try Self.assertOrder("guard let launcher else { return false }", "try launcher.setRotationOptOut(true, agent: agent)", in: start)
    try Self.assertOrder("try launcher.setRotationOptOut(true, agent: agent)", "return true", in: start)
    XCTAssertEqual(start.components(separatedBy: "planner.").count - 1, 1, "the hold depends on the save")
    let planner = try Self.code("Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    XCTAssertTrue(
      try Self.body(after: "func holdRotationOptOut(agent: AgentID)", in: planner).contains(
        "lock.withLock { optOuts = optOuts.setting(true, agent: agent) }"))
  }

  /// ⟲ review-hres S6: History stays reachable on an EXITED agent pane — the way back after the Own-copy
  /// reason's steps (end the CLI inside its pane, keep the pane). The pane menu shows for any pane whose
  /// agent the launcher still tracks, never asking whether it exited; History is offered before every other
  /// gate; and in the App a pane's record goes in two places only (review-hres L12): its close, and a
  /// rotation's adopt, which drops the predecessor's. Never an exited pane's there: a successor launch needs
  /// a running predecessor.
  func testHistoryStaysReachableOnAnExitedPane() throws {
    let presenter = try Self.code("Orchestration/Context/PaneAutomationPresenter.swift")
    let hasMenu = try Self.body(after: "func hasPaneMenu(_ pane: SessionPane) -> Bool", in: presenter)
    XCTAssertTrue(hasMenu.contains("return automation?.hub.agent(ofPane: pane.id) != nil"))
    XCTAssertFalse(hasMenu.contains("exit"), "the menu never asks whether the pane exited")
    let controller = try Self.code("Orchestration/Automation/AgentAutomationController.swift")
    let availability = try Self.body(
      after: "func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability", in: controller)
    let historyFirst = "if action == .rotationOptOut || action == .history { return .available }"
    try Self.assertOrder("guard let agent = hub.agent(ofPane: pane)", historyFirst, in: availability)
    try Self.assertOrder(historyFirst, "if let offReason = hub.offReason", in: availability)
    let launcher = try Self.code("Orchestration/AgentLauncher.swift")
    XCTAssertTrue(
      try Self.body(after: "public func agent(of id: UUID) -> AgentRef?", in: launcher).contains("tracker.record(for: id)?.agent"))
    XCTAssertEqual(launcher.components(separatedBy: "tracker.remove(").count - 1, 1)
    XCTAssertTrue(try Self.body(after: "public func close(_ id: UUID)", in: launcher).contains("tracker.remove(id)"))
    let successor = try Self.code("Orchestration/AgentLauncher+Successor.swift")
    XCTAssertEqual(successor.components(separatedBy: "tracker.remove(").count - 1, 1)
    XCTAssertTrue(
      try Self.body(after: "private func show(_ record: AgentSessionRecord, replacing predecessorPaneID: UUID) -> Bool", in: successor)
        .contains("tracker.remove(predecessorPaneID)"))
    let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
      .compactMap { $0 as? URL }
      .filter { $0.pathExtension == "swift" }
    XCTAssertGreaterThan(files.count, 50, "the scan found almost no files")
    let removals = try files.reduce(0) { count, file in
      let source = ToolbarSourcePin.withoutComments(try String(contentsOf: file, encoding: .utf8))
      return count + source.components(separatedBy: "tracker.remove(").count - 1
    }
    XCTAssertEqual(removals, 2, "a pane's record goes somewhere else too")
  }
}
