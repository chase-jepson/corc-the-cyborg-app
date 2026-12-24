import CommandOSShell
import XCTest

/// Review LOW-2 of QA pass 5: one rule for every place that starts a process in the project's folder.
final class MissingFolderLaunchGateTests: XCTestCase {
  /// ⟲ A folder that is there blocks nothing.
  func testAFolderThatIsThereBlocksNothing() {
    XCTAssertNil(MissingFolderLaunchGate.blockedReason(offersNewSessions: true, projectName: "Demo"))
  }

  /// ⟲ A missing folder gives the empty grid's reason — no new wording.
  func testAMissingFolderGivesTheEmptyGridsReason() {
    XCTAssertEqual(
      MissingFolderLaunchGate.blockedReason(offersNewSessions: false, projectName: "Demo"),
      "The folder of Demo is missing, so no session can start here.")
  }

  /// The same rule as New Shell and New Agent: only the plain workspace starts sessions.
  func testItFollowsWhatEachPresentationOffers() {
    let cases: [(MissingFolderPresentation, Bool)] = [
      (.workspace, false), (.workspaceWithMissingBanner, true), (.missingFolderView, true),
    ]
    for (presentation, isBlocked) in cases {
      let reason = MissingFolderLaunchGate.blockedReason(
        offersNewSessions: presentation.offersNewSessions, projectName: "Demo")
      XCTAssertEqual(reason != nil, isBlocked, "\(presentation)")
    }
  }

  // MARK: A tile's Relaunch (review-nitssessions round 3)

  private let repository = "/private/tmp/fixture-home/qa/qa-repo"

  private func relaunchReason(offersNewSessions: Bool = true, copy: String?, missing: Set<String>) -> String? {
    MissingFolderLaunchGate.relaunchBlockedReason(
      offersNewSessions: offersNewSessions, projectName: "qa-repo-linked", copyRepositoryFolder: copy,
      missingFolders: missing)
  }

  /// ⟲ An Own-copy tile whose repository folder is missing can't relaunch, and says which folder — even
  /// while the project's own folder is there (a project opened inside a linked worktree).
  func testAnOwnCopyTileNeedsItsRepositoryFolder() {
    XCTAssertEqual(
      relaunchReason(copy: repository, missing: [repository]),
      "The folder of qa-repo, this copy's repository, is missing, so this agent can't relaunch.")
    XCTAssertNil(relaunchReason(copy: repository, missing: []))
    XCTAssertNil(relaunchReason(copy: repository, missing: ["/private/tmp/fixture-home/qa/other"]))
  }

  /// ⟲ A tile not in an Own copy (a shell, or an agent in the project folder) follows the project's
  /// folder only.
  func testATileNotInACopyFollowsTheProjectFolderOnly() {
    XCTAssertNil(relaunchReason(copy: nil, missing: [repository]))
    XCTAssertEqual(
      relaunchReason(offersNewSessions: false, copy: nil, missing: []),
      "The folder of qa-repo-linked is missing, so no session can start here.")
  }

  /// The project's missing folder comes first: every tile then gives the empty grid's reason.
  func testAMissingProjectFolderComesFirst() {
    XCTAssertEqual(
      relaunchReason(offersNewSessions: false, copy: repository, missing: [repository]),
      "The folder of qa-repo-linked is missing, so no session can start here.")
  }

  /// ⟲ The look finds the folders that are not there as folders.
  func testTheLookFindsTheMissingFolders() {
    let missing = MissingFolderLaunchGate.missingFolders(among: ["/a", "/b", "/c"]) { $0 == "/b" }
    XCTAssertEqual(missing, ["/a", "/c"])
  }
}
