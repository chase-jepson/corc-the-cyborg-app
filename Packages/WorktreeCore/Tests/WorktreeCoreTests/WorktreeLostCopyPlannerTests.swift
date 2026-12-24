import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Chase 2026-09-30: a "lost copy" — in the copies folder, listed, on disk, saved sessions readable,
/// but no saved session records it — may be removed after the usual confirm, and only when clean.
/// Pure planner cases; the real-git ones are in `WorktreeLostCopyIntegrationTests`.
final class WorktreeLostCopyPlannerTests: XCTestCase {
  private static let path = "/private/tmp/repo.worktrees/lost"
  private static let tip = "1111111111111111111111111111111111111111"
  private static let merged = WorktreeMergeState(
    base: "refs/heads/main", baseLabel: "main", baseCommit: tip, isMerged: true, unmergedCommitCount: 0)
  private static let unmerged = WorktreeMergeState(
    base: "refs/heads/main", baseLabel: "main", baseCommit: "2222222222222222222222222222222222222222",
    isMerged: false, unmergedCommitCount: 2)

  private func lost(
    ownership: WorktreeOwnership = .notRecorded, isListed: Bool = true, exists: Bool = true,
    isPrunable: Bool = false, head: String? = tip, branch: String? = "cos/lost", isDetached: Bool = false,
    lock: WorktreeLockState = .unlocked,
    identity: WorktreeIdentity = WorktreeIdentity(symlinks: [], matchingListings: 1, isRecordedPathExact: true),
    contents: WorktreeContents = .empty, operations: [WorktreeOperation] = [], processIDs: [Int32] = [],
    branchTip: String? = tip, merge: WorktreeMergeState? = merged, branchCheckedOutElsewhere: [String] = []
  ) -> WorktreeInspection {
    WorktreeInspection(
      path: Self.path, repositoryToplevel: "/private/tmp/repo", ownership: ownership, isListed: isListed,
      exists: exists, isPrunable: isPrunable, head: head, branch: branch, isDetached: isDetached, lock: lock,
      identity: identity, contents: contents, operations: operations, processIDs: processIDs,
      branchTip: branchTip, merge: merge, branchCheckedOutElsewhere: branchCheckedOutElsewhere)
  }

  private static let record = RecordedCopy(
    path: path, branch: "cos/lost", baseCommit: tip, baseBranch: "main", agentIDs: [UUID()])

  private func plan(_ inspection: WorktreeInspection) -> WorktreeCleanupPlan {
    WorktreeCleanupPlanner.plan(inspection)
  }

  // MARK: Removable when clean

  func testCleanLostCopyOnItsBranchTipIsReadyAndKeepsTheBranchItIsOn() {
    let plan = plan(lost())
    guard case let .ready(preview) = plan else { return XCTFail("expected ready, got \(plan)") }
    XCTAssertEqual(preview.path, Self.path)
    XCTAssertEqual(preview.branch, "cos/lost")
    XCTAssertEqual(preview.branchTip, Self.tip)
    XCTAssertEqual(preview.agentIDs, [])
    XCTAssertFalse(preview.hasSavedSessions)
    XCTAssertNil(preview.staleLockAgent)
    XCTAssertFalse(preview.conversationResumable)
  }

  /// ⟲ No saved session → no conversation to warn about; the confirm says why the copy is there.
  func testLostCopyPreviewSaysNoSavedSessionInsteadOfTheRelaunchLine() {
    guard let preview = plan(lost()).preview else { return XCTFail("expected a preview") }
    XCTAssertEqual(preview.summary, [
      "Deletes the folder \(Self.path).",
      "Keeps the branch cos/lost (already merged into main).",
      "No saved session points to this copy, so there is no agent conversation to relaunch.",
    ])
  }

  /// ⟲ Unmerged commits: the existing second confirmation, with the count.
  func testUnmergedLostCopyNeedsTheSecondConfirmation() {
    let plan = plan(lost(merge: Self.unmerged))
    guard case let .needsApproval(preview) = plan else { return XCTFail("expected needsApproval, got \(plan)") }
    XCTAssertEqual(preview.unmergedCommitCount, 2)
    XCTAssertFalse(preview.canDeleteBranch)
  }

  /// ⟲ Review MED: a lost copy's branch may be any branch (even `main`), and nothing shows CommandOS
  /// made it — "Also delete branch" is never offered, even when merged and nothing would be lost.
  func testLostCopyNeverOffersBranchDeletion() {
    guard case let .ready(preview) = plan(lost()) else { return XCTFail("expected ready") }
    XCTAssertTrue(preview.isMerged)
    XCTAssertFalse(preview.canDeleteBranch)
    XCTAssertEqual(preview.branchKeepReason, .noSavedSession)
    XCTAssertEqual(
      preview.branchDeletionUnavailableReason,
      "The branch can't be deleted here: no saved session shows Corc made it.")
  }

  /// ⟲ Review MED: a branch another worktree (the main folder included) has checked out is never
  /// deleted — for a recorded copy too.
  func testBranchCheckedOutInAnotherWorktreeIsNeverOffered() {
    let inspection = lost(ownership: .owned(Self.record), branchCheckedOutElsewhere: ["/private/tmp/repo"])
    guard case let .ready(preview) = plan(inspection) else { return XCTFail("expected ready") }
    XCTAssertFalse(preview.canDeleteBranch)
    XCTAssertEqual(preview.branchKeepReason, .checkedOutElsewhere(["/private/tmp/repo"]))
    XCTAssertEqual(
      preview.branchDeletionUnavailableReason,
      "The branch can't be deleted here: it's checked out in /private/tmp/repo.")
    XCTAssertTrue(preview.summary.contains("Keeps the branch cos/lost (already merged into main)."))
  }

  /// The recorded, merged, unshared branch is still offered.
  func testRecordedMergedBranchCheckedOutNowhereElseIsStillOffered() {
    guard case let .ready(preview) = plan(lost(ownership: .owned(Self.record))) else { return XCTFail("expected ready") }
    XCTAssertTrue(preview.canDeleteBranch)
    XCTAssertNil(preview.branchKeepReason)
    XCTAssertTrue(preview.summary.contains("Keeps the branch cos/lost (already merged into main) unless you also delete it."))
  }

  /// ⟲ Which worktrees have a branch checked out: names match ignoring case (on a case-insensitive
  /// disk two spellings can be one branch file), and detached worktrees never match.
  func testBranchCheckedOutMatchIgnoresCase() {
    let listed = [
      GitWorktree(path: "/private/tmp/repo", head: Self.tip, branch: "main"),
      GitWorktree(path: "/private/tmp/repo.worktrees/a", head: Self.tip, branch: "cos/Fix"),
      GitWorktree(path: "/private/tmp/repo.worktrees/b", head: Self.tip, branch: nil, isDetached: true),
    ]
    XCTAssertEqual(WorktreeListing.folders(checkingOut: "cos/fix", in: listed), ["/private/tmp/repo.worktrees/a"])
    XCTAssertEqual(WorktreeListing.folders(checkingOut: "MAIN", in: listed), ["/private/tmp/repo"])
    XCTAssertEqual(WorktreeListing.folders(checkingOut: "cos/other", in: listed), [])
  }

  /// ⟲ Lock wording: a CommandOS agent's lock names no id; any other lock keeps git's reason.
  func testAgentLockMessageShowsNoID() {
    let agentLock = WorktreeBlocker.lockedByOther(reason: WorktreeLocker.reason(agentID: UUID()))
    XCTAssertEqual(agentLock.message, "A Corc agent's lock is still on this copy.")
    XCTAssertEqual(WorktreeBlocker.lockedByOther(reason: "keep me").message, "The copy is locked (keep me).")
    XCTAssertEqual(WorktreeBlocker.lockedByOther(reason: nil).message, "The copy is locked.")
  }

  // MARK: No record means no expected branch — the checkout must prove itself

  /// ⟲ A detached HEAD has no branch to keep its commits: blocked.
  func testLostCopyOnADetachedHeadIsBlocked() {
    let inspection = lost(branch: nil, isDetached: true, branchTip: nil, merge: nil)
    XCTAssertEqual(plan(inspection).blockers, [.detachedHead])
  }

  /// Fail closed: a listing that names no branch (and doesn't say detached) is treated as detached.
  func testLostCopyWithNoBranchIsBlockedAsDetached() {
    XCTAssertEqual(plan(lost(branch: nil, branchTip: nil, merge: nil)).blockers, [.detachedHead])
  }

  /// ⟲ The branch it is on no longer resolves.
  func testLostCopyWhoseBranchIsGoneIsBlocked() {
    XCTAssertEqual(plan(lost(branchTip: nil, merge: nil)).blockers, [.branchMissing("cos/lost")])
  }

  /// ⟲ HEAD must be the branch's tip.
  func testLostCopyWhoseHeadIsNotItsBranchTipIsBlocked() {
    let inspection = lost(head: "4444444444444444444444444444444444444444")
    XCTAssertEqual(plan(inspection).blockers, [.headNotAtBranchTip])
  }

  // MARK: Every existing blocker still applies

  func testEveryActivityContentAndOperationBlockerStillBlocksALostCopy() {
    let agent = UUID()
    var unreadable = WorktreeContents.empty
    unreadable.readWarnings = ["could not open directory 'x/'"]
    var onlyHere = WorktreeContents.empty
    onlyHere.onlyHereCommits = ["5555555555555555555555555555555555555555"]
    var privateRefs = WorktreeContents.empty
    privateRefs.worktreeRefs = ["refs/worktree/keep"]
    var submodules = WorktreeContents.empty
    submodules.submodules = ["lib"]
    let cases: [(WorktreeInspection, WorktreeBlocker)] = [
      (lost(processIDs: [42]), .processesRunning([42])),
      (lost(lock: .agent(agent, isRunning: true)), .lockedByRunningAgent(agent)),
      (lost(lock: .other(reason: "keep me")), .lockedByOther(reason: "keep me")),
      (lost(contents: WorktreeContents(changed: ["a.txt"])), .changedFiles(["a.txt"])),
      (lost(contents: WorktreeContents(untracked: ["b.txt"])), .untrackedFiles(["b.txt"])),
      (lost(contents: WorktreeContents(ignored: [".env"])), .ignoredFiles([".env"])),
      (lost(contents: WorktreeContents(hidden: ["c.txt"])), .hiddenChanges(["c.txt"])),
      (lost(contents: unreadable), .unreadableContents(["could not open directory 'x/'"])),
      (lost(contents: onlyHere), .commitsOnlyHere(["5555555555555555555555555555555555555555"])),
      (lost(contents: privateRefs), .worktreeOnlyRefs(["refs/worktree/keep"])),
      (lost(contents: submodules), .submodules(["lib"])),
      (lost(operations: [.merge]), .operationInProgress([.merge])),
    ]
    for (inspection, blocker) in cases {
      XCTAssertEqual(plan(inspection).blockers, [blocker])
    }
  }

  func testIdentityBlockersStillBlockALostCopy() {
    let symlinked = WorktreeIdentity(symlinks: [Self.path], matchingListings: 1, isRecordedPathExact: true)
    XCTAssertEqual(plan(lost(identity: symlinked)).blockers, [.symlinkedFolder([Self.path])])
    let twice = WorktreeIdentity(symlinks: [], matchingListings: 2, isRecordedPathExact: true)
    XCTAssertEqual(plan(lost(identity: twice)).blockers, [.ambiguousListing])
  }

  // MARK: Everything that isn't a lost copy stays blocked as before

  /// ⟲ Clean or not, these are never removable.
  func testOtherWorktreesStayBlockedEvenWhenClean() {
    for ownership in [WorktreeOwnership.outsideCopiesFolder, .mainWorktree, .savedSessionsUnreadable] {
      XCTAssertEqual(plan(lost(ownership: ownership)).blockers, [.notOwned(ownership)], "\(ownership)")
    }
  }

  func testLostCopyNotListedOrWithItsFolderGoneStaysBlocked() {
    XCTAssertEqual(plan(lost(isListed: false)).blockers, [.notListed])
    XCTAssertEqual(plan(lost(exists: false)).blockers, [.folderMissing])
    XCTAssertEqual(plan(lost(isPrunable: true)).blockers, [.folderMissing])
  }

  /// ⟲ Only a copy in the copies folder that is listed, on disk, and not prunable is a lost copy.
  func testIsLostCopyNeedsNoRecordAListingAndTheFolder() {
    XCTAssertTrue(lost().isLostCopy)
    XCTAssertFalse(lost(isListed: false).isLostCopy)
    XCTAssertFalse(lost(exists: false).isLostCopy)
    XCTAssertFalse(lost(isPrunable: true).isLostCopy)
    XCTAssertFalse(lost(ownership: .outsideCopiesFolder).isLostCopy)
    XCTAssertFalse(lost(ownership: .savedSessionsUnreadable).isLostCopy)
    XCTAssertFalse(lost(ownership: .owned(Self.record)).isLostCopy)
  }
}
