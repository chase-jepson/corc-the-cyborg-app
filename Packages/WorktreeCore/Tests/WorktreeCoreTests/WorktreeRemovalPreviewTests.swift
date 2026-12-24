import XCTest
@testable import WorktreeCore

/// What the confirm step says removal means for whoever recorded the copy (review P1).
final class WorktreeRemovalPreviewTests: XCTestCase {
  private static let path = "/private/tmp/repo.worktrees/x"
  private static let tip = "1111111111111111111111111111111111111111"
  private let agent = UUID()
  private let playbookOwner = UUID()

  private func summary(agentIDs: [UUID], playbookOwnerIDs: [UUID]) -> [String]? {
    let record = RecordedCopy(
      path: Self.path, branch: "cos/x", baseCommit: Self.tip, baseBranch: "main", agentIDs: agentIDs,
      playbookOwnerIDs: playbookOwnerIDs)
    let inspection = WorktreeInspection(
      path: Self.path, repositoryToplevel: "/private/tmp/repo", ownership: .owned(record), isListed: true,
      exists: true, isPrunable: false, head: Self.tip, branch: "cos/x", isDetached: false, lock: .unlocked,
      contents: .empty, operations: [], processIDs: [], branchTip: Self.tip,
      merge: WorktreeMergeState(
        base: "refs/heads/main", baseLabel: "main", baseCommit: Self.tip, isMerged: true, unmergedCommitCount: 0))
    return WorktreeCleanupPlanner.plan(inspection).preview?.summary
  }

  private static let agentLine = "The agent's conversation in this copy can no longer be relaunched."
  private static let playbookLine = "This copy belongs to a playbook run. The run's report and findings stay in Playbooks."

  /// An agent's copy: unchanged.
  func testAnAgentsCopySaysItsConversationCanNoLongerBeRelaunched() {
    XCTAssertEqual(summary(agentIDs: [agent], playbookOwnerIDs: []), [
      "Deletes the folder \(Self.path).",
      "Keeps the branch cos/x (already merged into main) unless you also delete it.",
      Self.agentLine,
    ])
  }

  /// ⟲ P1: a playbook run's copy has no conversation to relaunch; it says what stays.
  func testAPlaybookRunsCopySaysItsReportStaysNotTheRelaunchLine() {
    XCTAssertEqual(summary(agentIDs: [playbookOwner], playbookOwnerIDs: [playbookOwner]), [
      "Deletes the folder \(Self.path).",
      "Keeps the branch cos/x (already merged into main) unless you also delete it.",
      Self.playbookLine,
    ])
  }

  /// Recorded by both (never made that way, but defined): both lines.
  func testACopyRecordedByBothSaysBoth() {
    let lines = summary(agentIDs: [agent, playbookOwner], playbookOwnerIDs: [playbookOwner]) ?? []
    XCTAssertTrue(lines.contains(Self.agentLine))
    XCTAssertTrue(lines.contains(Self.playbookLine))
  }

  /// Grouping keeps every playbook owner, like every agent id.
  func testGroupingKeepsEveryPlaybookOwner() {
    let saved = RecordedCopy(path: Self.path, branch: "cos/x", baseCommit: "a", baseBranch: "main", agentIDs: [agent])
    let run = RecordedCopy(
      path: Self.path, branch: "cos/x", baseCommit: "a", baseBranch: "main", agentIDs: [playbookOwner],
      playbookOwnerIDs: [playbookOwner])
    guard case let .loaded(copies) = RecordedCopies.grouping([saved, run]) else { return XCTFail("expected loaded") }
    XCTAssertEqual(copies.map(\.agentIDs), [[agent, playbookOwner]])
    XCTAssertEqual(copies.map(\.playbookOwnerIDs), [[playbookOwner]])
  }
}
