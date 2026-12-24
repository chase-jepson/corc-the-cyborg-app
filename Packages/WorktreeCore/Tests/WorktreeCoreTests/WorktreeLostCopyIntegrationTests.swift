import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Chase 2026-09-30: a copy CommandOS lost its record of, against real git. Each copy is made by
/// `WorktreeCreator`; its saved session is then gone (`recorded: .loaded([])`), so it is in the
/// copies folder, listed, on disk, and the saved sessions are readable, but none records it.
final class WorktreeLostCopyIntegrationTests: XCTestCase {
  private let noRecords = RecordedCopies.loaded([])

  private func inspectLost(_ fixture: CleanupFixture, liveAgentIDs: Set<UUID> = []) async throws -> WorktreeInspection {
    try await fixture.inspect(liveAgentIDs: liveAgentIDs, recorded: noRecords)
  }

  private func planLost(_ fixture: CleanupFixture, liveAgentIDs: Set<UUID> = []) async throws -> WorktreeCleanupPlan {
    WorktreeCleanupPlanner.plan(try await inspectLost(fixture, liveAgentIDs: liveAgentIDs))
  }

  private func removeLost(
    _ fixture: CleanupFixture, approved: WorktreeInspection, deletesBranch: Bool = false,
    recorded: RecordedCopies? = nil
  ) async throws -> WorktreeRemovalOutcome {
    try await fixture.remover.remove(
      WorktreeRemovalRequest(approved: approved, deletesBranch: deletesBranch), recorded: recorded ?? noRecords,
      liveAgentIDs: [])
  }

  // MARK: Removable when clean

  func testCleanLostCopyIsReadyKeepingTheBranchItIsOn() async throws {
    let fixture = try await CleanupFixture.make()
    let inspection = try await inspectLost(fixture)
    XCTAssertEqual(inspection.ownership, .notRecorded)
    XCTAssertTrue(inspection.isLostCopy)
    let plan = WorktreeCleanupPlanner.plan(inspection)
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertEqual(preview.path, fixture.copy.path)
    XCTAssertEqual(preview.branch, fixture.copy.branch)
    XCTAssertEqual(preview.baseLabel, "main")
    XCTAssertTrue(preview.isMerged)
    XCTAssertEqual(preview.agentIDs, [])
  }

  /// ⟲ The same remover path (re-inspect, last look, plain `worktree remove`): folder gone, branch kept.
  func testRemoverRemovesACleanLostCopyAndKeepsItsBranch() async throws {
    let fixture = try await CleanupFixture.make()
    let outcome = try await removeLost(fixture, approved: try await inspectLost(fixture))
    XCTAssertEqual(outcome.removedPath, fixture.copy.path)
    XCTAssertEqual(outcome.branchOutcome, .kept)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copy.path))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// ⟲ Unmerged commits, measured against the main folder's branch: the second confirmation.
  func testLostCopyWithUnmergedCommitsNeedsApproval() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    let plan = try await planLost(fixture)
    guard case let .needsApproval(preview) = plan else { return XCTFail("expected needsApproval, got \(plan)") }
    XCTAssertEqual(preview.unmergedCommitCount, 1)
    XCTAssertFalse(preview.canDeleteBranch)
    XCTAssertTrue(preview.summary.contains("Keeps the branch \(fixture.copy.branch) and its 1 commit not in main."))
  }

  /// ⟲ Merged into the main folder's branch, but a lost copy's branch is never deleted: the remover
  /// refuses the request and removes nothing.
  func testMergedLostCopyNeverDeletesItsBranch() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let approved = try await inspectLost(fixture)
    guard case let .ready(preview) = WorktreeCleanupPlanner.plan(approved) else { return XCTFail("expected ready") }
    XCTAssertFalse(preview.canDeleteBranch)
    do {
      _ = try await removeLost(fixture, approved: approved, deletesBranch: true)
      XCTFail("expected branchOfLostCopy")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .branchOfLostCopy(fixture.copy.branch))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// ⟲ Review repro (a): the main folder on `feature`, a hand-made copy of `main` in the copies folder.
  /// Removing it never deletes `main`.
  func testLostCopyOfMainNeverDeletesMain() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git switch -q -c feature", in: fixture.repo)
    let copy = fixture.container.appendingPathComponent("repo.worktrees/of-main")
    try fixture.shell("git worktree add -q \(copy.path) main", in: fixture.repo)
    let approved = try await fixture.inspector.inspect(
      path: copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, recorded: noRecords, liveAgentIDs: [])
    guard case let .ready(preview) = WorktreeCleanupPlanner.plan(approved) else { return XCTFail("expected ready") }
    XCTAssertEqual(preview.branch, "main")
    XCTAssertFalse(preview.canDeleteBranch)
    do {
      _ = try await removeLost(fixture, approved: approved, deletesBranch: true)
      XCTFail("expected branchOfLostCopy")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .branchOfLostCopy("main"))
    }
    XCTAssertTrue(try fixture.branchExists("main"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
  }

  /// ⟲ Review repro (b): `worktree add -f` of the branch the MAIN folder has checked out. The copy is
  /// removable, but its branch is the main folder's: never deleted, and the main folder keeps it.
  func testLostCopySharingTheMainFoldersBranchLeavesTheMainFolderOnIt() async throws {
    let fixture = try await CleanupFixture.make()
    let copy = fixture.container.appendingPathComponent("repo.worktrees/twin")
    try fixture.shell("git worktree add -q -f \(copy.path) main", in: fixture.repo)
    let approved = try await fixture.inspector.inspect(
      path: copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, recorded: noRecords, liveAgentIDs: [])
    XCTAssertEqual(approved.branchCheckedOutElsewhere, [PathIdentity.canonical(fixture.repo.path)])
    guard case let .ready(preview) = WorktreeCleanupPlanner.plan(approved) else { return XCTFail("expected ready") }
    XCTAssertFalse(preview.canDeleteBranch)
    do {
      _ = try await removeLost(fixture, approved: approved, deletesBranch: true)
      XCTFail("expected a refusal")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .branchOfLostCopy("main"))
    }
    let outcome = try await removeLost(fixture, approved: approved)
    XCTAssertEqual(outcome.branchOutcome, .kept)
    XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    XCTAssertEqual(try fixture.shell("git symbolic-ref --short HEAD", in: fixture.repo), "main")
    XCTAssertTrue(try fixture.branchExists("main"), "the main folder's branch must survive")
  }

  /// With the main folder on a detached HEAD, "merged" is measured against its commit.
  func testMainFolderOnADetachedHeadIsTheBaseForALostCopy() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git switch -q --detach", in: fixture.repo)
    let head = try fixture.shell("git rev-parse HEAD", in: fixture.repo)
    let inspection = try await inspectLost(fixture)
    XCTAssertEqual(inspection.merge?.baseLabel, String(head.prefix(8)))
    XCTAssertEqual(inspection.merge?.isMerged, true)
  }

  // MARK: Clean means every existing blocker still applies

  /// ⟲ A lost copy is read as deeply as a recorded one: `worktree remove` would delete `.env` silently.
  func testIgnoredFileInALostCopyBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("echo SECRET=1 > .env", in: fixture.copyURL)
    let plan = try await planLost(fixture)
    XCTAssertEqual(plan.blockers, [.ignoredFiles([".env"])])
  }

  func testChangedAndUntrackedFilesInALostCopyBlock() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("echo new > notes.md && echo two >> file.txt", in: fixture.copyURL)
    let plan = try await planLost(fixture)
    XCTAssertEqual(plan.blockers, [.changedFiles(["file.txt"]), .untrackedFiles(["notes.md"])])
  }

  /// ⟲ Any process working inside a lost copy blocks.
  func testProcessInsideALostCopyBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["30"]
    sleeper.currentDirectoryURL = fixture.copyURL
    try sleeper.run()
    let plan = try await planLost(fixture)
    // `waitUntilExit` can hang in an async test (it needs a run loop); poll instead.
    sleeper.terminate()
    while sleeper.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(plan.blockers, [.processesRunning([sleeper.processIdentifier])])
  }

  /// ⟲ No record, so no expected branch: a detached HEAD has no branch to keep its commits.
  func testLostCopyOnADetachedHeadBlocksAndNamesItsCommit() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell(
      "git switch -q --detach && echo lost > lost.txt && git add lost.txt && \(CleanupFixture.commitCommand) -m lost",
      in: fixture.copyURL)
    let lost = try fixture.shell("git rev-parse HEAD", in: fixture.copyURL)
    let plan = try await planLost(fixture)
    XCTAssertEqual(plan.blockers, [.commitsOnlyHere([lost]), .detachedHead])
  }

  func testLostCopyOnADetachedHeadWithNoNewCommitsStillBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git switch -q --detach", in: fixture.copyURL)
    let plan = try await planLost(fixture)
    XCTAssertEqual(plan.blockers, [.detachedHead])
  }

  /// ⟲ A CommandOS agent lock on a lost copy can't be tied to a saved session of it, so it is never
  /// treated as stale: it blocks like any other lock.
  func testAgentLockOnALostCopyBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try await WorktreeLocker(launchEnvironment: CleanupFixture.environment)
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: fixture.agentID)
    let plan = try await planLost(fixture)
    XCTAssertEqual(plan.blockers, [.lockedByOther(reason: WorktreeLocker.reason(agentID: fixture.agentID))])
  }

  func testLockTakenByHandOnALostCopyBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git worktree lock --reason 'keep me' \(fixture.copy.path)", in: fixture.repo)
    let plan = try await planLost(fixture)
    XCTAssertEqual(plan.blockers, [.lockedByOther(reason: "keep me")])
  }

  // MARK: The remover re-checks everything

  /// ⟲ A saved session found for the copy after the user looked: nothing is removed.
  func testRecordFoundAfterApprovalIsStateChanged() async throws {
    let fixture = try await CleanupFixture.make()
    let approved = try await inspectLost(fixture)
    do {
      _ = try await removeLost(fixture, approved: approved, recorded: fixture.recorded)
      XCTFail("expected stateChanged")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .stateChanged)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// ⟲ An ignored file written after the user looked: nothing is removed.
  func testNewIgnoredFileInALostCopyAfterApprovalIsStateChanged() async throws {
    let fixture = try await CleanupFixture.make()
    let approved = try await inspectLost(fixture)
    try fixture.shell("echo SECRET=1 > .env", in: fixture.copyURL)
    do {
      _ = try await removeLost(fixture, approved: approved)
      XCTFail("expected stateChanged")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .stateChanged)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copyURL.appendingPathComponent(".env").path))
  }

  // MARK: Everything else stays blocked

  /// ⟲ A clean worktree outside the copies folder is still never removable.
  func testCleanWorktreeOutsideTheCopiesFolderStaysBlocked() async throws {
    let fixture = try await CleanupFixture.make()
    let elsewhere = fixture.container.appendingPathComponent("elsewhere")
    try fixture.shell("git worktree add -q -b elsewhere \(elsewhere.path)", in: fixture.repo)
    let inspection = try await fixture.inspector.inspect(
      path: elsewhere.path, repositoryToplevel: fixture.copy.repositoryToplevel, recorded: noRecords, liveAgentIDs: [])
    XCTAssertEqual(WorktreeCleanupPlanner.plan(inspection).blockers, [.notOwned(.outsideCopiesFolder)])
    XCTAssertEqual(inspection.contents, .empty, "a foreign worktree is never read deeply")
  }

  func testUnreadableSavedSessionsStillBlockTheCopy() async throws {
    let fixture = try await CleanupFixture.make()
    let inspection = try await fixture.inspect(recorded: .unreadable)
    XCTAssertFalse(inspection.isLostCopy)
    XCTAssertEqual(WorktreeCleanupPlanner.plan(inspection).blockers, [.notOwned(.savedSessionsUnreadable)])
  }

  /// A lost copy whose folder was deleted in Finder: git still records it; it stays blocked.
  func testLostCopyWithItsFolderDeletedStaysBlocked() async throws {
    let fixture = try await CleanupFixture.make()
    try FileManager.default.removeItem(at: fixture.copyURL)
    let inspection = try await inspectLost(fixture)
    XCTAssertFalse(inspection.isLostCopy)
    XCTAssertEqual(WorktreeCleanupPlanner.plan(inspection).blockers, [.folderMissing])
  }

  // MARK: The sheet's sections

  /// The inventory lists a lost copy with this project's copies — unless a project is inside it.
  func testInventoryListsALostCopyWithThisProjectsCopies() async throws {
    let fixture = try await CleanupFixture.make()
    let inventory = try await fixture.inspector.inventory(projectFolder: fixture.repo, recorded: noRecords, liveAgentIDs: [])
    let mine = inventory.sections(projectAgentIDs: [], projectFolders: [fixture.repo.path]).mine
    XCTAssertEqual(mine.map { PathIdentity.canonical($0.listing.path) }, [fixture.copy.path])
    let insideCopy = inventory.sections(projectAgentIDs: [], projectFolders: [fixture.repo.path, fixture.copy.path])
    XCTAssertEqual(insideCopy.mine, [])
    XCTAssertEqual(insideCopy.others.count, 1)
  }
}
