import Foundation
import XCTest

/// Review LOW-2 of QA pass 5: while a project's folder was missing, three paths stayed on: Relaunch on a
/// tile, a New Session popover already open when the folder went, and the Agents… sheet. A click only
/// then failed, with the launcher's "Launch failed: The folder … no longer exists." (`SessionLauncher`
/// checks the folder before it spawns; nothing ran there). Each now follows `MissingFolderLaunchGate`
/// (its tests cover the rule): the action is off up front and says why. The App has no test target, so
/// pin the wiring in the source. Line comments are removed first.
final class MissingFolderLaunchSourceTests: XCTestCase {
  private static let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private func code(_ path: String) throws -> String {
    try String(contentsOf: Self.repository.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// ⟲ Relaunch on every tile is off while the folder is missing — an Own-copy agent's too, whose
  /// resume first locks the copy with git in the missing folder (re-review MED-1) — and its tooltip
  /// gives the reason. An Own-copy tile is also off while its repository's folder is missing
  /// (review-nitssessions round 3), as AppModel's missing-folder check found it. The rule lives once, in
  /// the grid's model: the tile and its Relaunch popover both ask it (review-relaunch2 r3 NIT: two
  /// copies, each with its own pin, could drift apart).
  func testRelaunchIsOffWhileTheFolderIsMissing() throws {
    let model = try code("App/Sources/Sessions/SessionGridModel.swift")
    XCTAssertTrue(
      model.contains(
        "func relaunchBlockedReason(of id: UUID, offersNewSessions: Bool, missingFolders: Set<String>) -> String? {\n"
          + "    MissingFolderLaunchGate.relaunchBlockedReason(\n"
          + "      offersNewSessions: offersNewSessions, projectName: project.name,\n"
          + "      copyRepositoryFolder: agentLauncher.worktree(of: id)?.repositoryToplevel, missingFolders: missingFolders)\n"
          + "  }"))
    let grid = try code("App/Sources/Sessions/SessionGridView.swift")
    XCTAssertTrue(
      grid.contains(
        "relaunchBlockedReason: grid.relaunchBlockedReason(\n"
          + "        of: pane.id, offersNewSessions: offersNewSessions, missingFolders: app.missingRepositoryFolders),"),
      "each tile gets the reason")
    for file in ["App/Sources/Sessions/SessionGridView.swift", "App/Sources/Sessions/SessionsLane.swift"] {
      let view = try code(file)
      XCTAssertFalse(view.contains("MissingFolderLaunchGate.relaunchBlockedReason("), "\(file): a second copy of the rule")
      XCTAssertFalse(view.contains("func relaunchBlockedReason("), "\(file): a second copy of the rule")
    }
    XCTAssertFalse(grid.contains("relaunchBlockedReason: folderBlockedReason,"), "the repository folder is ignored")
    XCTAssertFalse(grid.contains("runsInOwnCopy"), "no Own-copy exception")
    XCTAssertFalse(grid.contains("== nil ? folderBlockedReason"), "no Own-copy exception")
    let cell = try code("App/Sources/Sessions/SessionCellView.swift")
    XCTAssertTrue(cell.contains("relaunchHelp: relaunchBlockedReason\n        ??"), "the tooltip says why")
    XCTAssertTrue(cell.contains("canRelaunch: relaunchBlockedReason == nil,"))
    let header = try code("Packages/SessionPaneCore/Sources/SessionPaneCore/UI/SessionCellHeader.swift")
    XCTAssertTrue(header.contains(".disabled(!canRelaunch)\n    .help(relaunchHelp)"), "greyed out, tooltip kept")
  }

  /// ⟲ Review-lows LOW-1: the Own copies' repository folders are looked for by AppModel's one
  /// missing-folder check — single-flight, polled only while CommandOS is active (`MissingFolderPoll`)
  /// — on a thread of its own, never the shared pool. The grid only reads the answer.
  func testTheRepositoryFoldersAreCheckedWithTheRecentsWhileActive() throws {
    let model = try code("App/Sources/AppModel.swift")
    let start = try XCTUnwrap(model.range(of: "private func startMissingCheck(_ generation: Int) {"))
    let end = try XCTUnwrap(model.range(of: "\n  }\n", range: start.upperBound..<model.endIndex))
    let check = model[start.upperBound..<end.lowerBound]
    XCTAssertTrue(check.contains("let repositories = copyRepositoryFolders"))
    XCTAssertTrue(check.contains("let missing = await OwnThread.run {"), "the stats run on a thread of their own")
    XCTAssertTrue(check.contains("MissingFolderLaunchGate.missingFolders(among: repositories)"))
    XCTAssertFalse(check.contains("Task.detached"), "a stat must not block a shared-pool thread")
    XCTAssertTrue(
      model.contains("if missingRepositories != missingRepositoryFolders { missingRepositoryFolders = missingRepositories }"))
    let grid = try code("App/Sources/Sessions/SessionGridView.swift")
    for poll in [".task(id:", "Task.detached", "Task.sleep", "missingFolders(among:"] {
      XCTAssertFalse(grid.contains(poll), "the grid polls on its own: \(poll)")
    }
    let delegate = try code("App/Sources/AppDelegate.swift")
    XCTAssertTrue(delegate.contains("Self.appModel?.missingFolderPoll?.setActive(true)"))
    XCTAssertTrue(delegate.contains("Self.appModel?.missingFolderPoll?.setActive(false)"))
  }

  /// ⟲ A New Session popover open before the folder went: Launch and Sign In… are off, a note says why,
  /// and every start checks again in the project's words (the P7 question may have been up). Launch's
  /// rule lives in `canLaunch` (review-ask MED b added the ask's hold to it), and the popover's Launch
  /// checks it again. The ask's Sign In is off; its Install and Set Up open a web page, never a session
  /// in the folder.
  func testAnOpenNewSessionPopoverStartsNothing() throws {
    let lane = try code("App/Sources/Sessions/SessionsLane.swift")
    XCTAssertTrue(
      lane.contains("MissingFolderLaunchGate.blockedReason(offersNewSessions: offersNewSessions, projectName: project.name)"))
    XCTAssertTrue(lane.contains("canLaunch: canLaunch, onLaunch: launchFromPopover)"))
    XCTAssertTrue(
      lane.contains(
        "private var canLaunch: Bool {\n    folderBlockedReason == nil && launchBlockedReason == nil"
          + " && !ownCopyLaunch.isBusy && !isStartingShell\n      && !folderLaunch.isBusy && !draft.holdsLaunch\n  }"))
    XCTAssertTrue(lane.contains("private func launchFromPopover() {\n    guard canLaunch else { return }"))
    XCTAssertTrue(lane.contains("canSignIn: folderBlockedReason == nil,"))
    XCTAssertTrue(lane.contains("if let folderBlockedReason {\n      notes.append(.init(text: folderBlockedReason"))
    for start in [
      "private func launchShell(_ command: String) {\n    guard isFolderThere() else { return }",
      "private func launchAgentInFolder() {\n    guard isFolderThere(),",
      "private func launchAgentInOwnCopy() {\n    guard isFolderThere(),",
      "DispatchQueue.main.async {\n      guard isFolderThere() else { return }",
      // The starts a Relaunch ask's "Use <other>" calls straight (R23), with no wrapper's check first.
      "_ subscription: Subscription, model: String, onStarted: @escaping () -> Void = {}\n  ) {\n"
        + "    guard isFolderThere() else { return }\n    guard !folderLaunch.isBusy else {",
      "_ subscription: Subscription, model: String, taskName: String?, onStarted: @escaping () -> Void = {}\n  ) {\n"
        + "    guard isFolderThere() else { return }\n    guard !ownCopyLaunch.isBusy else {",
    ] {
      XCTAssertTrue(lane.contains(start), start)
    }
    XCTAssertTrue(
      lane.contains(
        "private func isFolderThere() -> Bool {\n    guard let folderBlockedReason else { return true }\n"
          + "    launchError = folderBlockedReason\n    launchWarning = nil\n    return false\n  }"),
      "the check blocks and says why (review-nitssessions LOW-4)")
    XCTAssertTrue(
      try code("App/Sources/Sessions/NewSessionForm.swift").contains(
        "ProviderAskView(\n          ask: ask, currentDefault: defaultProvider, canSignIn: canSignIn,"))
    XCTAssertTrue(
      try code("App/Sources/Orchestration/ProviderAskView.swift").contains(".disabled(ask.fix == .signIn && !canSignIn)"))
  }

  /// ⟲ Agents ▸ Previous sessions agrees with the grid: this project's rows can't Relaunch while its
  /// folder is missing, an Own-copy row too (it failed at the copy's lock, re-review MED-1). Other
  /// projects' rows keep their own folder check.
  func testPreviousSessionsAgreeWithTheGrid() throws {
    let sessions = try code("App/Sources/Orchestration/AgentSessionsView.swift")
    XCTAssertTrue(
      sessions.contains("MissingFolderLaunchGate.blockedReason(offersNewSessions: offersNewSessions, projectName: project.name)"))
    XCTAssertTrue(
      sessions.contains("ForEach(sessions.thisProject) { row in\n          previousSessionRow(row, folderBlockedReason: folderBlockedReason)"))
    XCTAssertTrue(
      sessions.contains("ForEach(sessions.otherProjects) { row in\n            previousSessionRow(row, folderBlockedReason: nil)"))
    XCTAssertTrue(sessions.contains(".disabled(!canRelaunch(row, folderBlockedReason: folderBlockedReason))"), "greyed out")
    XCTAssertTrue(
      sessions.contains(
        "private func canRelaunch(_ row: PreviousSessionRow, folderBlockedReason: String?) -> Bool {\n"
          + "    folderBlockedReason == nil && row.unavailable == nil && !liveDescriptorIDs.contains(row.descriptor.id)\n"
          + "      && !relaunchingIDs.contains(row.descriptor.id)\n  }"),
      "greyed out while the folder is missing, the row's own place is gone, it runs, or it is relaunching")
    XCTAssertTrue(sessions.contains(".help(folderBlockedReason ?? relaunchHelp(row))"), "the tooltip says why")
  }

  /// ⟲ The Agents… sheet: Launch Agent and Sign In… are off, a line says why, and both check again.
  /// Launch Agent is also off while the ask shows (review-ask MED b).
  func testTheAgentsSheetStartsNothing() throws {
    let sheet = try code("App/Sources/Orchestration/AgentLaunchView.swift")
    XCTAssertTrue(
      sheet.contains("MissingFolderLaunchGate.blockedReason(offersNewSessions: offersNewSessions, projectName: project.name)"))
    XCTAssertTrue(
      sheet.contains(
        ".disabled(\n        folderBlockedReason != nil || launchBlockedReason != nil || pick.holdsLaunch || ownCopyLaunch.isBusy\n"
          + "          || folderLaunch.isBusy)"))
    XCTAssertTrue(sheet.contains("if let folderBlockedReason {\n        Text(folderBlockedReason)"))
    XCTAssertTrue(
      sheet.contains(
        "ProviderAskView(\n          ask: ask, currentDefault: app.settings.defaultProvider, canSignIn: folderBlockedReason == nil,"))
    XCTAssertTrue(sheet.contains("if let folderBlockedReason {\n      signInError = folderBlockedReason\n      return\n    }"))
    // Launch, Use Own Copy and Launch in Your Folder Anyway all start through this check.
    // A missing folder starts nothing and says why once, by the caption under Launch Agent.
    XCTAssertTrue(sheet.contains("launchError = nil\n    if folderBlockedReason != nil { return nil }"))
    XCTAssertEqual(sheet.components(separatedBy: "startableSubscription()").count - 1, 4, "the three starts and the declaration")
  }
}
