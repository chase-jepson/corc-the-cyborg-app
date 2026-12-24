import Foundation
import PlaybookCore
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// What the Worktrees sheet decides with once a playbook run's copy joins the saved sessions' copies
/// (`JoinedCopyOwnership`), followed through WorktreeCore's planner — the path the sheet takes.
final class PlaybookCopyJoinTests: XCTestCase {
  private static let repo = "/private/tmp/join-repo"
  private static let tip = "1111111111111111111111111111111111111111"

  private func playbookCopy(_ name: String, owner: UUID = UUID(), isInUse: Bool = false) -> PlaybookCopyOwnership {
    PlaybookCopyOwnership(
      recorded: RecordedCopy(
        path: Self.repo + ".worktrees/" + name, branch: "cos/" + name, baseCommit: Self.tip, baseBranch: "main",
        agentIDs: [owner]),
      ownerID: owner, projectID: Self.repo, isInUse: isInUse)
  }

  /// A run record holding a copy in `status`; `isRunning` is what `state.json` says about the run.
  private func held(_ status: PlaybookCopyStatus, isRunning: Bool) -> HeldPlaybookCopy {
    let key = PlaybookKey(repository: Self.repo, projectSubpath: "", id: "security")
    var record = PlaybookRunRecord(
      runID: "2026-10-01-070000-ab12", playbook: key, projectFolder: Self.repo, trigger: .runNow, slot: nil,
      startedAt: Date(timeIntervalSince1970: 0))
    let path = Self.repo + ".worktrees/playbook-security"
    let copy = PlaybookRunCopy(
      ownerID: UUID(),
      worktree: CreatedWorktree(
        path: path, branch: "cos/playbook-security", baseCommit: Self.tip, baseBranch: "main", launchDirectory: path,
        repositoryToplevel: Self.repo),
      status: status)
    record.copy = copy
    return HeldPlaybookCopy(record: record, copy: copy, isRunning: isRunning)
  }

  /// ⟲ Review P2: a run records its copy (`making`) BEFORE `git worktree add` and locks it only after,
  /// and a crash can leave it `making` or `inUse` until the launch sweep. Until the run releases it, its
  /// owner counts as running — whatever `state.json` says (unreadable, moved aside, or not yet naming
  /// the run). A kept copy is in use only while its run runs.
  func testACopyItsRunHasNotReleasedIsInUseWhateverTheStateFileSays() {
    XCTAssertTrue(held(.making, isRunning: false).isInUse)
    XCTAssertTrue(held(.inUse, isRunning: false).isInUse)
    XCTAssertTrue(held(.kept(reason: "x"), isRunning: true).isInUse)
    XCTAssertFalse(held(.kept(reason: "x"), isRunning: false).isInUse)
    XCTAssertFalse(PlaybookCopyStatus.removed.isUnreleased)
    XCTAssertFalse(PlaybookCopyStatus.removedLater.isUnreleased)
  }

  /// ⟲ P2, through the planner: the copy right after `git worktree add` — recorded `making`, listed,
  /// clean, merged, NOT locked yet — is not removable, even when `state.json` doesn't name its run.
  func testACopyBeingMadeIsNotRemovableBeforeItIsLocked() {
    let making = held(.making, isRunning: false)
    let owner = making.copy.ownerID
    let joined = JoinedCopyOwnership.join(
      savedEntries: [], savedProjectAgentIDs: [], liveAgentIDs: [],
      playbookCopies: [playbookCopy("playbook-security", owner: owner, isInUse: making.isInUse)], projectID: Self.repo)
    XCTAssertEqual(joined.liveAgentIDs, [owner])
    let plan = WorktreeCleanupPlanner.plan(inspection(Self.repo + ".worktrees/playbook-security", joined: joined))
    guard case .blocked(let blockers) = plan else { return XCTFail("a copy being made was offered: \(plan)") }
    XCTAssertEqual(blockers, [.inUseByRunningAgent(owner)])
  }

  /// ⟲ Review L2: the row's note agrees with the blocker. A copy its run hasn't released (being made,
  /// in use, or left so by a crash) is "still using", never "kept … could not remove it", even when
  /// `state.json` doesn't name the run.
  func testTheNoteNeverCallsACopyInUseKept() {
    func note(_ copy: HeldPlaybookCopy) -> String {
      PlaybookCopyNote.text(
        playbookName: "Security", isRunning: copy.isRunning, isInUse: copy.isInUse, keptReason: copy.copy.keptReason)
    }
    XCTAssertEqual(note(held(.inUse, isRunning: true)), "Playbook Security: its audit is running in this copy.")
    XCTAssertEqual(note(held(.making, isRunning: false)), "Playbook Security: its run is still using this copy.")
    XCTAssertEqual(note(held(.inUse, isRunning: false)), "Playbook Security: its run is still using this copy.")
    XCTAssertEqual(
      note(held(.kept(reason: "Fence breach: x"), isRunning: false)), "Playbook Security kept this copy: Fence breach: x")
    XCTAssertEqual(
      PlaybookCopyNote.text(playbookName: "Security", isRunning: false, isInUse: false, keptReason: nil),
      "Playbook Security kept this copy: its run could not remove it.")
  }

  /// ⟲ Review L5b: the joined record is the run's own — its owner id, the id its lock names — whatever
  /// ids the caller's `recorded` carries. The lock, the live ids and the running-agent blocker then
  /// always name the same agent.
  func testTheJoinedRecordNamesTheOwnerWhateverTheCallerRecorded() {
    let owner = UUID()
    let path = Self.repo + ".worktrees/playbook-security"
    let copy = PlaybookCopyOwnership(
      recorded: RecordedCopy(
        path: path, branch: "cos/playbook-security", baseCommit: Self.tip, baseBranch: "main", agentIDs: [UUID()]),
      ownerID: owner, projectID: Self.repo, isInUse: true)
    let joined = JoinedCopyOwnership.join(
      savedEntries: [], savedProjectAgentIDs: [], liveAgentIDs: [], playbookCopies: [copy], projectID: Self.repo)
    guard case .loaded(let copies) = joined.recorded else { return XCTFail("\(joined.recorded)") }
    XCTAssertEqual(copies.map(\.agentIDs), [[owner]])
    XCTAssertEqual(copies.map(\.playbookOwnerIDs), [[owner]])
    XCTAssertEqual(WorktreeCleanupPlanner.plan(inspection(path, joined: joined)), .blocked([.inUseByRunningAgent(owner)]))
  }

  /// A clean, merged, unlocked copy at `path` on its recorded branch, owned per `joined` — what the
  /// inspector reads for it (its running agents too: the recorded ones `joined` calls live).
  private func inspection(_ path: String, joined: JoinedCopyOwnership) -> WorktreeInspection {
    let ownership = WorktreeOwnership.of(worktreePath: path, repositoryToplevel: Self.repo, recorded: joined.recorded)
    return WorktreeInspection(
      path: path, repositoryToplevel: Self.repo,
      ownership: ownership, isListed: true, exists: true, isPrunable: false, head: Self.tip,
      branch: ownership.record?.branch, isDetached: false,
      lock: .unlocked, contents: .empty, operations: [], processIDs: [],
      runningAgents: ownership.record?.agentIDs.filter(joined.liveAgentIDs.contains) ?? [], branchTip: Self.tip,
      merge: WorktreeMergeState(
        base: "refs/heads/main", baseLabel: "main", baseCommit: Self.tip, isMerged: true, unmergedCommitCount: 0))
  }

  /// ⟲ Review P1: removing a playbook run's kept copy no longer says "the agent's conversation can no
  /// longer be relaunched" (a run has none); it says the run's report stays. A saved session's copy
  /// keeps its line.
  func testAPlaybookCopysConfirmSaysItsReportStays() {
    let kept = playbookCopy("playbook-security")
    let saved = RecordedCopy(
      path: Self.repo + ".worktrees/fix", branch: "cos/fix", baseCommit: Self.tip, baseBranch: "main", agentIDs: [UUID()])
    let joined = JoinedCopyOwnership.join(
      savedEntries: [saved], savedProjectAgentIDs: Set(saved.agentIDs), liveAgentIDs: [], playbookCopies: [kept],
      projectID: Self.repo)

    let playbookLines = WorktreeCleanupPlanner.plan(inspection(kept.recorded.path, joined: joined)).preview?.summary ?? []
    XCTAssertTrue(playbookLines.contains("This copy belongs to a playbook run. The run's report and findings stay in Playbooks."))
    XCTAssertFalse(playbookLines.contains { $0.contains("relaunched") }, "\(playbookLines)")

    let agentLines = WorktreeCleanupPlanner.plan(inspection(saved.path, joined: joined)).preview?.summary ?? []
    XCTAssertTrue(agentLines.contains("The agent's conversation in this copy can no longer be relaunched."))
    XCTAssertFalse(agentLines.contains { $0.contains("playbook") }, "\(agentLines)")
  }
}
