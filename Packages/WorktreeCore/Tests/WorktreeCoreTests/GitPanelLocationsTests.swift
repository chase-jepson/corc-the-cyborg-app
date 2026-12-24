import GitPanelCore
import XCTest
@testable import WorktreeCore

/// Synthetic paths under a unique /private/tmp folder that never exists (see WorktreeLocationTests);
/// which folders "exist" is injected, so no filesystem setup is needed.
final class GitPanelLocationsTests: XCTestCase {
  private struct LoadFailed: Error {}

  private let base = "/private/tmp/gitpanellocations-\(UUID().uuidString)"
  private var project: String { base + "/repo" }
  private var copies: String { base + "/repo.worktrees" }

  private func copy(_ name: String, project projectID: String? = nil) -> SavedCopy {
    SavedCopy(
      projectID: projectID ?? project, branch: "cos/\(name)",
      worktreePath: copies + "/\(name)", launchDirectory: copies + "/\(name)")
  }

  private func listed(_ names: [String], prunable: Set<String> = []) -> [GitWorktree] {
    [GitWorktree(path: project, head: "abc", branch: "main")]
      + names.map {
        GitWorktree(path: copies + "/\($0)", head: "abc", branch: "cos/\($0)", isPrunable: prunable.contains($0))
      }
  }

  private func build(
    _ saved: Result<[SavedCopy], Error>, listed: [GitWorktree]?, existing: Set<String>? = nil
  ) -> [GitPanelLocation] {
    let existing = existing ?? Set((try? saved.get())?.map(\.launchDirectory) ?? [])
    return GitPanelLocations.build(
      projectDirectory: project, saved: saved, listed: listed, directoryExists: { existing.contains($0) })
  }

  func testYourFolderComesFirstThenCopiesSortedByBranch() {
    let locations = build(.success([copy("zeta"), copy("alpha"), copy("Mid")]), listed: listed(["zeta", "alpha", "Mid"]))
    XCTAssertEqual(locations.map(\.label), ["Your folder", "cos/alpha", "cos/Mid", "cos/zeta"])
    XCTAssertEqual(locations.first?.directory, project)
    XCTAssertEqual(locations.first?.isYourFolder, true)
    XCTAssertEqual(locations[1].directory, copies + "/alpha")
  }

  func testLeavesOutACopyWhoseFolderIsGone() {
    let locations = build(
      .success([copy("kept"), copy("gone")]), listed: listed(["kept", "gone"]), existing: [copies + "/kept"])
    XCTAssertEqual(locations.map(\.label), ["Your folder", "cos/kept"])
  }

  func testLeavesOutACopyGitNoLongerListsOrListsAsPrunable() {
    let locations = build(
      .success([copy("listed"), copy("unlisted"), copy("prunable")]),
      listed: listed(["listed", "prunable"], prunable: ["prunable"]))
    XCTAssertEqual(locations.map(\.label), ["Your folder", "cos/listed"])
  }

  func testWithoutAListingFallsBackToFolderExistence() {
    let locations = build(.success([copy("a")]), listed: nil)
    XCTAssertEqual(locations.map(\.label), ["Your folder", "cos/a"])
  }

  func testADescriptorLoadErrorShowsYourFolderOnly() {
    let locations = build(.failure(LoadFailed()), listed: listed(["a"]), existing: [copies + "/a"])
    XCTAssertEqual(locations.map(\.label), ["Your folder"])
  }

  func testLeavesOutOtherProjectsCopies() {
    let other = base + "/other"
    let locations = build(.success([copy("mine"), copy("theirs", project: other)]), listed: listed(["mine", "theirs"]))
    XCTAssertEqual(locations.map(\.label), ["Your folder", "cos/mine"])
  }

  func testOneEntryPerCopyWhenSeveralSessionsUsedIt() {
    let locations = build(.success([copy("a"), copy("a")]), listed: listed(["a"]))
    XCTAssertEqual(locations.map(\.label), ["Your folder", "cos/a"])
  }

  func testLabelFollowsTheBranchGitReportsForTheCopy() {
    var worktrees = listed([])
    worktrees.append(GitWorktree(path: copies + "/a", head: "abc", branch: "cos/renamed"))
    let locations = build(.success([copy("a")]), listed: worktrees)
    XCTAssertEqual(locations.map(\.label), ["Your folder", "cos/renamed"])
  }

  func testMatchesTheListingThroughTheTmpSymlink() {
    let tmpForm = copies.replacingOccurrences(of: "/private/tmp", with: "/tmp") + "/a"
    var worktrees = listed([])
    worktrees.append(GitWorktree(path: tmpForm, head: "abc", branch: "cos/a"))
    XCTAssertEqual(build(.success([copy("a")]), listed: worktrees).map(\.label), ["Your folder", "cos/a"])
  }

  func testResolveKeepsAStillListedChoice() {
    let locations = build(.success([copy("a")]), listed: listed(["a"]))
    XCTAssertEqual(GitPanelLocations.resolve(selected: copies + "/a", in: locations).label, "cos/a")
  }

  func testResolveFallsBackToYourFolderWhenTheChoiceIsGone() {
    let locations = build(.success([copy("a")]), listed: listed(["a"]))
    XCTAssertEqual(GitPanelLocations.resolve(selected: copies + "/removed", in: locations).isYourFolder, true)
    XCTAssertEqual(GitPanelLocations.resolve(selected: nil, in: locations).isYourFolder, true)
  }

  func testYourFolderOnlyIsTheStartingList() {
    XCTAssertEqual(GitPanelLocations.yourFolderOnly(projectDirectory: project).map(\.directory), [project])
  }
  func testLeavesOutACopyThatIsYourFolder() {
    let same = SavedCopy(projectID: project, branch: "cos/odd", worktreePath: project, launchDirectory: project)
    let locations = build(.success([same]), listed: nil, existing: [project])
    XCTAssertEqual(locations.map(\.label), ["Your folder"])
  }

  func testResolveMatchesAChoiceGivenThroughTheTmpSymlink() {
    let locations = build(.success([copy("a")]), listed: listed(["a"]))
    let tmpForm = copies.replacingOccurrences(of: "/private/tmp", with: "/tmp") + "/a"
    XCTAssertEqual(GitPanelLocations.resolve(selected: tmpForm, in: locations).label, "cos/a")
  }
}
