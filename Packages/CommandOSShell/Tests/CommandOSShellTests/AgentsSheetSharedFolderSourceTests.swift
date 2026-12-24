import Foundation
import XCTest

/// The App has no test target: pins of the Agents… sheet's shared-folder question (P7, CT-174's follow-up).
/// The decision (`UseOtherStart.of`, `WorkspaceOverlap`, `SharedFolderQuestion`) is tested in OrchestrationCore
/// and CommandOSShell; these pin that both start paths of the sheet ask it, inside the sheet, with New
/// Session's words. Comments are removed first.
final class AgentsSheetSharedFolderSourceTests: XCTestCase {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Orchestration")

  private static func code(_ file: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8))
  }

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

  private static func count(_ needle: String, in code: String) -> Int {
    code.components(separatedBy: needle).count - 1
  }

  // MARK: The Launch tab

  /// ⟲ The Launch click asks when another live agent works in the folder, and starts at once when none does;
  /// the only start in the folder is `launchInFolder`, which the question's button and the quiet case share.
  func testTheLaunchTabAsksWhenAnotherAgentIsLive() throws {
    let view = try Self.code("AgentLaunchView.swift")
    let launch = try Self.body(after: "private func launch()", in: view)
    XCTAssertTrue(
      launch.contains(
        "UseOtherStart.of(\n      inOwnCopy: false, folder: project.url.path, liveLaunchDirectories: launcher.liveLaunchDirectories())"))
    XCTAssertTrue(
      launch.contains("switch start {\n    case .at:\n      launchInFolder()\n    case .confirmSharedFolder:\n      askSharedFolder(.form)\n    }"))
    XCTAssertEqual(Self.count("launcher.launch(", in: view), 1, "a start past P7's question")
    XCTAssertTrue(try Self.body(after: "private func launchInFolder()", in: view).contains("launcher.launch("))
    XCTAssertEqual(Self.count("launcher.launchInOwnCopy(", in: view), 1)
    XCTAssertTrue(try Self.body(after: "private func launchInOwnCopy()", in: view).contains("launcher.launchInOwnCopy("))
  }

  /// ⟲ New Session's words and buttons, answered inside the sheet; Cancel starts nothing.
  func testTheLaunchTabsQuestionHasNewSessionsWordsAndButtons() throws {
    let view = try Self.code("AgentLaunchView.swift")
    XCTAssertTrue(
      view.contains(
        "WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: sharedFolder.start\n    ) { _ in\n"
          + "      Button(WorkspaceOverlap.useOwnCopyTitle) { launchInOwnCopy() }\n"
          + "      Button(WorkspaceOverlap.launchInFolderAnywayTitle) { launchInFolder() }\n"
          + "      Button(\"Cancel\", role: .cancel) { sharedFolder.closed() }\n"
          + "    } message: { _ in\n      Text(WorkspaceOverlap.warningMessage)"))
  }

  /// ⟲ SH2: every ask goes through `askSharedFolder`, a new presentation, so a question SwiftUI dropped never
  /// leaves state stuck; and nothing here asks after a dismissal (no `dismiss`, no sheet follow-up).
  func testTheLaunchTabsAskIsANewPresentation() throws {
    let view = try Self.code("AgentLaunchView.swift")
    XCTAssertTrue(view.contains("@State private var sharedFolder = SharedFolderQuestion<SharedFolderStart>()"))
    XCTAssertTrue(
      view.contains(
        "private func askSharedFolder(_ start: SharedFolderStart) {\n    guard !sharedFolder.ask(start) else { return }\n"
          + "    DispatchQueue.main.async { askSharedFolder(start) }\n  }"))
    XCTAssertTrue(
      view.contains("Binding(get: { sharedFolder.start != nil }, set: { if !$0 { sharedFolder.closed() } })"))
    XCTAssertEqual(Self.count("sharedFolder.ask(", in: view), 1, "an ask past the helper")
    XCTAssertEqual(Self.count("askSharedFolder(", in: view), 3, "the click's, the helper's and its retry")
    XCTAssertFalse(view.contains("dismiss"))
    XCTAssertFalse(view.contains("SheetFollowUp"))
  }

  // MARK: The Sessions tab's "Use <other>"

  /// ⟲ The ask's "Use <other>" decides with `UseOtherStart` — the saved session never counts, an Own-copy
  /// session starts in a copy — and asks when another live agent works in the folder. The only starts are in
  /// `startOther`, after the question's answer or the quiet case.
  func testUseOtherFromTheRelaunchAskAsksWhenAnotherAgentIsLive() throws {
    let view = try Self.code("AgentSessionsView.swift")
    let use = try Self.body(after: "private func useOtherFromRelaunchAsk(", in: view)
    XCTAssertTrue(
      use.contains(
        "UseOtherStart.of(\n      inOwnCopy: descriptor.worktree != nil, folder: descriptor.project.url.path,\n"
          + "      liveLaunchDirectories: launcher.liveLaunchDirectories(excluding: descriptor.id))"))
    XCTAssertTrue(
      use.contains(
        "switch start {\n    case .at(let place):\n      startOther(ask, at: place)\n    case .confirmSharedFolder:\n"
          + "      DispatchQueue.main.async { askSharedFolder(ask) }\n    }"))
    XCTAssertFalse(use.contains("launcher.launch"), "a start past P7's question")
    XCTAssertEqual(Self.count("launcher.launch(", in: view), 1)
    XCTAssertEqual(Self.count("launcher.launchInOwnCopy(", in: view), 1)
    XCTAssertTrue(try Self.body(after: "private func startOther(", in: view).contains("launcher.launch("))
  }

  /// ⟲ The same words and buttons as New Session's; Cancel starts nothing.
  func testTheSessionsTabsQuestionHasNewSessionsWordsAndButtons() throws {
    let view = try Self.code("AgentSessionsView.swift")
    XCTAssertTrue(
      view.contains(
        "WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: sharedFolder.start\n    ) { ask in\n"
          + "      Button(WorkspaceOverlap.useOwnCopyTitle) { startOther(ask, at: .ownCopy) }\n"
          + "      Button(WorkspaceOverlap.launchInFolderAnywayTitle) { startOther(ask, at: .folder) }\n"
          + "      Button(\"Cancel\", role: .cancel) { sharedFolder.closed() }\n"
          + "    } message: { _ in\n      Text(WorkspaceOverlap.warningMessage)"))
  }

  /// ⟲ SH2: the stuck-state guard, as New Session's and History's.
  func testTheSessionsTabsAskIsANewPresentation() throws {
    let view = try Self.code("AgentSessionsView.swift")
    XCTAssertTrue(view.contains("@State private var sharedFolder = SharedFolderQuestion<UseOtherAsk>()"))
    XCTAssertTrue(
      view.contains(
        "private func askSharedFolder(_ ask: UseOtherAsk) {\n    guard !sharedFolder.ask(ask) else { return }\n"
          + "    DispatchQueue.main.async { askSharedFolder(ask) }\n  }"))
    XCTAssertTrue(
      view.contains("Binding(get: { sharedFolder.start != nil }, set: { if !$0 { sharedFolder.closed() } })"))
    XCTAssertEqual(Self.count("sharedFolder.ask(", in: view), 1, "an ask past the helper")
    XCTAssertFalse(view.contains("SheetFollowUp"))
  }

  // MARK: Review fixes

  /// ⟲ A failed start shows in the toolbar block, also while an earlier agent's pane fills the content: the
  /// pane is drawn before any error there, and `launcher.pane` returns exited panes too.
  func testAFailedLaunchShowsBesideThePaneNotOnlyInstead() throws {
    let view = try Self.code("AgentLaunchView.swift")
    XCTAssertTrue(
      view.contains(
        "if let launchError {\n        Text(\"Launch failed: \\(launchError)\")\n          .font(.caption)\n"
          + "          .foregroundStyle(ThemeRoleStyle(.errorText))"))
    XCTAssertEqual(Self.count("Launch failed: ", in: view), 1, "a second, hidden copy of the error")
  }

  /// ⟲ The Worktrees (N) count reads again after an Own copy starts here, from either tab.
  func testAnOwnCopyStartedHereRefreshesTheWorktreesCount() throws {
    let launch = try Self.code("AgentLaunchView.swift")
    let ownCopy = try Self.body(after: "private func launchInOwnCopy()", in: launch)
    XCTAssertTrue(ownCopy.contains("didLaunch(outcome)\n        NotificationCenter.default.post(name: .ownCopyStartedFromAgentsSheet, object: nil)"))
    let sessions = try Self.code("AgentSessionsView.swift")
    XCTAssertTrue(
      try Self.body(after: "private func startOther(", in: sessions).contains(
        "if place == .ownCopy { NotificationCenter.default.post(name: .ownCopyStartedFromAgentsSheet, object: nil) }"))
    let lane = ToolbarSourcePin.withoutComments(
      try String(
        contentsOf: Self.sources.deletingLastPathComponent().appendingPathComponent("Sessions/SessionsLane.swift"),
        encoding: .utf8))
    XCTAssertTrue(
      lane.contains(
        ".onReceive(NotificationCenter.default.publisher(for: .ownCopyStartedFromAgentsSheet)) { _ in\n"
          + "      Task { await worktrees.refreshCount(playbooks: app.playbooks) }"))
  }

  /// ⟲ A start the dialog's button runs after the ask changed still respects the hold, and the Own copy's busy
  /// state always ends.
  func testTheDialogsStartsKeepTheHoldAndTheBusyState() throws {
    let view = try Self.code("AgentLaunchView.swift")
    for name in ["launchInFolder()", "launchInOwnCopy()"] {
      XCTAssertTrue(
        try Self.body(after: "private func \(name)", in: view).contains("guard !pick.holdsLaunch, "), "\(name) without the hold")
    }
    XCTAssertTrue(
      try Self.body(after: "private func launchInOwnCopy()", in: view).contains("guard !pick.holdsLaunch, let subscription"))
    XCTAssertTrue(
      try Self.body(after: "private func launchInFolder()", in: view)
        .contains("guard !pick.holdsLaunch, !folderLaunch.isBusy, let subscription"))
    for name in ["launchInFolder()", "launchInOwnCopy()"] {
      XCTAssertTrue(try Self.body(after: "private func \(name)", in: view).contains("defer { state.finish() }"), name)
    }
  }

  /// ⟲ A start clears the error of an earlier one (every start goes through `startableSubscription`), and a
  /// sign-in pane that opens clears it too; a missing folder is said once, by its caption, not also as a
  /// failed launch.
  func testAStartClearsTheOldErrorAndAMissingFolderIsSaidOnce() throws {
    let view = try Self.code("AgentLaunchView.swift")
    let startable = try Self.body(after: "private func startableSubscription()", in: view)
    XCTAssertTrue(startable.hasPrefix("\n    launchError = nil\n    if folderBlockedReason != nil { return nil }"))
    XCTAssertFalse(startable.contains("launchError = folderBlockedReason"), "the folder reason twice")
    XCTAssertEqual(Self.count("startableSubscription()", in: view), 4, "a start past the clearing check")
    XCTAssertTrue(
      try Self.body(after: "private func signIn(_ subscription: Subscription)", in: view).contains(
        "signInPaneID = pane.id\n      launchedPaneID = nil\n      launchError = nil\n      signInError = nil"))
  }
}
