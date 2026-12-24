import OrchestrationCore
import XCTest

/// review-hres S7: an ask's "Use <other>" never starts a second agent in a folder another live agent works
/// in without New Session's question (P7). Real folders under /private/tmp.
final class UseOtherStartTests: XCTestCase {
  private var root: String!

  override func setUpWithError() throws {
    root = "/private/tmp/use-other-start-\(UUID().uuidString)"
    for folder in ["/Repo/apps/web", "/Repo.worktrees/fix"] {
      try FileManager.default.createDirectory(atPath: root + folder, withIntermediateDirectories: true)
    }
  }

  override func tearDown() {
    try? FileManager.default.removeItem(atPath: root)
    super.tearDown()
  }

  /// ⟲ Another live agent in the folder, or in a folder inside it: the question comes first.
  func testAFolderAnotherLiveAgentWorksInAsksFirst() {
    XCTAssertEqual(
      UseOtherStart.of(inOwnCopy: false, folder: root + "/Repo", liveLaunchDirectories: [root + "/Repo"]),
      .confirmSharedFolder)
    XCTAssertEqual(
      UseOtherStart.of(inOwnCopy: false, folder: root + "/Repo", liveLaunchDirectories: [root + "/Repo/apps/web"]),
      .confirmSharedFolder)
  }

  /// ⟲ No live agent there — none at all, or only one in a sibling Own copy: it starts in the folder at once.
  func testAFreeFolderStartsAtOnce() {
    XCTAssertEqual(UseOtherStart.of(inOwnCopy: false, folder: root + "/Repo", liveLaunchDirectories: []), .at(.folder))
    XCTAssertEqual(
      UseOtherStart.of(
        inOwnCopy: false, folder: root + "/Repo", liveLaunchDirectories: [root + "/Repo.worktrees/fix"]),
      .at(.folder))
  }

  /// ⟲ An agent that ran in an Own copy gets a new copy, which no one else works in: no question, even
  /// with another agent live in the main folder.
  func testAnOwnCopyAgentGetsANewCopyWithNoQuestion() {
    XCTAssertEqual(
      UseOtherStart.of(inOwnCopy: true, folder: root + "/Repo", liveLaunchDirectories: [root + "/Repo"]), .at(.ownCopy))
    XCTAssertEqual(UseOtherStart.of(inOwnCopy: true, folder: root + "/Repo", liveLaunchDirectories: []), .at(.ownCopy))
  }
}
