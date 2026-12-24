import CommandOSShell
import Foundation
import OrchestrationCore
import SessionAllocation
import TerminalCore
import XCTest

/// Sign In… in project B while the account's sign-in is open in project A (PP4 review N1; Chase's R15,
/// 2026-10-02): an alert offers "Go to “A”", "Start a New Sign-In Here" and Cancel. "Go to" reaches A
/// even after A left recents. A new sign-in starts only once the old one has stopped.
final class SignInPanePlaceTests: XCTestCase {
  private let alpha = "/private/tmp/projects/alpha"
  private let beta = "/private/tmp/projects/beta"

  /// ⟲ A session in the asking project shows there.
  func testASessionInTheAskingProjectShowsHere() {
    XCTAssertEqual(
      SignInPanePlace.of(sessionProjectID: beta, askingProjectID: beta, provider: .claude, projectName: "beta"),
      .here)
  }

  /// ⟲ A session in another project asks, naming that project as the project menu does.
  func testASessionInAnotherProjectAsks() throws {
    let place = SignInPanePlace.of(
      sessionProjectID: alpha, askingProjectID: beta, provider: .claude, projectName: "alpha — projects")
    guard case .elsewhere(let alert) = place else { return XCTFail("expected an alert, got \(place)") }

    XCTAssertEqual(alert.projectID, alpha)
    XCTAssertEqual(alert.title, "A Claude sign-in is already open in “alpha — projects”.")
    XCTAssertEqual(alert.message, "Starting a new sign-in here closes that one first.")
    XCTAssertEqual(alert.goToTitle, "Go to “alpha — projects”")
    XCTAssertEqual(SignInElsewhere.startNewTitle, "Start a New Sign-In Here")
    XCTAssertEqual(
      alert.didNotStopMessage,
      "The old Claude sign-in in “alpha — projects” didn't stop, so no new one started.")
  }

  /// ⟲ A project no longer in recents is named by its folder.
  func testAProjectNoLongerInRecentsIsNamedByItsFolder() {
    XCTAssertEqual(
      SignInPanePlace.of(sessionProjectID: alpha, askingProjectID: beta, provider: .codex, projectName: nil),
      .elsewhere(SignInElsewhere(projectID: alpha, projectName: "alpha", provider: .codex)))
  }

  /// ⟲ R15: "Go to" selects A while it is in recents, and opens A's folder again once it has left them —
  /// as the same project, so its grid shows the sign-in session.
  func testGoToReachesTheProjectInOrOutOfRecents() {
    let alert = SignInElsewhere(projectID: alpha, projectName: "alpha", provider: .claude)
    let alphaProject = ProjectContext(url: URL(fileURLWithPath: alpha))
    let betaProject = ProjectContext(url: URL(fileURLWithPath: beta))

    XCTAssertEqual(alert.destination(recents: [betaProject, alphaProject]), .select(alpha))

    guard case .reopen(let url) = alert.destination(recents: [betaProject]) else {
      return XCTFail("expected a reopen")
    }
    XCTAssertEqual(ProjectContext(url: url).id, alpha, "the same project, so its grid has the session")
  }

  /// ⟲ R15: a new sign-in starts only once the old one's processes are all gone.
  func testANewSignInWaitsForTheOldOneToStop() {
    let id = UUID()
    XCTAssertTrue(SignInReplacement.mayStartNew(after: nil), "no pane: nothing to stop")
    XCTAssertTrue(
      SignInReplacement.mayStartNew(after: TeardownReport(sessionID: id, terminated: [], survivors: [], refusals: [])))
    XCTAssertFalse(
      SignInReplacement.mayStartNew(after: TeardownReport(sessionID: id, terminated: [], survivors: [4242], refusals: [])))
  }

  /// ⟲ Review-ask LOW-3: the account stays held while a process that outlived the teardown still runs;
  /// gone, or its pid now another process (a different start time), it is not.
  func testTheAccountStaysHeldWhileASurvivorRuns() {
    let survivor = ProcessIdentity(pid: 4242, processGroupID: 4242, startTimeNanoseconds: 1_000, executableFileID: 7)
    let recycled = ProcessIdentity(pid: 4242, processGroupID: 99, startTimeNanoseconds: 9_000, executableFileID: 7)

    XCTAssertTrue(SignInReplacement.isStillHeld(by: [survivor], live: { _ in survivor }))
    XCTAssertFalse(SignInReplacement.isStillHeld(by: [survivor], live: { _ in nil }), "gone")
    XCTAssertFalse(SignInReplacement.isStillHeld(by: [survivor], live: { _ in recycled }), "a recycled pid")
    XCTAssertFalse(SignInReplacement.isStillHeld(by: [], live: { _ in survivor }), "nothing survived")
  }

  /// Each provider's install and setup page is its makers' own, over https.
  func testTheSetupPagesAreTheProvidersOwn() {
    XCTAssertEqual(AgentSetupPage.url(for: .claude).absoluteString, "https://code.claude.com/docs/en/setup")
    XCTAssertEqual(AgentSetupPage.url(for: .codex).absoluteString, "https://developers.openai.com/codex/cli")
  }
}
