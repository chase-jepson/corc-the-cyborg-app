import CommandOSShell
import Foundation
import PlaybookCore
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// The launch sweep with REAL git (review MED-2, L2): a copy the run already removed, and a branch a
/// crash left before `git worktree add`.
final class LaunchSweepGitTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var repo: URL!
  private var folder: PlaybookDataFolder!
  private let runID = "2026-09-30-120000-cd34"
  private let branch = "cos/playbook-security"

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    repo = try scratch.makeRepo()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
  }

  override func tearDownWithError() throws {
    scratch?.remove()
  }

  private var copies: GitPlaybookCopies {
    GitPlaybookCopies(launchEnvironment: ProcessLaunchEnvironment(base: PB2bScratch.environment))
  }

  private var key: PlaybookKey {
    PlaybookKey(repository: PathIdentity.canonical(repo.path), projectSubpath: "", id: "security")
  }

  private func head() throws -> String { try PB2bScratch.shell("git rev-parse HEAD", in: repo) }

  private func plannedCopy(base: String) -> CreatedWorktree {
    let path = PathIdentity.canonical(scratch.url("repo.worktrees/playbook-security").path)
    return CreatedWorktree(
      path: path, branch: branch, baseCommit: base, baseBranch: "main", launchDirectory: path,
      repositoryToplevel: PathIdentity.canonical(repo.path))
  }

  private func leaveRunInFlight(_ copy: PlaybookRunCopy) throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    defer { lock.release() }
    let runs = PlaybookRunStore(folder: folder)
    try folder.makeFolders(upTo: try runs.runFolder(for: key, runID: runID))
    let record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: repo.path, trigger: .runNow, slot: nil,
      startedAt: Date(timeIntervalSince1970: 1_000)
    ).withCopy(copy)
    try runs.save(record, holding: lock)
    try PlaybookStateStore(folder: folder).update(holding: lock) { states in
      states.setting(PlaybookRecord(mode: .on, watermark: Date(timeIntervalSince1970: 1_000), runningRunID: self.runID), for: self.key)
    }
  }

  private func sweptRecord() async throws -> PlaybookRunRecord {
    guard case .swept(let lock, _) = try await LaunchSweep.runIfScheduler(folder: folder, copies: copies) else {
      XCTFail("did not sweep")
      throw NSError(domain: "sweep", code: 1)
    }
    defer { lock.release() }
    return try XCTUnwrap(try PlaybookRunStore(folder: folder).record(for: key, runID: runID))
  }

  private func branchTip() -> String? {
    try? PB2bScratch.shell("git rev-parse --verify --quiet refs/heads/\(branch)", in: repo)
  }

  /// ⟲ MED-2: the run removed its copy, then crashed before run.json said so. Git no longer lists it:
  /// removed — not "could not be checked", not a breach, the playbook not paused.
  func testACopyTheRunAlreadyRemovedIsNotABreach() async throws {
    let made = try await copies.create(
      playbookID: "security", project: repo, date: Date(), reserved: [], beforeCreating: { _ in })
    let baseline = try await copies.inspect(made)
    try await copies.rollBack(made)
    try leaveRunInFlight(PlaybookRunCopy(ownerID: UUID(), worktree: made, status: .inUse, baseline: baseline))

    let record = try await sweptRecord()

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.interrupted))
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertEqual(PlaybookStateStore(folder: folder).read().states?.record(for: key)?.mode, .on)
  }

  // MARK: Kept copies that are gone (review L7 repair, HIGH-1)

  /// A finished run that kept its copy, made with real git at `<root>/<name>`.
  private func keptCopy(root: String, name: String = "playbook-security", lock: SchedulerLockHandle) throws
    -> (CreatedWorktree, String)
  {
    let path = PathIdentity.canonical(root + "/" + name)
    let copy = CreatedWorktree(
      path: path, branch: "cos/" + name, baseCommit: try head(), baseBranch: "main", launchDirectory: path,
      repositoryToplevel: PathIdentity.canonical(repo.path))
    try PB2bScratch.shell("git worktree add -q -b '\(copy.branch)' '\(copy.path)'", in: repo)
    let runs = PlaybookRunStore(folder: folder)
    let made = try runs.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 1_000), holding: lock)
    let record = PlaybookRunRecord(
      runID: made, playbook: key, projectFolder: repo.path, trigger: .runNow, slot: nil,
      startedAt: Date(timeIntervalSince1970: 1_000)
    ).withCopy(PlaybookRunCopy(ownerID: UUID(), worktree: copy, status: .kept(reason: "Copy kept: removal failed.")))
    try runs.save(
      record.finished(PlaybookRunOutcome(.timedOut), at: Date(timeIntervalSince1970: 2_000), pausedItself: false),
      holding: lock)
    return (copy, made)
  }

  private func keptStatus(_ runID: String) throws -> PlaybookCopyStatus? {
    try PlaybookRunStore(folder: folder).record(for: key, runID: runID)?.copy?.status
  }

  private func held() throws -> [String] {
    try PlaybookHeldCopies.read(from: PlaybookRunStore(folder: folder), state: PlaybookStateStore(folder: folder).read())
      .map(\.copy.worktree.path)
  }

  private func sweep(holding lock: SchedulerLockHandle) async {
    _ = await LaunchSweep.sweep(holding: lock, copies: copies, socketDirectory: scratch.url("cc-socks").path)
  }

  /// ⟲ HIGH-1: the copies folder is away at launch (moved, or its volume not mounted yet), so git lists
  /// the copy as prunable. It was never removed: its run stays kept, and once the folder is back the
  /// copy is still the playbook's, never a lost copy.
  func testAKeptCopyWhoseFolderIsAwayAtLaunchStaysKept() async throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    defer { lock.release() }
    let root = scratch.url("repo.worktrees").path
    let (copy, keptRun) = try keptCopy(root: root, lock: lock)
    try FileManager.default.moveItem(atPath: root, toPath: root + "-away")
    XCTAssertTrue(try PB2bScratch.shell("git worktree list --porcelain", in: repo).contains("prunable"))

    await sweep(holding: lock)
    try FileManager.default.moveItem(atPath: root + "-away", toPath: root)

    XCTAssertEqual(try keptStatus(keptRun), .kept(reason: "Copy kept: removal failed."), "a copy only away was marked removed")
    XCTAssertEqual(try held(), [copy.path], "back on disk, the kept copy has no owner")
  }

  /// ⟲ HIGH-1: `<repo>.worktrees` links to another volume (a folder here) that isn't mounted at launch
  /// (the folder renamed): the copy stays kept.
  func testAKeptCopyOnAVolumeNotMountedAtLaunchStaysKept() async throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    defer { lock.release() }
    let volume = scratch.url("Volumes/Big").path
    try FileManager.default.createDirectory(atPath: volume + "/worktrees", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: scratch.url("repo.worktrees").path, withDestinationPath: volume + "/worktrees")
    let (copy, keptRun) = try keptCopy(root: scratch.url("repo.worktrees").path, lock: lock)
    XCTAssertTrue(copy.path.hasPrefix(PathIdentity.canonical(volume)), copy.path)
    try FileManager.default.moveItem(atPath: volume, toPath: volume + "-unmounted")

    await sweep(holding: lock)
    try FileManager.default.moveItem(atPath: volume + "-unmounted", toPath: volume)

    XCTAssertEqual(try keptStatus(keptRun), .kept(reason: "Copy kept: removal failed."), "an unmounted copy was marked removed")
    XCTAssertEqual(try held(), [copy.path])
  }

  /// ⟲ A kept copy deleted by hand stays kept while git still lists it (prunable); once git no longer
  /// does (`git worktree prune`), the sweep marks it removed and leaves its branch. A kept copy whose
  /// folder is there stays kept.
  func testAKeptCopyDeletedByHandIsMarkedRemovedOnlyOnceGitNoLongerListsIt() async throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    defer { lock.release() }
    let root = scratch.url("repo.worktrees").path
    let (deleted, deletedRun) = try keptCopy(root: root, lock: lock)
    let (_, keptRun) = try keptCopy(root: root, name: "playbook-docs", lock: lock)
    try FileManager.default.removeItem(atPath: deleted.path)

    await sweep(holding: lock)
    XCTAssertEqual(try keptStatus(deletedRun), .kept(reason: "Copy kept: removal failed."), "marked removed while git lists it")

    try PB2bScratch.shell("git worktree prune", in: repo)
    await sweep(holding: lock)

    XCTAssertEqual(try keptStatus(deletedRun), .removedLater)
    XCTAssertEqual(try keptStatus(keptRun), .kept(reason: "Copy kept: removal failed."))
    XCTAssertEqual(try PB2bScratch.shell("git rev-parse --verify -q 'refs/heads/\(deleted.branch)'", in: repo), try head())
  }

  /// ⟲ L2: a crash after the branch was made but before `git worktree add`: the branch is deleted.
  func testAnUnmadeCopysLeftoverBranchIsDeleted() async throws {
    let base = try head()
    try PB2bScratch.shell("git update-ref refs/heads/\(branch) \(base) ''", in: repo)
    try leaveRunInFlight(PlaybookRunCopy(ownerID: UUID(), worktree: plannedCopy(base: base), status: .making))

    let record = try await sweptRecord()

    XCTAssertNil(branchTip(), "the leftover branch is still there")
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertEqual(record.outcome?.isFenceBreach, false)
  }

  /// A leftover branch that moved since (someone committed on it) is never deleted.
  func testALeftoverBranchThatMovedIsKept() async throws {
    let base = try head()
    try scratch.write("more\n", to: repo.appendingPathComponent("more.txt"))
    try PB2bScratch.shell("git add -A && git commit -q -m more && git update-ref refs/heads/\(branch) HEAD ''", in: repo)
    let moved = try head()
    try leaveRunInFlight(PlaybookRunCopy(ownerID: UUID(), worktree: plannedCopy(base: base), status: .making))

    _ = try await sweptRecord()

    XCTAssertEqual(branchTip(), moved)
  }
}
