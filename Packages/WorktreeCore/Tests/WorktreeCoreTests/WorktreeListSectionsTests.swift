import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Grouping saved sessions into copies, and splitting the Worktrees list into this project's copies
/// (with lost copies) and read-only others (O4).
final class WorktreeListSectionsTests: XCTestCase {
  private let first = UUID()
  private let second = UUID()

  private func copy(_ path: String, branch: String = "cos/fix", base: String = "aaa", agent: UUID) -> RecordedCopy {
    RecordedCopy(path: path, branch: branch, baseCommit: base, baseBranch: "main", agentIDs: [agent])
  }

  func testSessionsRecordingTheSameFolderBecomeOneCopyWithEveryAgent() {
    let grouped = RecordedCopies.grouping([
      copy("/private/tmp/repo.worktrees/fix", base: "old", agent: first),
      copy("/private/tmp/repo.worktrees/other", branch: "cos/other", agent: first),
      copy("/private/tmp/repo.worktrees/fix", base: "new", agent: second),
    ])
    guard case let .loaded(copies) = grouped else { return XCTFail("expected loaded") }
    XCTAssertEqual(copies.count, 2)
    XCTAssertEqual(copies[0].agentIDs, [first, second])
    XCTAssertEqual(copies[0].baseCommit, "new", "the newest record describes the folder")
  }

  func testSectionsSplitThisProjectsCopiesFromOthersAndSkipTheMainWorktree() {
    let mineRecord = copy("/private/tmp/repo.worktrees/mine", agent: first)
    let theirsRecord = copy("/private/tmp/repo.worktrees/theirs", agent: second)
    let inventory = WorktreeInventory(
      repositoryToplevel: "/private/tmp/repo",
      rows: [
        row("/private/tmp/repo", ownership: .mainWorktree),
        row(mineRecord.path, ownership: .owned(mineRecord)),
        row(theirsRecord.path, ownership: .owned(theirsRecord)),
        row("/private/tmp/by-hand", ownership: .outsideCopiesFolder),
      ])
    let sections = inventory.sections(projectAgentIDs: [first], projectFolders: ["/private/tmp/repo"])
    XCTAssertEqual(sections.mine.map(\.listing.path), [mineRecord.path])
    XCTAssertEqual(sections.others.map(\.listing.path), [theirsRecord.path, "/private/tmp/by-hand"])
  }

  /// ⟲ Chase 2026-09-30: a lost copy (no saved session records it) is listed with this project's
  /// copies so it can be removed — the same copies "Worktrees (N)" counts. Not a copy a project is
  /// inside, and not one whose folder is gone.
  func testLostCopiesJoinThisProjectsCopiesExceptTheOneTheProjectIsIn() {
    let inventory = WorktreeInventory(
      repositoryToplevel: "/private/tmp/repo",
      rows: [
        row("/private/tmp/repo", ownership: .mainWorktree),
        row("/private/tmp/repo.worktrees/lost", ownership: .notRecorded),
        row("/private/tmp/repo.worktrees/here", ownership: .notRecorded),
        row("/private/tmp/repo.worktrees/gone", ownership: .notRecorded, isPrunable: true),
        row("/private/tmp/by-hand", ownership: .outsideCopiesFolder),
      ])
    let sections = inventory.sections(
      projectAgentIDs: [first], projectFolders: ["/private/tmp/repo", "/private/tmp/repo.worktrees/here/app"])
    XCTAssertEqual(sections.mine.map(\.listing.path), ["/private/tmp/repo.worktrees/lost"])
    XCTAssertEqual(
      sections.others.map(\.listing.path),
      ["/private/tmp/repo.worktrees/here", "/private/tmp/repo.worktrees/gone", "/private/tmp/by-hand"])
  }

  /// ⟲ Review LOW: ANY copy (recorded ones too) that is, or holds, a project folder CommandOS knows
  /// (the open one or a recent one) is read-only — removing it would delete that project.
  func testACopyHoldingAnyKnownProjectFolderIsReadOnly() {
    let mineRecord = copy("/private/tmp/repo.worktrees/mine", agent: first)
    let heldRecord = copy("/private/tmp/repo.worktrees/held", agent: first)
    let inventory = WorktreeInventory(
      repositoryToplevel: "/private/tmp/repo",
      rows: [
        row(mineRecord.path, ownership: .owned(mineRecord)),
        row(heldRecord.path, ownership: .owned(heldRecord)),
        row("/private/tmp/repo.worktrees/exact", ownership: .notRecorded),
      ])
    let sections = inventory.sections(
      projectAgentIDs: [first],
      projectFolders: ["/private/tmp/repo", "/private/tmp/repo.worktrees/held/sub", "/private/tmp/repo.worktrees/exact"])
    XCTAssertEqual(sections.mine.map(\.listing.path), [mineRecord.path])
    XCTAssertEqual(sections.others.map(\.listing.path), [heldRecord.path, "/private/tmp/repo.worktrees/exact"])
  }

  func testIsProjectInsideMatchesTheFolderItselfOrAnythingBelowIt() {
    let copy = "/private/tmp/repo.worktrees/x"
    XCTAssertTrue(WorktreeInventory.isProjectInside(copy, projectFolders: [copy]))
    XCTAssertTrue(WorktreeInventory.isProjectInside(copy, projectFolders: ["/private/tmp/other", copy + "/app"]))
    XCTAssertFalse(WorktreeInventory.isProjectInside(copy, projectFolders: ["/private/tmp/repo", copy + "-2"]))
    XCTAssertFalse(WorktreeInventory.isProjectInside(copy, projectFolders: []))
  }

  private func row(_ path: String, ownership: WorktreeOwnership, isPrunable: Bool = false) -> WorktreeInventoryRow {
    let inspection = WorktreeInspection(
      path: path, repositoryToplevel: "/private/tmp/repo", ownership: ownership, isListed: true, exists: !isPrunable,
      isPrunable: isPrunable, head: "aaa", branch: "cos/x", isDetached: false, lock: .unlocked, contents: .empty,
      operations: [], processIDs: [], branchTip: nil, merge: nil)
    return WorktreeInventoryRow(
      listing: GitWorktree(path: path, head: "aaa", branch: "cos/x", isPrunable: isPrunable), inspection: inspection)
  }
}
