import Foundation
import XCTest

/// The New Session ask's actions in the app (PP4 review N1; Chase's R11 and R15, 2026-10-02). Sign In…
/// for an account whose sign-in runs in another project asks — Go to “A”, Start a New Sign-In Here, or
/// Cancel — and never adds it to this grid (which drops it); one running here is focused. A new sign-in
/// starts only after the old one stopped. Install and Set Up open the provider's page. The App has no
/// test target, so pin the wiring in the source (`SignInPanePlaceTests` covers the decisions). Line
/// comments are removed first.
final class SignInPanePlaceWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // OrchestrationCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // OrchestrationCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func source(_ path: String) throws -> String {
    try String(contentsOf: Self.app.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// ⟲ R15: the popover's Sign In… looks for the running session first; one elsewhere raises the alert
  /// and starts nothing; otherwise the session here is shown and focused.
  func testSignInRunningElsewhereAsksInsteadOfStarting() throws {
    let lane = try source("Sessions/SessionsLane.swift")

    XCTAssertTrue(lane.contains("if let running = SignInPane.running(subscription, registry: registry) {"))
    XCTAssertTrue(lane.contains("switch SignInPanePlace.of(\n          sessionProjectID: runsIn, askingProjectID: project.id,"))
    XCTAssertTrue(
      lane.contains("projectName: RecentProjects.menuTitles(app.recentProjects)[runsIn])"),
      "names the project the sign-in runs in, as the project menu tells same-named ones apart (review LOW-2)")
    XCTAssertTrue(
      lane.contains(
        "case .elsewhere(let alert):\n          signInElsewhere = SignInElsewhereAsk(alert: alert, subscription: subscription, paneID: running)\n          return"),
      "one running elsewhere asks, and nothing starts")
    XCTAssertTrue(
      lane.contains(
        "let focus = NewPaneFocus()\n    do {\n"
          + "      let id = try SignInPane.launch(subscription, project: project, registry: registry, usage: usage)\n"
          + "      didLaunch(id, warning: nil, focus: focus)"),
      "the session here is shown and focused")
    // The grid shows and focuses it, a running one too, and its terminal takes typing (owner ruling R2,
    // corc 2026-10-02): `didLaunch` focuses it unless the user moved on since the click, and clears its
    // waiting notification, as the old `grid.focus(id)` did (review NIT-3).
    let grid = try source("Sessions/SessionGridModel.swift")
    XCTAssertTrue(
      grid.contains(
        "focusClaims[id] = claim\n    if claim.wantsFocus {\n      layout.append(id)\n      layout.focus(id)\n"
          + "      waitingAlerts.paneFocused(id)\n    }"),
      "a sign-in already running here is not focused, or keeps its waiting notification")
  }

  /// ⟲ R15: the alert's three buttons, "Go to" first; Go to switches projects (reopening one that left
  /// recents) and focuses the session there; Start a New Sign-In Here replaces the old session.
  func testTheAlertGoesToTheProjectOrReplacesTheSession() throws {
    let lane = try source("Sessions/SessionsLane.swift")

    XCTAssertTrue(
      lane.contains(
        "Button(ask.alert.goToTitle) { goToSignIn(ask) }\n      Button(SignInElsewhere.startNewTitle) { startNewSignIn(ask) }\n      Button(\"Cancel\", role: .cancel) {}"))
    XCTAssertTrue(lane.contains("focusRequests.request(ask.paneID, in: ask.alert.projectID)"))
    XCTAssertTrue(
      lane.contains(
        "switch ask.alert.destination(recents: app.recentProjects) {\n    case .select(let id): app.select(id)\n    case .reopen(let url): app.open(url)"))
    XCTAssertTrue(lane.contains("grid.refresh()\n        \n        if let id = focusRequests.take(for: project.id) { grid.focus(id) }"))
    XCTAssertTrue(lane.contains("try await SignInPane.replace(\n            ask.paneID, with: ask.subscription,"))
    XCTAssertTrue(lane.contains("launchWarning = ask.alert.didNotStopMessage"))
  }

  /// ⟲ R15: the old session is closed and its teardown awaited BEFORE a new one may start; and no sign-in
  /// for that account starts while the close runs.
  func testANewSignInStartsOnlyAfterTheOldOneStopped() throws {
    let pane = try source("Orchestration/ProviderReadinessSource.swift")

    XCTAssertTrue(
      pane.contains("guard !sessions.isClosing(subscription) else { throw AgentSignInError.stillClosing(subscription.provider) }"))
    let close = try XCTUnwrap(pane.range(of: "guard sessions.beginClosing(subscription) else"))
    let awaitTeardown = try XCTUnwrap(pane.range(of: "DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: pane.close()) }"))
    let check = try XCTUnwrap(pane.range(of: "guard SignInReplacement.mayStartNew(after: report) else {\n      holdWhileRunning(report?.survivors ?? [], subscription: subscription)\n      return nil\n    }"))
    let release = try XCTUnwrap(pane.range(of: "    sessions.endClosing(subscription)\n    return try launch("))
    XCTAssertLessThan(close.lowerBound, awaitTeardown.lowerBound)
    XCTAssertLessThan(awaitTeardown.lowerBound, check.lowerBound)
    XCTAssertLessThan(check.lowerBound, release.lowerBound, "the account is released only when the old one stopped")
  }

  /// ⟲ Review-ask LOW-3: with survivors, the account is released only once they end — the hold's loop
  /// always waits, and releases on the way out.
  func testSurvivorsKeepTheAccountHeldUntilTheyEnd() throws {
    let pane = try source("Orchestration/ProviderReadinessSource.swift")

    XCTAssertTrue(
      pane.contains(
        "    Task {\n      defer { sessions.endClosing(subscription) }\n      while SignInReplacement.isStillHeld(by: survivors, live: ProcessIdentity.capture(pid:)) {\n        do {\n          try await Task.sleep(for: survivorPollInterval)"))
  }

  /// ⟲ R11: in both forms, Install and Set Up open the provider's page; Sign In runs the sign-in.
  func testTheFixOpensThePageOrSignsIn() throws {
    let lane = try source("Sessions/SessionsLane.swift")
    let sheet = try source("Orchestration/AgentLaunchView.swift")

    XCTAssertTrue(
      lane.contains(
        "case .signIn: signInFromPopover()\n    case .install, .setUp: NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))"))
    XCTAssertTrue(
      sheet.contains(
        "case .signIn: signIn()\n    case .install, .setUp: NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))"))
  }

  /// ⟲ R13: a "Use Codex" click checks the facts now, and its failure shows in both forms; R14: the
  /// checkbox's state reaches the switch.
  func testUseOtherChecksNowAndShowsWhyItFailed() throws {
    let lane = try source("Sessions/SessionsLane.swift")
    let sheet = try source("Orchestration/AgentLaunchView.swift")

    XCTAssertTrue(lane.contains("onStartOnOther: { draft.startOnOtherProvider(now: readiness, makeDefault: $0) }"))
    XCTAssertTrue(lane.contains("if let switchFailure = draft.switchFailure {\n      notes.append(.init(text: switchFailure, isWarning: true))"))
    XCTAssertTrue(lane.contains("ProviderReadinessSource(usage: usage).launchReadiness"))
    XCTAssertTrue(sheet.contains("pick.startOnOther(now: readiness, makeDefault: makeDefault, settings: app.settings)"))
    XCTAssertTrue(sheet.contains("ForEach([signInError, pick.switchFailure].compactMap { $0 }"))
    XCTAssertTrue(sheet.contains("ProviderReadinessSource(usage: usage).launchReadiness"))
  }
}
