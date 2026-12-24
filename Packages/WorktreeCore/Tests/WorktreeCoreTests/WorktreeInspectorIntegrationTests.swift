import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Inspector + planner against real git 2.36+ (§3b B1, B2, B3, S4, S9): each case builds the state
/// with real git commands in a real copy, then checks what cleanup decides.
final class WorktreeInspectorIntegrationTests: XCTestCase {
  func testFreshCopyIsReadyAndThePreviewNamesTheExactFolder() async throws {
    let fixture = try await CleanupFixture.make()
    let plan = try await fixture.plan()
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertEqual(preview.path, fixture.copy.path)
    XCTAssertEqual(preview.branch, fixture.copy.branch)
    XCTAssertTrue(preview.isMerged)
    XCTAssertFalse(preview.conversationResumable)
    XCTAssertTrue(preview.summary.contains("Deletes the folder \(fixture.copy.path)."))
    XCTAssertTrue(preview.summary.contains("The agent's conversation in this copy can no longer be relaunched."))
  }

  /// ⟲ B1: `worktree remove` would delete `.env` silently. It must block, listing the file.
  func testIgnoredFileBlocksAndIsListed() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("echo SECRET=1 > .env", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.ignoredFiles([".env"])])
  }

  func testIgnoredFolderBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("mkdir -p node_modules/pkg && echo x > node_modules/pkg/index.js", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.ignoredFiles(["node_modules/"])])
  }

  func testUntrackedAndChangedFilesBlock() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("echo new > notes.md && echo two >> file.txt", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.changedFiles(["file.txt"]), .untrackedFiles(["notes.md"])])
  }

  /// ⟲ B2: a commit made on a detached HEAD exists nowhere else — removing the copy loses it.
  func testDetachedHeadWithACommitBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell(
      "git switch -q --detach && echo lost > lost.txt && git add lost.txt && \(CleanupFixture.commitCommand) -m lost",
      in: fixture.copyURL)
    let lost = try fixture.shell("git rev-parse HEAD", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.commitsOnlyHere([lost]), .detachedHead])
  }

  func testCopySwitchedToAnotherBranchBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git switch -q -c other", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.differentBranch(expected: fixture.copy.branch, actual: "other")])
  }

  /// B2: a rebase stopped on a conflict (HEAD detached mid-rebase).
  func testRebaseInProgressBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("echo main > file.txt && git add . && \(CleanupFixture.commitCommand) -m main-side", in: fixture.repo)
    try fixture.shell("echo copy > file.txt && git add . && \(CleanupFixture.commitCommand) -m copy-side", in: fixture.copyURL)
    _ = try? fixture.shell("git -c core.editor=true rebase main", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertTrue(plan.blockers.contains(.operationInProgress([.rebase])), "\(plan)")
    XCTAssertTrue(plan.blockers.contains(.detachedHead), "\(plan)")
  }

  func testBisectInProgressBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy("a.txt")
    try fixture.commitInCopy("b.txt")
    try fixture.shell("git bisect start HEAD HEAD~2 >/dev/null", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertTrue(plan.blockers.contains(.operationInProgress([.bisect])), "\(plan)")
  }

  /// ⟲ Unmerged commits need the second confirmation, with the count.
  func testUnmergedCommitsNeedApproval() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    let plan = try await fixture.plan()
    guard case let .needsApproval(preview) = plan else { return XCTFail("expected needsApproval, got \(plan)") }
    XCTAssertEqual(preview.unmergedCommitCount, 1)
    XCTAssertFalse(preview.canDeleteBranch)
    XCTAssertTrue(preview.summary.contains("Keeps the branch \(fixture.copy.branch) and its 1 commit not in main."))
  }

  /// ⟲ Merged = the tip is an ancestor of the recorded base branch.
  func testBranchMergedIntoItsBaseIsReadyAndMayBeDeleted() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let plan = try await fixture.plan()
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertTrue(preview.canDeleteBranch)
    XCTAssertEqual(preview.unmergedCommitCount, 0)
  }

  /// ⟲ B3: pushed to a remote (upstream set) but not merged into the base is NOT merged — unlike
  /// `git branch -d`, which accepts a branch merged into its upstream.
  func testPushedButUnmergedBranchIsNotMerged() async throws {
    let fixture = try await CleanupFixture.make()
    let remote = fixture.container.appendingPathComponent("remote.git")
    try fixture.shell("git init -q --bare \(remote.path)", in: fixture.container)
    try fixture.shell("git remote add origin \(remote.path)", in: fixture.repo)
    try fixture.commitInCopy()
    try fixture.shell("git push -q -u origin \(fixture.copy.branch)", in: fixture.copyURL)
    let plan = try await fixture.plan()
    guard case let .needsApproval(preview) = plan else { return XCTFail("expected needsApproval, got \(plan)") }
    XCTAssertFalse(preview.isMerged)
    XCTAssertEqual(preview.unmergedCommitCount, 1)
  }

  /// O3: no recorded base branch (copy made from a detached HEAD) → the main folder's branch.
  func testNoRecordedBaseFallsBackToTheMainFoldersBranch() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let record = fixture.record
    let noBase = RecordedCopy(
      path: record.path, branch: record.branch, baseCommit: record.baseCommit, baseBranch: nil,
      agentIDs: record.agentIDs)
    let inspection = try await fixture.inspect(recorded: .loaded([noBase]))
    XCTAssertEqual(inspection.merge?.baseLabel, "main")
    XCTAssertEqual(inspection.merge?.isMerged, true)
  }

  /// S4: any process working inside the copy blocks — not just CommandOS's agents.
  func testProcessWorkingInsideTheCopyBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["30"]
    sleeper.currentDirectoryURL = fixture.copyURL
    try sleeper.run()
    let plan = try await fixture.plan()
    // `waitUntilExit` can hang in an async test (it needs a run loop); poll instead.
    sleeper.terminate()
    while sleeper.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(plan.blockers, [.processesRunning([sleeper.processIdentifier])])
  }

  func testLockHeldByARunningAgentBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try await WorktreeLocker(launchEnvironment: CleanupFixture.environment)
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: fixture.agentID)
    let plan = try await fixture.plan(liveAgentIDs: [fixture.agentID])
    XCTAssertEqual(plan.blockers, [.lockedByRunningAgent(fixture.agentID)])
  }

  /// An orphaned agent lock (the agent isn't running) doesn't block; the preview says it'll be released.
  func testOrphanedAgentLockIsReleasedAsPartOfRemoval() async throws {
    let fixture = try await CleanupFixture.make()
    try await WorktreeLocker(launchEnvironment: CleanupFixture.environment)
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: fixture.agentID)
    let plan = try await fixture.plan()
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertEqual(preview.staleLockAgent, fixture.agentID)
  }

  func testLockTakenByHandBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git worktree lock --reason 'keep me' \(fixture.copy.path)", in: fixture.repo)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.lockedByOther(reason: "keep me")])
  }

  /// A folder deleted in Finder: git still records it (prunable). Blocked; prune is a later action.
  func testDeletedFolderBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try FileManager.default.removeItem(at: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.folderMissing])
  }

  /// O4: the inventory lists every worktree of the repository; one made by hand is not owned. In the
  /// copies folder with no saved session, it is a lost copy (Chase 2026-09-30): removable when clean.
  func testInventoryListsForeignWorktreesAsNotOwned() async throws {
    let fixture = try await CleanupFixture.make()
    let byHand = fixture.container.appendingPathComponent("repo.worktrees/by-hand")
    try fixture.shell("git worktree add -q -b by-hand \(byHand.path)", in: fixture.repo)
    let inventory = try await fixture.inspector.inventory(
      projectFolder: fixture.repo, recorded: fixture.recorded, liveAgentIDs: [])
    let ownership = { (path: String) in
      inventory.rows.first { PathIdentity.same($0.listing.path, path) }?.inspection?.ownership
    }
    XCTAssertEqual(inventory.rows.count, 3)
    XCTAssertEqual(inventory.rows.first?.inspection?.ownership, .mainWorktree)
    XCTAssertEqual(ownership(fixture.copy.path), .owned(fixture.record))
    XCTAssertEqual(ownership(byHand.path), .notRecorded)
    let foreign = try XCTUnwrap(inventory.rows.first { PathIdentity.same($0.listing.path, byHand.path) }?.inspection)
    let plan = WorktreeCleanupPlanner.plan(foreign)
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertEqual(preview.branch, "by-hand")
    XCTAssertEqual(preview.agentIDs, [])
  }

  /// ⟲ Review F1: `--assume-unchanged` / `--skip-worktree` hide edits from `status`, and a plain
  /// `worktree remove` deletes them. Any such flag blocks.
  func testFilesHiddenFromStatusBlock() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git update-index --assume-unchanged file.txt && echo hidden >> file.txt", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.hiddenChanges(["file.txt"])])
  }

  /// ⟲ Review F1: skip-worktree hides edits the same way.
  func testSkipWorktreeFilesBlock() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git update-index --skip-worktree file.txt && echo hidden >> file.txt", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.hiddenChanges(["file.txt"])])
  }

  /// ⟲ Review F2: git only warns (exit 0) about a folder it can't read, so the copy would look clean.
  func testUnreadableFolderBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    let locked = fixture.copyURL.appendingPathComponent("locked")
    try fixture.shell("mkdir locked && echo x > locked/data && chmod 000 locked", in: fixture.copyURL)
    defer { _ = try? fixture.shell("chmod 755 \(locked.path)", in: fixture.container) }
    let plan = try await fixture.plan()
    guard case let .unreadableContents(warnings)? = plan.blockers.first, plan.blockers.count == 1 else {
      return XCTFail("expected only unreadableContents, got \(plan)")
    }
    XCTAssertTrue(warnings.contains { $0.contains("could not open directory") }, "\(warnings)")
    XCTAssertTrue(plan.blockers[0].message.hasPrefix("Git couldn't read everything in this copy"))
  }

  /// ⟲ Review F3: a CommandOS lock for an agent this copy's saved sessions don't record (e.g. another
  /// CommandOS instance) is never treated as orphaned.
  func testAgentLockNotRecordedForThisCopyIsLockedByOther() async throws {
    let fixture = try await CleanupFixture.make()
    let stranger = UUID()
    try await WorktreeLocker(launchEnvironment: CleanupFixture.environment)
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: stranger)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.lockedByOther(reason: WorktreeLocker.reason(agentID: stranger))])
  }

  /// ⟲ M2: a commit made on a detached HEAD, then left by switching back to the branch, is reachable
  /// only from this copy's HEAD reflog — which removing the copy deletes.
  func testCommitOnlyTheCopysReflogRemembersBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell(
      "git switch -q --detach && echo lost > lost.txt && git add lost.txt && \(CleanupFixture.commitCommand) -m lost"
        + " && git switch -q \(fixture.copy.branch)", in: fixture.copyURL)
    let lost = try fixture.shell("git rev-parse HEAD@{1}", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.commitsOnlyHere([lost])])
  }

  /// M2: refs private to the copy are deleted with it.
  func testWorktreeOnlyRefBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git update-ref refs/worktree/keep HEAD", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertEqual(plan.blockers, [.worktreeOnlyRefs(["refs/worktree/keep"])])
  }

  /// ⟲ L2: a sparse checkout leaves files out as skip-worktree; they aren't on disk, so there is
  /// nothing to lose and the copy isn't blocked forever.
  func testSparseCheckoutLeftOutFilesDoNotBlock() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git sparse-checkout set --no-cone '/.gitignore'", in: fixture.copyURL)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copyURL.appendingPathComponent("file.txt").path))
    guard case .ready = try await fixture.plan() else { return XCTFail("expected ready, got \(try await fixture.plan())") }
  }

  /// ⟲ L3: submodules block up front with a plain reason.
  func testSubmoduleBlocks() async throws {
    let fixture = try await CleanupFixture.make()
    let library = fixture.container.appendingPathComponent("library")
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    try fixture.shell("git init -q -b main && \(CleanupFixture.commitCommand) --allow-empty -m lib", in: library)
    try fixture.shell(
      "git -c protocol.file.allow=always submodule add -q \(library.path) lib && \(CleanupFixture.commitCommand) -m sub",
      in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertTrue(plan.blockers.contains(.submodules(["lib"])), "\(plan)")
  }

  // MARK: H1 — superseded commits the branch's own reflog keeps

  /// ⟲ An amended commit's old version is in the HEAD reflog, but the branch reflog keeps it too.
  func testAmendedCommitDoesNotBlock() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("\(CleanupFixture.commitCommand) --amend -m amended", in: fixture.copyURL)
    let plan = try await fixture.plan()
    guard case let .needsApproval(preview) = plan else { return XCTFail("expected needsApproval, got \(plan)") }
    XCTAssertEqual(preview.unmergedCommitCount, 1)
  }

  /// ⟲ `reset --hard HEAD~1` drops a commit from the branch; its reflog still reaches it.
  func testResetCommitDoesNotBlockRemovalButKeepsTheBranch() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git reset -q --hard HEAD~1", in: fixture.copyURL)
    let plan = try await fixture.plan()
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertFalse(preview.canDeleteBranch, "deleting the branch would drop the reset commit")
    XCTAssertNotNil(preview.branchDeletionUnavailableReason)
  }

  /// ⟲ Rebased onto main, then fast-forward merged: removable with the branch kept; deleting the
  /// branch isn't offered, because its reflog holds the pre-rebase commit.
  func testRebasedThenMergedIsRemovableButTheBranchIsKept() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("echo main > main.txt && git add . && \(CleanupFixture.commitCommand) -m main-side", in: fixture.repo)
    try fixture.shell("git rebase -q main", in: fixture.copyURL)
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let plan = try await fixture.plan()
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertTrue(preview.isMerged)
    XCTAssertFalse(preview.canDeleteBranch)
  }

  /// ⟲ H2: a reflog far longer than a command line allows (4,200 entries) is read without crashing.
  func testVeryLongReflogIsCheckedWithoutCrashing() async throws {
    let fixture = try await CleanupFixture.make()
    // 4,200 real commits in one fast-import, on a ref no branch/tag/remote reaches, then logged as
    // the copy's HEAD history.
    let stream = (1...4200).map { i in
      "commit refs/cos-test/many\ncommitter T <t@example.com> \(1_000_000 + i) +0000\ndata 1\nx\n"
    }.joined()
    let streamFile = fixture.container.appendingPathComponent("stream")
    try Data(stream.utf8).write(to: streamFile)
    try fixture.shell("git fast-import --quiet < \(streamFile.path)", in: fixture.repo)
    try fixture.shell(
      "gitdir=$(git rev-parse --git-dir); git rev-list refs/cos-test/many | while read sha; do "
        + "printf '%s %s T <t@example.com> 1000000 +0000\\tsynthetic\\n' \(fixture.copy.baseCommit) $sha; "
        + "done >> $gitdir/logs/HEAD",
      in: fixture.copyURL)
    let plan = try await fixture.plan()
    guard case let .commitsOnlyHere(commits)? = plan.blockers.first else { return XCTFail("\(plan)") }
    XCTAssertEqual(commits.count, 5)
  }

  /// ⟲ A copy whose recorded branch was deleted reaches the branchMissing blocker (not a git error).
  func testDeletedBranchIsBranchMissing() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git checkout -q --detach && git branch -q -D \(fixture.copy.branch)", in: fixture.copyURL)
    let plan = try await fixture.plan()
    XCTAssertTrue(plan.blockers.contains(.branchMissing(fixture.copy.branch)), "\(plan)")
  }

  /// ⟲ LOW a: copy made from `feat` (commit B only there), then `feat` deleted. The fallback base
  /// makes the copy "merged", but B now lives only on the copy's branch: deleting it must not be offered.
  func testBranchHoldingTheOnlyCopyOfADeletedBasesCommitCannotBeDeleted() async throws {
    let container = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: container) }
    let repo = container.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try CleanupFixture.shell(
      "git init -q -b main && \(CleanupFixture.commitCommand) --allow-empty -m base && git switch -q -c feat"
        + " && echo b > b.txt && git add b.txt && \(CleanupFixture.commitCommand) -m B", in: repo)
    let copy = try await WorktreeCreator(launchEnvironment: CleanupFixture.environment).create(
      WorktreeRequest(projectFolder: repo, taskName: "From feat", provider: "claude", date: Date(), random: "ab12"))
    try CleanupFixture.shell("git switch -q main && git branch -q -D feat", in: repo)
    let record = RecordedCopy(
      path: copy.path, branch: copy.branch, baseCommit: copy.baseCommit, baseBranch: copy.baseBranch, agentIDs: [UUID()])
    let inspection = try await WorktreeInspector(launchEnvironment: CleanupFixture.environment).inspect(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, recorded: .loaded([record]), liveAgentIDs: [])
    let plan = WorktreeCleanupPlanner.plan(inspection)
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertTrue(preview.isMerged, "fallback base: no new commits since the copy was made")
    XCTAssertFalse(preview.canDeleteBranch, "B exists only on the copy's branch")
  }
}
