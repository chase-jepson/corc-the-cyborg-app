import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Review P2: a copy is recorded BEFORE `git worktree add` and locked only after it, so for a moment
/// it is listed, on disk, clean, owned — and not locked. Its agent (a playbook run's owner, or an
/// agent pane) is already running. A running recorded agent blocks removal, lock or no lock.
final class WorktreeRunningAgentTests: XCTestCase {
  /// The fixture's copy is in exactly that state: made by `WorktreeCreator`, recorded, not locked.
  func testACopyWhoseRecordedAgentIsRunningIsBlockedBeforeItIsLocked() async throws {
    let fixture = try await CleanupFixture.make()
    let idle = try await fixture.inspect()
    XCTAssertEqual(idle.lock, .unlocked)
    guard case .ready = WorktreeCleanupPlanner.plan(idle) else { return XCTFail("setup: an idle clean copy is ready") }

    let starting = try await fixture.inspect(liveAgentIDs: [fixture.agentID])
    XCTAssertEqual(starting.lock, .unlocked)
    XCTAssertEqual(starting.runningAgents, [fixture.agentID])
    XCTAssertEqual(WorktreeCleanupPlanner.plan(starting).blockers, [.inUseByRunningAgent(fixture.agentID)])
  }

  /// ⟲ The remover reads the live agents again: a copy approved while idle, whose agent starts before
  /// removal, is not removed.
  func testTheRemoverRefusesACopyWhoseAgentStartedAfterApproval() async throws {
    let fixture = try await CleanupFixture.make()
    let approved = try await fixture.inspect()
    do {
      _ = try await fixture.remover.remove(
        WorktreeRemovalRequest(approved: approved), recorded: fixture.recorded, liveAgentIDs: [fixture.agentID])
      XCTFail("removed a copy whose agent is running")
    } catch let error as WorktreeRemovalError {
      XCTAssertEqual(error, .stateChanged)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// ⟲ And refuses outright when the agent was already running at approval.
  func testTheRemoverRefusesACopyWhoseAgentIsRunning() async throws {
    let fixture = try await CleanupFixture.make()
    let approved = try await fixture.inspect(liveAgentIDs: [fixture.agentID])
    do {
      _ = try await fixture.remover.remove(
        WorktreeRemovalRequest(approved: approved), recorded: fixture.recorded, liveAgentIDs: [fixture.agentID])
      XCTFail("removed a copy whose agent is running")
    } catch let error as WorktreeRemovalError {
      XCTAssertEqual(error, .blocked([.inUseByRunningAgent(fixture.agentID)]))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// A running agent that holds the copy's lock is reported once, as the lock.
  func testARunningAgentsOwnLockIsOneBlocker() {
    let agent = UUID()
    let record = RecordedCopy(
      path: "/private/tmp/repo.worktrees/x", branch: "cos/x", baseCommit: "a", baseBranch: "main", agentIDs: [agent])
    let inspection = WorktreeInspection(
      path: record.path, repositoryToplevel: "/private/tmp/repo", ownership: .owned(record), isListed: true,
      exists: true, isPrunable: false, head: "a", branch: "cos/x", isDetached: false,
      lock: .agent(agent, isRunning: true), contents: .empty, operations: [], processIDs: [], runningAgents: [agent],
      branchTip: "a",
      merge: WorktreeMergeState(base: "refs/heads/main", baseLabel: "main", baseCommit: "a", isMerged: true, unmergedCommitCount: 0))
    XCTAssertEqual(WorktreeCleanupPlanner.plan(inspection).blockers, [.lockedByRunningAgent(agent)])
  }

  func testTheBlockersMessage() {
    XCTAssertEqual(WorktreeBlocker.inUseByRunningAgent(UUID()).message, "An agent or playbook run is still using this copy.")
  }
}
