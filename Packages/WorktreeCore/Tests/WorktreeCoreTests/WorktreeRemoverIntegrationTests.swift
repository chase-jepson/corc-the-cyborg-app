import XCTest
import GitPanelCore
@testable import WorktreeCore

/// The remover against real git (§3 S2.5, §3b B3): re-inspect right before removing, refuse on any
/// change, never force, keep the branch unless asked AND merged, compare-and-delete at the tip.
final class WorktreeRemoverIntegrationTests: XCTestCase {
  private func remove(
    _ fixture: CleanupFixture, approved: WorktreeInspection, acceptsUnmerged: Bool = false, deletesBranch: Bool = false
  ) async throws -> WorktreeRemovalOutcome {
    try await fixture.remover.remove(
      WorktreeRemovalRequest(approved: approved, acceptsUnmergedCommits: acceptsUnmerged, deletesBranch: deletesBranch),
      recorded: fixture.recorded, liveAgentIDs: [])
  }

  func testRemovesACleanCopyAndKeepsItsBranchByDefault() async throws {
    let fixture = try await CleanupFixture.make()
    let outcome = try await remove(fixture, approved: try await fixture.inspect())
    XCTAssertEqual(outcome.branchOutcome, .kept)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copy.path))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  func testDeletesAMergedBranchWhenAsked() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let outcome = try await remove(fixture, approved: try await fixture.inspect(), deletesBranch: true)
    XCTAssertEqual(outcome.branchOutcome, .deleted)
    XCTAssertFalse(try fixture.branchExists(fixture.copy.branch))
  }

  /// O3: an unmerged branch is never deleted — and asking for it removes nothing at all.
  func testRefusesToDeleteAnUnmergedBranch() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    let approved = try await fixture.inspect()
    do {
      _ = try await remove(fixture, approved: approved, acceptsUnmerged: true, deletesBranch: true)
      XCTFail("expected branchNotMerged")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .branchNotMerged(fixture.copy.branch))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  func testUnmergedCommitsNeedTheSecondConfirmationThenKeepTheBranch() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    let approved = try await fixture.inspect()
    do {
      _ = try await remove(fixture, approved: approved)
      XCTFail("expected needsApproval")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .needsApproval(unmergedCommitCount: 1))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))

    let outcome = try await remove(fixture, approved: approved, acceptsUnmerged: true)
    XCTAssertEqual(outcome.branchOutcome, .kept)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copy.path))
    XCTAssertEqual(try fixture.shell("git rev-parse refs/heads/\(fixture.copy.branch)", in: fixture.repo), approved.branchTip)
  }

  /// ⟲ Re-inspection catches a commit made after the user looked: nothing is removed.
  func testNewCommitAfterApprovalIsStateChanged() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy("first.txt")
    let approved = try await fixture.inspect()
    try fixture.commitInCopy("second.txt")
    do {
      _ = try await remove(fixture, approved: approved, acceptsUnmerged: true)
      XCTFail("expected stateChanged")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .stateChanged)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// ⟲ Re-inspection catches an ignored file written after the user looked (a plain remove would
  /// delete it silently).
  func testNewIgnoredFileAfterApprovalIsStateChanged() async throws {
    let fixture = try await CleanupFixture.make()
    let approved = try await fixture.inspect()
    try fixture.shell("echo SECRET=1 > .env", in: fixture.copyURL)
    do {
      _ = try await remove(fixture, approved: approved)
      XCTFail("expected stateChanged")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .stateChanged)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copyURL.appendingPathComponent(".env").path))
  }

  /// An agent started (and locked the copy) after the user looked.
  func testAgentLockAfterApprovalIsStateChanged() async throws {
    let fixture = try await CleanupFixture.make()
    let approved = try await fixture.inspect()
    try await WorktreeLocker(launchEnvironment: CleanupFixture.environment)
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: UUID())
    do {
      _ = try await remove(fixture, approved: approved)
      XCTFail("expected stateChanged")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .stateChanged)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  func testBlockedCopyIsRefusedEvenIfApprovedAsIs() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("echo SECRET=1 > .env", in: fixture.copyURL)
    let approved = try await fixture.inspect()
    do {
      _ = try await remove(fixture, approved: approved)
      XCTFail("expected blocked")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .blocked([.ignoredFiles([".env"])]))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// A lock left by an agent that isn't running is released as part of the approved removal.
  func testOrphanedAgentLockIsReleasedThenTheCopyRemoved() async throws {
    let fixture = try await CleanupFixture.make()
    try await WorktreeLocker(launchEnvironment: CleanupFixture.environment)
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: fixture.agentID)
    let outcome = try await remove(fixture, approved: try await fixture.inspect())
    XCTAssertEqual(outcome.removedPath, fixture.copy.path)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// Saved sessions that became unreadable since the user looked: nothing is owned any more.
  func testUnreadableSavedSessionsAtRemovalTimeRemoveNothing() async throws {
    let fixture = try await CleanupFixture.make()
    let approved = try await fixture.inspect()
    do {
      _ = try await fixture.remover.remove(
        WorktreeRemovalRequest(approved: approved), recorded: .unreadable, liveAgentIDs: [])
      XCTFail("expected stateChanged")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .stateChanged)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// ⟲ F5/M3: a hung check (here the last look's status) is stopped at the timeout, nothing is
  /// removed, and the copy's lock is free again — an agent can still lock (relaunch into) it.
  func testHungCheckTimesOutRemovesNothingAndFreesTheCopysLock() async throws {
    let fixture = try await CleanupFixture.make()
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, hangs: { $0.contains("status") }), inspector: WorktreeInspector(runner: real),
      timeout: .milliseconds(500))
    let approved = try await fixture.inspect()
    do {
      _ = try await remover.remove(WorktreeRemovalRequest(approved: approved), recorded: fixture.recorded, liveAgentIDs: [])
      XCTFail("expected timedOut")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .timedOut(seconds: "0.5 seconds"))
    }
    try await WorktreeLocker(runner: real, timeout: .seconds(5))
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: UUID())
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// ⟲ M3: `worktree remove` is never cut off by the timeout — a slow remove finishes and is
  /// reported as done, not as a timeout over a half-deleted copy. The remove alone outlasts the whole
  /// timeout, so a timer on it fires however fast the checks ran. The timeout leaves the checks' real
  /// git room on a loaded Mac (they took 0.5–0.7 s at load 18; a 0.4 s timeout cut them off).
  func testSlowRemoveIsNotCutOffByTheTimeout() async throws {
    let fixture = try await CleanupFixture.make()
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let timeout: Duration = .seconds(5)
    let removeStarted = LockedBox(false)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(
        real: real, delaysRemove: timeout + .milliseconds(500), beforeRemove: { removeStarted.set(true) }),
      inspector: WorktreeInspector(runner: real), timeout: timeout)
    let approved = try await fixture.inspect()
    do {
      let outcome = try await remover.remove(
        WorktreeRemovalRequest(approved: approved), recorded: fixture.recorded, liveAgentIDs: [])
      XCTAssertEqual(outcome.branchOutcome, .kept)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copy.path))
    } catch WorktreeRemovalError.timedOut {
      XCTFail(removeStarted.get()
        ? "the timeout cut off the remove"
        : "the checks before the remove outlasted the \(timeout.spokenSeconds) timeout: too loaded to test")
    }
  }

  /// ⟲ M3: a remove that fails after deleting some files is reported as partial, with the recovery.
  func testRemoveThatStopsPartWayIsReportedAsPartial() async throws {
    let fixture = try await CleanupFixture.make()
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, failingRemove: { [file = fixture.copyURL.appendingPathComponent("file.txt")] in
        try? FileManager.default.removeItem(at: file)
      }),
      inspector: WorktreeInspector(runner: real))
    do {
      _ = try await remover.remove(
        WorktreeRemovalRequest(approved: try await fixture.inspect()), recorded: fixture.recorded, liveAgentIDs: [])
      XCTFail("expected partiallyRemoved")
    } catch let error as WorktreeRemovalError {
      guard case let .partiallyRemoved(path, _, toplevel, isFolderGone, _) = error else {
        return XCTFail("expected partiallyRemoved, got \(error)")
      }
      XCTAssertEqual(path, fixture.copy.path)
      XCTAssertFalse(isFolderGone)
      XCTAssertTrue(error.message.contains("git -C '\(toplevel)' worktree prune"), error.message)
    }
  }

  /// ⟲ M3: git refusing because a NEW untracked file appeared after the last look deleted nothing —
  /// a plain failure, not a partial removal (so nothing gets marked removed).
  func testRemoveRefusedOverANewFileIsNotPartial() async throws {
    let fixture = try await CleanupFixture.make()
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, failingRemove: { [file = fixture.copyURL.appendingPathComponent("late.txt")] in
        try? Data("late".utf8).write(to: file)
      }),
      inspector: WorktreeInspector(runner: real))
    do {
      _ = try await remover.remove(
        WorktreeRemovalRequest(approved: try await fixture.inspect()), recorded: fixture.recorded, liveAgentIDs: [])
      XCTFail("expected removeFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .removeFailed(standardError: "refused"))
    }
  }

  /// A line break at the end of a folder's name is part of the name. A refused remove of such a copy, still
  /// whole on disk, is a plain failure too.
  func testRemoveRefusedForACopyWhoseNameEndsInALineBreakIsNotPartial() async throws {
    let fixture = try await CleanupFixture.make()
    let path = fixture.copy.path + "\n"
    try fixture.shell("git worktree move '\(fixture.copy.path)' '\(path)'", in: fixture.repo)
    let recorded = RecordedCopies.loaded([
      RecordedCopy(
        path: path, branch: fixture.copy.branch, baseCommit: fixture.copy.baseCommit,
        baseBranch: fixture.copy.baseBranch, agentIDs: [fixture.agentID])
    ])
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, failingRemove: {}), inspector: WorktreeInspector(runner: real))
    let approved = try await fixture.inspector.inspect(
      path: path, repositoryToplevel: fixture.copy.repositoryToplevel, recorded: recorded, liveAgentIDs: [])
    do {
      _ = try await remover.remove(WorktreeRemovalRequest(approved: approved), recorded: recorded, liveAgentIDs: [])
      XCTFail("expected removeFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .removeFailed(standardError: "refused"))
    }
  }

  /// H1: "Also delete branch" is refused when the branch's history log keeps commits it would lose.
  func testDeletingABranchThatWouldLoseReflogCommitsIsRefused() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git reset -q --hard HEAD~1", in: fixture.copyURL)
    do {
      _ = try await remove(fixture, approved: try await fixture.inspect(), deletesBranch: true)
      XCTFail("expected branchDeletionWouldLoseCommits")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .branchDeletionWouldLoseCommits(fixture.copy.branch))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
  }

  /// ⟲ Review MED (ii): a recorded copy's merged branch that another worktree has checked out (here
  /// with `worktree add -f`) is never deleted: the request is refused and nothing is removed.
  func testBranchCheckedOutInAnotherWorktreeIsRefused() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let twin = fixture.container.appendingPathComponent("twin")
    try fixture.shell("git worktree add -q -f \(twin.path) \(fixture.copy.branch)", in: fixture.repo)
    let approved = try await fixture.inspect()
    XCTAssertEqual(approved.branchCheckedOutElsewhere, [PathIdentity.canonical(twin.path)])
    do {
      _ = try await remove(fixture, approved: approved, deletesBranch: true)
      XCTFail("expected branchCheckedOutElsewhere")
    } catch {
      XCTAssertEqual(
        error as? WorktreeRemovalError,
        .branchCheckedOutElsewhere(branch: fixture.copy.branch, paths: [PathIdentity.canonical(twin.path)]))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.copy.path))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// ⟲ Review MED (ii): the check is repeated from a fresh listing right before the delete. A worktree
  /// that checks the branch out while the copy is being removed keeps the branch.
  func testBranchCheckedOutDuringRemovalIsKept() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let late = fixture.container.appendingPathComponent("late")
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, beforeRemove: { [repo = fixture.repo, branch = fixture.copy.branch] in
        _ = try? CleanupFixture.shell("git worktree add -q -f \(late.path) \(branch)", in: repo)
      }),
      inspector: WorktreeInspector(runner: real))
    let outcome = try await remover.remove(
      WorktreeRemovalRequest(approved: try await fixture.inspect(), deletesBranch: true), recorded: fixture.recorded,
      liveAgentIDs: [])
    XCTAssertEqual(
      outcome.branchOutcome, .keptBecauseInUseElsewhere(checkedOut: [PathIdentity.canonical(late.path)], usedByOperation: []))
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copy.path))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// ⟲ Review 2026-10-01 (W2): git lists a worktree that is mid-rebase as detached, yet the branch it
  /// is rebasing is in use there (`git branch -d` refuses it). A linked worktree starts rebasing the
  /// branch while the copy is removed; the branch is kept.
  func testBranchAnotherWorktreeStartsRebasingDuringRemovalIsKept() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let twin = fixture.container.appendingPathComponent("twin")
    // `-x false` stops the rebase after its one pick, with the twin detached.
    let outcome = try await removeDeletingBranch(fixture) { [repo = fixture.repo, branch = fixture.copy.branch] in
      _ = try? CleanupFixture.shell(
        "git worktree add -q -f \(twin.path) \(branch) && (cd \(twin.path) && \(Self.gitWithIdentity) rebase -q -f"
          + " -x false HEAD~1 >/dev/null 2>&1; true)", in: repo)
    }
    XCTAssertEqual(try Self.detachedFolders(fixture), [PathIdentity.canonical(twin.path)], "the twin isn't rebasing")
    XCTAssertEqual(
      outcome.branchOutcome, .keptBecauseInUseElsewhere(checkedOut: [], usedByOperation: [PathIdentity.canonical(twin.path)]))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// ⟲ W2: the same for a bisect, here in the main worktree (its state is in the shared `.git`).
  func testBranchTheMainWorktreeStartsBisectingDuringRemovalIsKept() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy("one.txt")
    try fixture.commitInCopy("two.txt")
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let outcome = try await removeDeletingBranch(fixture) { [repo = fixture.repo, branch = fixture.copy.branch] in
      _ = try? CleanupFixture.shell(
        "git checkout -q --ignore-other-worktrees \(branch) && git bisect start HEAD HEAD~2 >/dev/null", in: repo)
    }
    XCTAssertEqual(try Self.detachedFolders(fixture), [PathIdentity.canonical(fixture.repo.path)], "not bisecting")
    XCTAssertEqual(
      outcome.branchOutcome,
      .keptBecauseInUseElsewhere(checkedOut: [], usedByOperation: [PathIdentity.canonical(fixture.repo.path)]))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// ⟲ Review W2a: `git rebase --update-refs` also moves every other branch of the stack it rebases,
  /// and lists them in `rebase-merge/update-refs`; `head-name` names only the branch it is on. git
  /// leaves out a branch another worktree has checked out, so the copy's branch can join only once its
  /// copy is gone: a twin on `stack` (one commit on top of the branch) starts such a rebase right after
  /// `worktree remove`. The branch is kept.
  func testBranchAnUpdateRefsRebaseStartsMovingDuringRemovalIsKept() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let twin = fixture.container.appendingPathComponent("twin")
    try fixture.shell("git worktree add -q -f -b stack \(twin.path) \(fixture.copy.branch)", in: fixture.repo)
    try fixture.shell("echo s > s.txt && git add s.txt && \(CleanupFixture.commitCommand) -m stack", in: twin)
    // `-x false` stops the rebase after its first pick, with the twin detached.
    let outcome = try await removeDeletingBranch(fixture, afterRemove: { [twin] in
      _ = try? CleanupFixture.shell(
        "\(Self.gitWithIdentity) rebase -q -f --update-refs -x false HEAD~2 >/dev/null 2>&1; true", in: twin)
    })
    let state = fixture.repo.appendingPathComponent(".git/worktrees/twin/rebase-merge")
    let updateRefs = try String(contentsOf: state.appendingPathComponent("update-refs"), encoding: .utf8)
    XCTAssertTrue(updateRefs.hasPrefix("refs/heads/\(fixture.copy.branch)\n"), "not in update-refs: \(updateRefs)")
    XCTAssertEqual(
      try String(contentsOf: state.appendingPathComponent("head-name"), encoding: .utf8), "refs/heads/stack\n")
    XCTAssertEqual(
      outcome.branchOutcome, .keptBecauseInUseElsewhere(checkedOut: [], usedByOperation: [PathIdentity.canonical(twin.path)]))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// ⟲ Review W2b: another worktree's rebase state that can't be read (no read permission) might name
  /// the branch. The branch is kept — never read as "no rebase" and deleted.
  func testBranchIsKeptWhenAnotherWorktreesRebaseStateCantBeRead() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.commitInCopy()
    try fixture.shell("git merge -q --ff-only \(fixture.copy.branch)", in: fixture.repo)
    let twin = fixture.container.appendingPathComponent("twin")
    try fixture.shell("git worktree add -q --detach \(twin.path)", in: fixture.repo)
    let headName = fixture.repo.appendingPathComponent(".git/worktrees/twin/rebase-merge/head-name")
    let outcome = try await removeDeletingBranch(fixture, afterRemove: { [headName] in
      try? FileManager.default.createDirectory(at: headName.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? Data("refs/heads/other\n".utf8).write(to: headName)
      try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: headName.path)
    })
    XCTAssertThrowsError(try String(contentsOf: headName, encoding: .utf8), "the state file is readable")
    guard case let .keptBecauseStateUnreadable(path, reason) = outcome.branchOutcome else {
      return XCTFail("\(outcome.branchOutcome)")
    }
    XCTAssertTrue(path.hasSuffix("/.git/worktrees/twin/rebase-merge/head-name"), path)
    XCTAssertEqual(reason, "Permission denied")
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.copy.path))
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  private static let gitWithIdentity = "git -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false"

  /// Removes the fixture's copy asking to delete its merged branch; `beforeRemove` runs right before
  /// git's `worktree remove`, after the copy was checked again; `afterRemove` right after it succeeds.
  private func removeDeletingBranch(
    _ fixture: CleanupFixture, beforeRemove: (@Sendable () -> Void)? = nil, afterRemove: (@Sendable () -> Void)? = nil
  ) async throws -> WorktreeRemovalOutcome {
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, beforeRemove: beforeRemove, afterRemove: afterRemove),
      inspector: WorktreeInspector(runner: real))
    return try await remover.remove(
      WorktreeRemovalRequest(approved: try await fixture.inspect(), deletesBranch: true), recorded: fixture.recorded,
      liveAgentIDs: [])
  }

  /// The worktrees git lists as detached — proof the setup really left one mid-rebase or mid-bisect.
  private static func detachedFolders(_ fixture: CleanupFixture) throws -> [String] {
    let listed = GitWorktreeListParser.parse(Data(try fixture.shell("git worktree list --porcelain -z", in: fixture.repo).utf8))
    return listed.filter(\.isDetached).map { PathIdentity.canonical($0.path) }
  }

  /// ⟲ LOW b: the copy's .git file is gone and an ENCLOSING repository exists — its empty
  /// `ls-files --deleted` must not make a half-removed copy look untouched.
  func testRemoveFailureWithTheCopysGitFileGoneIsPartialEvenInsideAnotherRepo() async throws {
    let fixture = try await CleanupFixture.make()
    try fixture.shell("git init -q", in: fixture.container)
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, failingRemove: { [gitFile = fixture.copyURL.appendingPathComponent(".git")] in
        try? FileManager.default.removeItem(at: gitFile)
      }),
      inspector: WorktreeInspector(runner: real))
    do {
      _ = try await remover.remove(
        WorktreeRemovalRequest(approved: try await fixture.inspect()), recorded: fixture.recorded, liveAgentIDs: [])
      XCTFail("expected partiallyRemoved")
    } catch let error as WorktreeRemovalError {
      guard case .partiallyRemoved = error else { return XCTFail("expected partiallyRemoved, got \(error)") }
    }
  }

  /// ⟲ LOW c: the branch's history log gained a commit only it keeps between the inspection and the
  /// last look (here: during the stale-lock release) — the branch is not deleted.
  func testBranchDeleteIsRefusedWhenTheLastLookFindsCommitsItWouldLose() async throws {
    let fixture = try await CleanupFixture.make()
    try await WorktreeLocker(launchEnvironment: CleanupFixture.environment)
      .lock(path: fixture.copy.path, repositoryToplevel: fixture.copy.repositoryToplevel, agentID: fixture.agentID)
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, beforeUnlock: { [copy = fixture.copyURL] in
        _ = try? CleanupFixture.shell(
          "echo x > x.txt && git add x.txt && \(CleanupFixture.commitCommand) -m x && git reset -q --hard HEAD~1", in: copy)
      }),
      inspector: WorktreeInspector(runner: real))
    do {
      _ = try await remover.remove(
        WorktreeRemovalRequest(approved: try await fixture.inspect(), deletesBranch: true), recorded: fixture.recorded,
        liveAgentIDs: [])
      XCTFail("expected branchDeletionWouldLoseCommits")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .branchDeletionWouldLoseCommits(fixture.copy.branch))
    }
    XCTAssertTrue(try fixture.branchExists(fixture.copy.branch))
  }

  /// A remove git refuses before touching anything stays a plain failure.
  func testRemoveRefusedUpFrontIsAPlainFailure() async throws {
    let fixture = try await CleanupFixture.make()
    let real = GitCommandRunner(launchEnvironment: CleanupFixture.environment)
    let remover = WorktreeRemover(
      runner: ScriptedRunner(real: real, failingRemove: {}), inspector: WorktreeInspector(runner: real))
    do {
      _ = try await remover.remove(
        WorktreeRemovalRequest(approved: try await fixture.inspect()), recorded: fixture.recorded, liveAgentIDs: [])
      XCTFail("expected removeFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeRemovalError, .removeFailed(standardError: "refused"))
    }
  }

  /// ⟲ M1: copy A's folder replaced by a symlink to copy B. Removing "A" must not delete B.
  func testSymlinkAtACopysPathNeverRemovesAnotherCopy() async throws {
    let fixture = try await CleanupFixture.make()
    let other = try await WorktreeCreator(launchEnvironment: CleanupFixture.environment).create(
      WorktreeRequest(projectFolder: fixture.repo, taskName: "Other", provider: "claude", date: Date(), random: "ef56"))
    let otherRecord = RecordedCopy(
      path: other.path, branch: other.branch, baseCommit: other.baseCommit, baseBranch: other.baseBranch,
      agentIDs: [UUID()])
    let recorded = RecordedCopies.loaded([fixture.record, otherRecord])
    try FileManager.default.removeItem(at: fixture.copyURL)
    try FileManager.default.createSymbolicLink(atPath: fixture.copy.path, withDestinationPath: other.path)

    let approved = try await fixture.inspect(recorded: recorded)
    XCTAssertTrue(WorktreeCleanupPlanner.plan(approved).blockers.contains(.recordedPathMoved(fixture.copy.path)),
      "\(WorktreeCleanupPlanner.plan(approved))")
    _ = try? await fixture.remover.remove(
      WorktreeRemovalRequest(approved: approved, acceptsUnmergedCommits: true), recorded: recorded, liveAgentIDs: [])
    XCTAssertTrue(FileManager.default.fileExists(atPath: other.path + "/file.txt"), "copy B was deleted")
  }

  /// ⟲ Review F4a: after "Remove + delete branch", a new copy with the same name must not get the
  /// same folder and branch while a saved session still records them.
  func testRemovedCopysNameIsNotReusedWhileASavedSessionRecordsIt() async throws {
    let fixture = try await CleanupFixture.make()
    _ = try await remove(fixture, approved: try await fixture.inspect(), deletesBranch: true)
    XCTAssertFalse(try fixture.branchExists(fixture.copy.branch))

    let next = try await WorktreeCreator(launchEnvironment: CleanupFixture.environment).create(
      WorktreeRequest(
        projectFolder: fixture.repo, taskName: "Cleanup", provider: "claude", date: Date(), random: "cd34",
        reserved: [ReservedCopy(path: fixture.copy.path, branch: fixture.copy.branch)]))
    XCTAssertEqual(next.branch, fixture.copy.branch + "-2")
    XCTAssertFalse(PathIdentity.same(next.path, fixture.copy.path))
  }
}

/// Real git, except: commands matching `hangs` never finish (until cancelled); `worktree remove` can
/// be slowed down (not cancellable), made to fail after running `failingRemove`, preceded by
/// `beforeRemove`, or followed (when it succeeds) by `afterRemove`.
private struct ScriptedRunner: GitCommandRunning {
  let real: GitCommandRunner
  var hangs: @Sendable ([String]) -> Bool = { _ in false }
  var delaysRemove: Duration?
  var failingRemove: (@Sendable () -> Void)?
  var beforeUnlock: (@Sendable () -> Void)?
  var beforeRemove: (@Sendable () -> Void)?
  var afterRemove: (@Sendable () -> Void)?

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    let isRemove = arguments.starts(with: ["worktree", "remove"])
    if isRemove {
      beforeRemove?()
      if let failingRemove {
        failingRemove()
        throw GitProcessFailure(arguments: arguments, exitStatus: 255, standardError: "refused")
      }
      if let delaysRemove {
        // Not cancellable, like a real git that is mid-delete.
        let until = ContinuousClock.now + delaysRemove
        while ContinuousClock.now < until { usleep(10_000) }
      }
    }
    let result = try await real.run(arguments, in: directory, standardInput: standardInput)
    if isRemove { afterRemove?() }
    return result
  }

  func runCancellable(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    if arguments.starts(with: ["worktree", "unlock"]) { beforeUnlock?() }
    if hangs(arguments) {
      try await Task.sleep(for: .seconds(3600))
      throw CancellationError()
    }
    if arguments.starts(with: ["worktree", "remove"]) { return try await run(arguments, in: directory) }
    return try await real.runCancellable(arguments, in: directory)
  }
}
