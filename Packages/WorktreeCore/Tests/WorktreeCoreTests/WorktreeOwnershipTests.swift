import XCTest
@testable import WorktreeCore

/// §2.6: owned = under `<repo>.worktrees/` AND recorded by a saved session. Paths are real folders in
/// a temp dir, reached through a /tmp-style symlink, so the real-path comparison is exercised.
final class WorktreeOwnershipTests: XCTestCase {
  private var container: URL!
  private var repo: String!
  private var copy: String!

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory.appendingPathComponent("ownership-\(UUID().uuidString)")
    repo = container.appendingPathComponent("repo").path
    copy = container.appendingPathComponent("repo.worktrees/fix").path
    try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: copy, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: container)
  }

  private func record(_ path: String) -> RecordedCopy {
    RecordedCopy(path: path, branch: "cos/fix", baseCommit: "abc", baseBranch: "main", agentIDs: [UUID()])
  }

  func testRecordedCopyInTheCopiesFolderIsOwned() {
    let recorded = record(PathIdentity.canonical(copy))
    XCTAssertEqual(
      WorktreeOwnership.of(worktreePath: copy, repositoryToplevel: repo, recorded: .loaded([recorded])),
      .owned(recorded))
  }

  /// ⟲ The saved path is the real path; git may print the same folder through a symlink.
  func testSymlinkedSpellingOfARecordedCopyIsStillOwned() throws {
    let link = container.appendingPathComponent("link").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: container.path)
    let recorded = record(PathIdentity.canonical(copy))
    XCTAssertTrue(
      WorktreeOwnership.of(
        worktreePath: link + "/repo.worktrees/fix", repositoryToplevel: link + "/repo", recorded: .loaded([recorded])
      ).isOwned)
  }

  func testCopyNoSavedSessionRecordsIsNotOwned() {
    XCTAssertEqual(
      WorktreeOwnership.of(worktreePath: copy, repositoryToplevel: repo, recorded: .loaded([])), .notRecorded)
  }

  /// ⟲ A descriptor load error proves nothing — even a copy that IS recorded is not owned.
  func testUnreadableSavedSessionsOwnNothing() {
    XCTAssertEqual(
      WorktreeOwnership.of(worktreePath: copy, repositoryToplevel: repo, recorded: .unreadable),
      .savedSessionsUnreadable)
  }

  /// ⟲ Recorded but outside `<repo>.worktrees/` (e.g. the record was edited or the folder moved).
  func testRecordedWorktreeOutsideTheCopiesFolderIsNotOwned() throws {
    let elsewhere = container.appendingPathComponent("elsewhere").path
    try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
    XCTAssertEqual(
      WorktreeOwnership.of(worktreePath: elsewhere, repositoryToplevel: repo, recorded: .loaded([record(elsewhere)])),
      .outsideCopiesFolder)
  }

  /// ⟲ The main worktree is never owned, whatever the records say.
  func testMainWorktreeIsNeverOwned() {
    XCTAssertEqual(
      WorktreeOwnership.of(worktreePath: repo, repositoryToplevel: repo, recorded: .loaded([record(repo)])),
      .mainWorktree)
  }

  /// The copies folder itself is not a copy.
  func testTheCopiesFolderItselfIsNotOwned() {
    let root = container.appendingPathComponent("repo.worktrees").path
    XCTAssertEqual(
      WorktreeOwnership.of(worktreePath: root, repositoryToplevel: repo, recorded: .loaded([record(root)])),
      .outsideCopiesFolder)
  }
}
