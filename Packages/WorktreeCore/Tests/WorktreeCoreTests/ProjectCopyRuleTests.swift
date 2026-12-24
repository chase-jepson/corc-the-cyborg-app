import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Review W1: the toolbar's "Worktrees (N)" and the sheet's "This project's copies" decide "is this
/// one of this project's copies" with ONE rule, so the count always equals the rows the sheet lists.
final class ProjectCopyRuleTests: XCTestCase {
  private let repo = "/private/tmp/rule-repo"
  private let mine = UUID()
  private let theirs = UUID()

  private func copy(_ name: String) -> String { repo + ".worktrees/" + name }

  private func isCopy(
    _ path: String, ownership: WorktreeOwnership, exists: Bool = true, isPrunable: Bool = false,
    projectFolders: [String]? = nil
  ) -> Bool {
    ProjectCopyRule.isProjectCopy(
      path: path, isPrunable: isPrunable, exists: exists, ownership: ownership, repositoryToplevel: repo,
      projectAgentIDs: [mine], projectFolders: projectFolders ?? [repo])
  }

  private func owned(_ path: String, by agent: UUID) -> WorktreeOwnership {
    .owned(RecordedCopy(path: path, branch: "cos/x", baseCommit: "a", baseBranch: "main", agentIDs: [agent]))
  }

  func testTheRule() {
    XCTAssertTrue(isCopy(copy("fix"), ownership: owned(copy("fix"), by: mine)), "this project's recorded copy")
    XCTAssertTrue(isCopy(copy("lost"), ownership: .notRecorded), "a lost copy")
    XCTAssertFalse(isCopy(copy("theirs"), ownership: owned(copy("theirs"), by: theirs)), "another project's copy")
    XCTAssertFalse(isCopy(repo, ownership: .mainWorktree), "the main checkout")
    XCTAssertFalse(isCopy("/private/tmp/by-hand", ownership: .outsideCopiesFolder), "outside the copies folder")
    XCTAssertFalse(isCopy(repo + ".worktrees", ownership: .outsideCopiesFolder), "the copies folder itself")
    XCTAssertFalse(
      isCopy(copy("held"), ownership: .notRecorded, projectFolders: [repo, copy("held") + "/app"]), "holds a project")
  }

  /// A copy whose folder is gone is never one of this project's copies — prunable or not (a locked
  /// worktree is never prunable), recorded or lost. The sheet lists it read-only; nothing can remove it.
  func testACopyWhoseFolderIsGoneIsNotACopy() {
    for ownership in [owned(copy("x"), by: mine), .notRecorded, .savedSessionsUnreadable] {
      XCTAssertFalse(isCopy(copy("x"), ownership: ownership, exists: false, isPrunable: true), "prunable \(ownership)")
      XCTAssertFalse(isCopy(copy("x"), ownership: ownership, exists: false), "gone, not prunable \(ownership)")
      XCTAssertFalse(isCopy(copy("x"), ownership: ownership, isPrunable: true), "prunable, on disk \(ownership)")
    }
  }

  /// Saved sessions that can't be read prove nothing about whose a copy is: every copy in the copies
  /// folder is listed (read-only, with the reason) and counted — never one outside it.
  func testUnreadableSavedSessionsListEveryCopyInTheCopiesFolder() {
    XCTAssertTrue(isCopy(copy("any"), ownership: .savedSessionsUnreadable))
    XCTAssertFalse(isCopy("/private/tmp/by-hand", ownership: .savedSessionsUnreadable))
  }

  /// A row that couldn't be inspected still lands where the rule says, so the count still matches.
  func testARowThatCouldNotBeInspectedIsSortedByTheRule() {
    let lost = WorktreeInventoryRow(
      listing: GitWorktree(path: copy("lost"), head: "a", branch: "cos/lost"), failure: "git failed",
      ownership: .notRecorded, exists: true)
    let gone = WorktreeInventoryRow(
      listing: GitWorktree(path: copy("gone"), head: "a", branch: "cos/gone", isLocked: true), failure: "git failed",
      ownership: .notRecorded, exists: false)
    let sections = WorktreeInventory(repositoryToplevel: repo, rows: [lost, gone])
      .sections(projectAgentIDs: [mine], projectFolders: [repo])
    XCTAssertEqual(sections.mine.map(\.listing.path), [copy("lost")])
    XCTAssertEqual(sections.others.map(\.listing.path), [copy("gone")])
  }

  /// ⟲ Review L5a: the "No saved session" badge follows the row's ownership, so a lost copy that
  /// couldn't be inspected — listed with this project's copies — still says why it is there.
  func testTheNoSavedSessionBadgeFollowsTheRowsOwnership() {
    let listing = GitWorktree(path: copy("x"), head: "a", branch: "cos/x")
    func failed(_ ownership: WorktreeOwnership) -> WorktreeInventoryRow {
      WorktreeInventoryRow(listing: listing, failure: "git failed", ownership: ownership, exists: true)
    }
    func inspected(_ ownership: WorktreeOwnership) -> WorktreeInventoryRow {
      WorktreeInventoryRow(
        listing: listing,
        inspection: WorktreeInspection(
          path: copy("x"), repositoryToplevel: repo, ownership: ownership, isListed: true, exists: true,
          isPrunable: false, head: "a", branch: "cos/x", isDetached: false, lock: .unlocked, contents: .empty,
          operations: [], processIDs: [], branchTip: nil, merge: nil))
    }
    XCTAssertTrue(failed(.notRecorded).hasNoSavedSession, "a lost copy that couldn't be inspected")
    XCTAssertTrue(inspected(.notRecorded).hasNoSavedSession)
    XCTAssertFalse(failed(owned(copy("x"), by: mine)).hasNoSavedSession)
    XCTAssertFalse(inspected(owned(copy("x"), by: mine)).hasNoSavedSession)
    XCTAssertFalse(failed(.savedSessionsUnreadable).hasNoSavedSession, "unreadable is its own message, not this badge")
  }

  // MARK: Against real git

  /// ⟲ W1, end to end: one repository with every kind of entry. The count from git's listing and the
  /// sheet's "This project's copies" from a full inventory are the SAME two copies.
  func testTheCountEqualsTheSheetsRowsForEveryKindOfEntry() async throws {
    let fixture = try await CleanupFixture.make()
    let lost = try await makeCopy(fixture, task: "lost")
    let ownedPrunable = try await makeCopy(fixture, task: "owned-prunable")
    let ownedLockedGone = try await makeCopy(fixture, task: "owned-locked-gone")
    let lostLockedGone = try await makeCopy(fixture, task: "lost-locked-gone")
    let outside = fixture.container.appendingPathComponent("outside").path
    try fixture.shell("git worktree add -q -b outside \(outside)", in: fixture.repo)
    for gone in [ownedLockedGone, lostLockedGone] {
      try fixture.shell("git worktree lock --reason by-hand \(gone.path)", in: fixture.repo)
    }
    for gone in [ownedPrunable, ownedLockedGone, lostLockedGone] {
      try FileManager.default.removeItem(atPath: gone.path)
    }
    let recorded = RecordedCopies.loaded(
      [fixture.record] + [ownedPrunable, ownedLockedGone].map {
        RecordedCopy(path: $0.path, branch: $0.branch, baseCommit: $0.baseCommit, baseBranch: "main", agentIDs: [fixture.agentID])
      })
    let projectAgentIDs: Set<UUID> = [fixture.agentID]
    let projectFolders = [fixture.repo.path]

    let listing = try await fixture.inspector.listing(projectFolder: fixture.repo)
    let byPath = Dictionary(uniqueKeysWithValues: listing.worktrees.map { (PathIdentity.canonical($0.path), $0) })
    XCTAssertEqual(byPath[ownedPrunable.path]?.isPrunable, true, "setup: the unlocked gone copy is prunable")
    XCTAssertEqual(byPath[ownedLockedGone.path]?.isPrunable, false, "setup: a locked gone copy isn't prunable")
    XCTAssertEqual(byPath[lostLockedGone.path]?.isPrunable, false, "setup: a locked gone copy isn't prunable")

    let inventory = try await fixture.inspector.inventory(
      projectFolder: fixture.repo, recorded: recorded, liveAgentIDs: [])
    let rows = inventory.sections(projectAgentIDs: projectAgentIDs, projectFolders: projectFolders).mine
    let count = WorktreeCopyCount.count(
      listed: listing.worktrees, repositoryToplevel: listing.repositoryToplevel, projectFolders: projectFolders,
      recorded: recorded, projectAgentIDs: projectAgentIDs)
    XCTAssertEqual(Set(rows.map { PathIdentity.canonical($0.listing.path) }), [fixture.copy.path, lost.path])
    XCTAssertEqual(count, rows.count)

    // Saved sessions that can't be read: still the same rows on both sides.
    let unreadable = try await fixture.inspector.inventory(
      projectFolder: fixture.repo, recorded: .unreadable, liveAgentIDs: [])
    let unreadableRows = unreadable.sections(projectAgentIDs: projectAgentIDs, projectFolders: projectFolders).mine
    XCTAssertEqual(Set(unreadableRows.map { PathIdentity.canonical($0.listing.path) }), [fixture.copy.path, lost.path])
    XCTAssertEqual(
      WorktreeCopyCount.count(
        listed: listing.worktrees, repositoryToplevel: listing.repositoryToplevel, projectFolders: projectFolders,
        recorded: .unreadable, projectAgentIDs: projectAgentIDs),
      unreadableRows.count)
  }

  private func makeCopy(_ fixture: CleanupFixture, task: String) async throws -> CreatedWorktree {
    try await WorktreeCreator(launchEnvironment: CleanupFixture.environment).create(
      WorktreeRequest(projectFolder: fixture.repo, taskName: task, provider: "claude", date: Date(), random: "ab12"))
  }
}
