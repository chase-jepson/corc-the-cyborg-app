import GitPanelCore
import XCTest

@testable import WorktreeCore

/// QA 2026-09-30: proj-b's toolbar read "Worktrees (0)" while `git worktree list` showed its two
/// `cos/` copies. The count read only the saved sessions, and those copies' records were gone (the
/// saved sessions file had been restored from a backup). It now counts what git lists in the
/// repository's copies folder — this project's copies, and copies no saved session records.
final class WorktreeCopyCountTests: XCTestCase {
  private var container: URL!
  private var repo: String!
  private let mineID = UUID()
  private let otherProjectsID = UUID()

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory.appendingPathComponent("copy-count-\(UUID().uuidString)")
    repo = container.appendingPathComponent("repo").path
    try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: container)
  }

  private func copy(_ name: String) -> String {
    container.appendingPathComponent("repo.worktrees/\(name)").path
  }

  private func listed(_ path: String, branch: String? = "cos/x", isPrunable: Bool = false) -> GitWorktree {
    GitWorktree(path: path, head: "abc", branch: branch, isLocked: true, isPrunable: isPrunable)
  }

  private func record(_ path: String, by agent: UUID) -> RecordedCopy {
    RecordedCopy(
      path: PathIdentity.canonical(path), branch: "cos/x", baseCommit: "abc", baseBranch: "main", agentIDs: [agent])
  }

  /// The listed folders are never made on disk, so they are all said to exist; "folder gone" is
  /// `isPrunable` here (`ProjectCopyRuleTests` covers every way a folder can be gone).
  private func count(_ listed: [GitWorktree], recorded: RecordedCopies) -> Int {
    WorktreeCopyCount.count(
      listed: listed, repositoryToplevel: repo, projectFolders: [repo], recorded: recorded, projectAgentIDs: [mineID],
      exists: { _ in true })
  }

  /// proj-b: two locked `cos/` copies in the copies folder, recorded by no saved session.
  func testCopiesNoSavedSessionRecordsAreCounted() {
    let listed = [listed(repo, branch: "main"), listed(copy("codex-0929-ep3m")), listed(copy("long-task-name"))]
    XCTAssertEqual(count(listed, recorded: .loaded([])), 2)
  }

  func testThisProjectsRecordedCopiesAreCounted() {
    XCTAssertEqual(count([listed(repo, branch: "main"), listed(copy("fix"))], recorded: .loaded([record(copy("fix"), by: mineID)])), 1)
  }

  /// Two projects in one repository (each a subfolder): a copy another project's agent made is
  /// that project's, not this one's.
  func testAnotherProjectsRecordedCopyIsNotCounted() {
    XCTAssertEqual(
      count([listed(copy("theirs"))], recorded: .loaded([record(copy("theirs"), by: otherProjectsID)])), 0)
  }

  /// The main worktree, a worktree made elsewhere, and one whose folder is gone are not copies here.
  func testOnlyWorktreesInTheCopiesFolderThatStillExistAreCounted() {
    let elsewhere = container.appendingPathComponent("elsewhere/cos-by-hand").path
    let listed = [
      listed(repo, branch: "main"), listed(elsewhere), listed(copy("gone"), isPrunable: true), listed(copy("here")),
    ]
    XCTAssertEqual(count(listed, recorded: .loaded([])), 1)
  }

  /// An agent may switch its copy to another branch; it is still a copy.
  func testACopyOnAnotherBranchIsStillCounted() {
    XCTAssertEqual(count([listed(copy("fix"), branch: "feature/y"), listed(copy("detached"), branch: nil)], recorded: .loaded([])), 2)
  }

  /// Saved sessions that can't be read say nothing about whose a copy is: every copy is counted.
  func testUnreadableSavedSessionsCountEveryCopy() {
    XCTAssertEqual(count([listed(copy("a")), listed(copy("b"))], recorded: .unreadable), 2)
  }

  /// End to end with real git: a copy CommandOS made (in the copies folder, on its cos/ branch),
  /// whose saved record is gone, is counted from git's own list.
  func testACopyWhoseRecordIsGoneIsCountedFromGitsList() async throws {
    let fixture = try await CleanupFixture.make()
    let listing = try await fixture.inspector.listing(projectFolder: fixture.repo)
    XCTAssertEqual(
      WorktreeCopyCount.count(
        listed: listing.worktrees, repositoryToplevel: listing.repositoryToplevel,
        projectFolders: [fixture.repo.path], recorded: .loaded([]), projectAgentIDs: []),
      1)
  }

  /// Review 2026-09-30: a project opened from inside one of the copies (a linked worktree in the
  /// copies folder) is not a copy of itself.
  func testAProjectThatIsItselfACopyDoesNotCountItself() {
    let listed = [listed(repo, branch: "main"), listed(copy("fix")), listed(copy("other"))]
    let count = WorktreeCopyCount.count(
      listed: listed, repositoryToplevel: repo, projectFolders: [copy("fix") + "/apps/web"], recorded: .loaded([]),
      projectAgentIDs: [], exists: { _ in true })
    XCTAssertEqual(count, 1)
  }

  /// Review 2026-10-01 (W1): a copy that holds a RECENT project is listed read-only in the sheet (removing
  /// it would delete that project), so the toolbar doesn't count it either.
  func testACopyHoldingARecentProjectIsNotCounted() {
    let listed = [listed(repo, branch: "main"), listed(copy("fix")), listed(copy("holds-recent"))]
    let count = WorktreeCopyCount.count(
      listed: listed, repositoryToplevel: repo, projectFolders: [repo, copy("holds-recent") + "/apps/web"],
      recorded: .loaded([]), projectAgentIDs: [], exists: { _ in true })
    XCTAssertEqual(count, 1)
  }

  /// Overlapping refreshes may finish out of order; only the newest one's count is shown.
  func testOnlyTheNewestRefreshLands() {
    var refreshes = LatestOnly()
    let older = refreshes.begin()
    let newer = refreshes.begin()
    XCTAssertFalse(refreshes.isLatest(older))
    XCTAssertTrue(refreshes.isLatest(newer))
  }
}
