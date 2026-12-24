import CommandOSShell
import Darwin
import Foundation
import PlaybookCore
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// A stand-in for an audit CLI a crashed CommandOS left running: a process that leads its own group
/// (as `BoundedProcess` spawns one) with a child in that group. With `leaderExits`, the leader exits
/// when told and the child lives on in the group.
final class OrphanedAudit {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  let leader: ProcessStartIdentity
  let child: Int32

  /// `folder`: where the leader and its child run (the copy, for an audit; anywhere for a stranger).
  init(in folder: URL? = nil) throws {
    let script = #"""
      $| = 1; setpgrp(0, 0);
      my $child = fork(); if ($child == 0) { exec "/bin/sleep", "30"; }
      print "$child\n"; <STDIN>; exit 0;
      """#
    process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    process.arguments = ["-e", script]
    if let folder { process.currentDirectoryURL = folder }
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let pid = process.processIdentifier
    let line = String(decoding: output.fileHandleForReading.readLine(), as: UTF8.self)
    // Never 0: `kill(0, …)` in `cleanUp` would signal the test runner's own group.
    child = Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    guard child > 0, let leader = ProcessStartIdentity.read(pid: pid) else {
      // No `cleanUp` runs for a stand-in that failed to start: what it started ends here.
      killpg(pid, SIGKILL)
      kill(pid, SIGKILL)
      throw NSError(domain: "OrphanedAudit", code: 1, userInfo: [NSLocalizedDescriptionKey: "did not start: \(line)"])
    }
    self.leader = leader
    XCTAssertEqual(leader.processGroupID, leader.pid, "the stand-in must lead its own group")
  }

  /// The leader exits; the child stays in the group.
  func leaderExits() {
    try? input.fileHandleForWriting.close()
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning, Date() < deadline { usleep(10_000) }
  }

  /// Whatever is left is killed, and waited for (bounded): test cleanup.
  func cleanUp() {
    killpg(leader.pid, SIGKILL)
    kill(child, SIGKILL)
    try? input.fileHandleForWriting.close()
    XCTAssertTrue(PB2bScratch.waitUntilGone(child), "the stand-in's child outlived its cleanup")
  }
}

extension FileHandle {
  /// Bytes up to the first newline (bounded by the caller's process printing one).
  func readLine() -> Data {
    var data = Data()
    while true {
      let byte = readData(ofLength: 1)
      guard let first = byte.first, first != 0x0A else { return data }
      data.append(first)
    }
  }
}

/// Copy handling that logs, and notes whether the audit was still alive when its copy was unlocked.
final class FakeCopies: PlaybookCopyHandling, @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [String] = []
  var watched: Int32?
  var afterRun: CopySnapshot?
  var failsRollback = false
  /// What `git worktree list` says about the copy.
  var listed = true
  /// `git worktree list` can't be trusted: `isListed` throws.
  var listingFails = false
  private(set) var wasAliveAtUnlock = false

  var log: [String] { lock.withLock { entries } }

  func isListed(_ copy: CreatedWorktree) async throws -> Bool {
    lock.withLock { entries.append("isListed") }
    if listingFails { throw WorktreeError.rollbackFailed(path: copy.path) }
    return listed
  }


  func deleteLeftoverBranch(_ copy: CreatedWorktree) async throws {
    lock.withLock { entries.append("deleteLeftoverBranch") }
  }

  func unlock(_ copy: CreatedWorktree, owner: UUID) async throws {
    lock.withLock { entries.append("unlock") }
    if let watched, PB2bScratch.isRunning(watched) { lock.withLock { wasAliveAtUnlock = true } }
  }

  func rollBack(_ copy: CreatedWorktree) async throws {
    lock.withLock { entries.append("rollBack") }
    if failsRollback { throw WorktreeError.rollbackFailed(path: copy.path) }
  }

  func inspect(_ copy: CreatedWorktree) async throws -> CopySnapshot {
    lock.withLock { entries.append("inspect") }
    return afterRun ?? FakeRunSteps.clean
  }
}

/// PB2b issue 6 (plan §3.3, A5, A7, C2): the launch sweep.
final class LaunchSweepTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var folder: PlaybookDataFolder!
  private var audits: [OrphanedAudit] = []
  private var other: OtherCommandOS?
  private let key = FakeRunSteps.key
  private let runID = "2026-09-30-120000-ab12"
  /// The run's copy: a real folder, so a process can run inside it.
  private var copy: CreatedWorktree!
  private var sockets: URL!

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
    let path = PathIdentity.canonical(scratch.url("repo.worktrees/playbook-security").path)
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    copy = CreatedWorktree(
      path: path, branch: FakeRunSteps.copy.branch, baseCommit: FakeRunSteps.copy.baseCommit, baseBranch: "main",
      launchDirectory: path, repositoryToplevel: PathIdentity.canonical(scratch.url("repo").path))
    // Short: a socket path must fit in 104 bytes.
    sockets = URL(fileURLWithPath: "/private/tmp/pb2b-s-\(UUID().uuidString.prefix(6).lowercased())")
    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    audits.forEach { $0.cleanUp() }
    other?.quit()
    if let sockets { try? FileManager.default.removeItem(at: sockets) }
    scratch?.remove()
  }

  /// A unix socket file named for `pid` in the test's socket folder, as `claude -p` leaves one.
  private func leaveSocket(for pid: Int32) throws -> String {
    let path = sockets.appendingPathComponent("\(pid).sock").path
    let made = PB2bScratch.status(
      "/usr/bin/perl -MIO::Socket::UNIX -e 'IO::Socket::UNIX->new(Type => SOCK_STREAM(), Local => $ARGV[0], Listen => 1) or exit 1' '\(path)'",
      in: sockets)
    XCTAssertEqual(made, 0)
    return path
  }

  /// Writes what a crashed CommandOS leaves: run.json in flight (process, copy in use, baseline) and
  /// state.json marking the run.
  private func leaveRunInFlight(
    process: ProcessStartIdentity?, stopRequest: PlaybookStopReason? = nil, mode: PlaybookMode = .on,
    change: (inout PlaybookRunRecord) -> Void = { _ in }
  ) throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    defer { lock.release() }
    let runs = PlaybookRunStore(folder: folder)
    try folder.makeFolders(upTo: try runs.runFolder(for: key, runID: runID))
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: key.repository, trigger: .scheduled,
      slot: Date(timeIntervalSince1970: 1_000), startedAt: Date(timeIntervalSince1970: 1_000))
      .withCopy(PlaybookRunCopy(ownerID: UUID(), worktree: copy, status: .inUse, baseline: FakeRunSteps.clean))
    record.process = process
    record.stopRequest = stopRequest
    change(&record)
    try runs.save(record, holding: lock)
    try PlaybookStateStore(folder: folder).update(holding: lock) { states in
      states.setting(PlaybookRecord(mode: mode, watermark: Date(timeIntervalSince1970: 1_000), runningRunID: self.runID), for: self.key)
    }
  }

  private func savedRun() throws -> PlaybookRunRecord? {
    try PlaybookRunStore(folder: folder).record(for: key, runID: runID)
  }

  private func sweep(_ copies: FakeCopies) async throws -> LaunchSweep.Outcome {
    try await LaunchSweep.runIfScheduler(
      folder: folder, copies: copies, now: { Date(timeIntervalSince1970: 9_000) }, socketDirectory: sockets.path)
  }

  /// ⟲ C2: a second CommandOS that cannot get the lock kills nothing and changes nothing — the first
  /// one's live audit survives.
  func testWithoutTheLockTheSweepKillsNothing() async throws {
    let audit = try OrphanedAudit()
    audits.append(audit)
    try leaveRunInFlight(process: audit.leader)
    let holder = try OtherCommandOS(lockFile: folder.lockFile)
    other = holder
    XCTAssertEqual(holder.answer(), "locked")
    let copies = FakeCopies()

    guard case .schedulerElsewhere = try await sweep(copies) else { return XCTFail("swept without the lock") }

    XCTAssertTrue(PB2bScratch.isRunning(audit.leader.pid))
    XCTAssertTrue(PB2bScratch.isRunning(audit.child))
    XCTAssertEqual(copies.log, [])
    XCTAssertEqual(try savedRun()?.isRunning, true)
    XCTAssertNotNil(PlaybookStateStore(folder: folder).read().states?.record(for: key)?.runningRunID)
  }

  /// ⟲ A5: under the lock, a live group whose leader still has the recorded start time is SIGKILLed
  /// BEFORE its copy is unlocked; the run becomes `interrupted`, the state stops marking it, and the
  /// clean copy is removed.
  func testUnderTheLockALiveGroupIsKilledBeforeUnlockAndTheRunIsInterrupted() async throws {
    let audit = try OrphanedAudit()
    audits.append(audit)
    try leaveRunInFlight(process: audit.leader)
    let copies = FakeCopies()
    copies.watched = audit.child

    guard case .swept(let lock, let result) = try await sweep(copies) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertTrue(PB2bScratch.waitUntilGone(audit.child))
    XCTAssertFalse(copies.wasAliveAtUnlock)
    XCTAssertEqual(copies.log, ["unlock", "inspect", "rollBack"])
    XCTAssertEqual(result.killedProcesses, [audit.leader.pid])
    let saved = try XCTUnwrap(try savedRun())
    XCTAssertEqual(saved.outcome, PlaybookRunOutcome(.interrupted))
    XCTAssertEqual(saved.copy?.status, .removed)
    XCTAssertTrue(saved.isUnread)
    let state = try XCTUnwrap(PlaybookStateStore(folder: folder).read().states?.record(for: key))
    XCTAssertNil(state.runningRunID)
    XCTAssertEqual(state.failuresInARow, 1, "interrupted counts toward the self-pause (A9)")
  }

  /// ⟲ The leader is dead but its group lives on: the group is still the run's, and it is killed.
  func testALiveGroupWhoseLeaderDiedIsKilled() async throws {
    let audit = try OrphanedAudit(in: URL(fileURLWithPath: copy.path))
    audits.append(audit)
    audit.leaderExits()
    XCTAssertTrue(PB2bScratch.waitUntilGone(audit.leader.pid))
    XCTAssertTrue(PB2bScratch.isRunning(audit.child))
    try leaveRunInFlight(process: audit.leader)

    guard case .swept(let lock, _) = try await sweep(FakeCopies()) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertTrue(PB2bScratch.waitUntilGone(audit.child), "the orphaned group member must be killed")
  }

  /// ⟲ A pid now naming another process (another start time) is left alone; the run still ends.
  func testAReusedPidWithAnotherStartTimeIsLeftAlone() async throws {
    let audit = try OrphanedAudit()
    audits.append(audit)
    let stranger = ProcessStartIdentity(
      pid: audit.leader.pid, processGroupID: audit.leader.processGroupID,
      startMicroseconds: audit.leader.startMicroseconds - 1)
    try leaveRunInFlight(process: stranger)

    guard case .swept(let lock, let result) = try await sweep(FakeCopies()) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertTrue(PB2bScratch.isRunning(audit.leader.pid))
    XCTAssertTrue(PB2bScratch.isRunning(audit.child))
    XCTAssertEqual(result.killedProcesses, [])
    XCTAssertEqual(try savedRun()?.outcome, PlaybookRunOutcome(.interrupted))
  }

  /// A stop already on record (quit) ends the run `stopped`, not `interrupted`.
  func testAStopOnRecordEndsTheRunStopped() async throws {
    try leaveRunInFlight(process: nil, stopRequest: .quit)
    guard case .swept(let lock, _) = try await sweep(FakeCopies()) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertEqual(try savedRun()?.outcome, PlaybookRunOutcome(.stopped))
    XCTAssertEqual(PlaybookStateStore(folder: folder).read().states?.record(for: key)?.failuresInARow, 0)
  }

  /// A copy that changed since its baseline is kept as a breach and pauses its playbook.
  func testAChangedCopyIsKeptAsABreach() async throws {
    try leaveRunInFlight(process: nil)
    let copies = FakeCopies()
    copies.afterRun = CopySnapshot(
      head: FakeRunSteps.copy.baseCommit, headBranch: FakeRunSteps.copy.branch,
      branchTip: FakeRunSteps.copy.baseCommit, changes: ["? x"], tagsDigest: "tags")
    guard case .swept(let lock, let result) = try await sweep(copies) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertFalse(copies.log.contains("rollBack"))
    let saved = try XCTUnwrap(try savedRun())
    XCTAssertEqual(saved.outcome, PlaybookRunOutcome(.interrupted, isFenceBreach: true))
    XCTAssertEqual(saved.copy?.keptReason?.hasPrefix("Fence breach"), true)
    XCTAssertTrue(saved.pausedItself)
    XCTAssertEqual(result.endedRuns.first?.pausedItself, true)
    XCTAssertEqual(PlaybookStateStore(folder: folder).read().states?.record(for: key)?.mode, .paused(.fenceBreach))
  }

  /// A crash between run.json's outcome and state.json: the sweep applies the recorded outcome.
  func testAFinishedRecordStillMarkedRunningGetsItsRecordedOutcome() async throws {
    try leaveRunInFlight(process: nil)
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    let finished = try XCTUnwrap(try savedRun()).withCopyStatus(.removed)
      .finished(PlaybookRunOutcome(.timedOut), at: Date(timeIntervalSince1970: 2_000), pausedItself: false)
    try PlaybookRunStore(folder: folder).save(finished, holding: lock)
    lock.release()
    let copies = FakeCopies()

    guard case .swept(let swept, let result) = try await sweep(copies) else { return XCTFail("did not sweep") }
    defer { swept.release() }

    XCTAssertEqual(result.endedRuns, [])
    XCTAssertEqual(copies.log, [])
    let state = try XCTUnwrap(PlaybookStateStore(folder: folder).read().states?.record(for: key))
    XCTAssertNil(state.runningRunID)
    XCTAssertEqual(state.failuresInARow, 1)
  }

  // MARK: Review fixes (MED-1, MED-2, L2, L3)

  /// ⟲ MED-1: the recorded leader is gone and its group id now holds a STRANGER's job (started an
  /// hour after the audit, working elsewhere — `git log | less` on the reused pid). Nothing in it is
  /// proven the audit's, so nothing is killed, and the reason is noted.
  func testAStrangerGroupOnTheRecordedGroupIdIsLeftAlone() async throws {
    let stranger = try OrphanedAudit(in: scratch.url("elsewhere-\(UUID().uuidString.prefix(4))").creatingFolder())
    audits.append(stranger)
    stranger.leaderExits()
    XCTAssertTrue(PB2bScratch.waitUntilGone(stranger.leader.pid))
    let anHourEarlier = ProcessStartIdentity(
      pid: stranger.leader.pid, processGroupID: stranger.leader.processGroupID,
      startMicroseconds: stranger.leader.startMicroseconds - 3_600_000_000)
    try leaveRunInFlight(process: anHourEarlier)

    guard case .swept(let lock, let result) = try await sweep(FakeCopies()) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertTrue(PB2bScratch.isRunning(stranger.child), "a stranger's process was killed")
    XCTAssertEqual(result.killedProcesses, [])
    XCTAssertTrue(result.notes.contains { $0.contains("left alone") }, "\(result.notes)")
    XCTAssertEqual(try savedRun()?.outcome, PlaybookRunOutcome(.interrupted))
  }

  /// ⟲ MED-2: a crash after step 11 removed the copy but before run.json said so. Its folder is gone
  /// and git no longer lists it: removed — not "could not be checked", not a breach, no pause.
  func testACopyAlreadyRemovedIsNotABreach() async throws {
    try leaveRunInFlight(process: nil)
    try FileManager.default.removeItem(atPath: copy.path)
    let copies = FakeCopies()
    copies.listed = false

    guard case .swept(let lock, _) = try await sweep(copies) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    let saved = try XCTUnwrap(try savedRun())
    XCTAssertEqual(saved.outcome, PlaybookRunOutcome(.interrupted))
    XCTAssertEqual(saved.copy?.status, .removed)
    XCTAssertFalse(copies.log.contains("inspect"))
    XCTAssertEqual(PlaybookStateStore(folder: folder).read().states?.record(for: key)?.mode, .on)
  }

  /// A folder that is gone while git still lists it was not removed by git: still checked (and kept).
  func testAMissingFolderGitStillListsIsStillChecked() async throws {
    try leaveRunInFlight(process: nil)
    try FileManager.default.removeItem(atPath: copy.path)
    let copies = FakeCopies()

    guard case .swept(let lock, _) = try await sweep(copies) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertTrue(copies.log.contains("inspect"))
    XCTAssertFalse(copies.log.contains("deleteLeftoverBranch"))
  }

  /// ⟲ MED-2: a crash after the ledger was saved with this run's findings (the digest the run
  /// recorded matches the file): the run ends `completed`, as its findings already are.
  func testACrashAfterTheLedgerWasSavedEndsCompleted() async throws {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [
      LedgerFinding(id: "F-1", status: .open, severity: .low, title: "T", location: "README.md:1", detail: "D",
        firstSeenRun: runID, lastSeenRun: runID),
    ])
    let counts = FindingsCounts(new: 1, reopened: 0, stillOpen: 0, resolved: 0, notRechecked: 0, notSent: 0)
    try leaveRunInFlight(process: nil) { record in
      record.pendingOutcome = PlaybookRunOutcome(.completed(counts))
      record.pendingLedgerDigest = try? PlaybookRunStore.ledgerDigest(ledger)
      record = record.withCopyStatus(.removed)
    }
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    try PlaybookRunStore(folder: folder).saveLedger(ledger, for: key, holding: lock)
    lock.release()

    guard case .swept(let swept, _) = try await sweep(FakeCopies()) else { return XCTFail("did not sweep") }
    defer { swept.release() }

    XCTAssertEqual(try savedRun()?.outcome, PlaybookRunOutcome(.completed(counts)))
    XCTAssertEqual(PlaybookStateStore(folder: folder).read().states?.record(for: key)?.failuresInARow, 0)
  }

  /// A crash before the ledger was saved (digest differs): `interrupted`, ledger as it was.
  func testACrashBeforeTheLedgerWasSavedEndsInterrupted() async throws {
    let counts = FindingsCounts(new: 1, reopened: 0, stillOpen: 0, resolved: 0, notRechecked: 0, notSent: 0)
    try leaveRunInFlight(process: nil) { record in
      record.pendingOutcome = PlaybookRunOutcome(.completed(counts))
      record.pendingLedgerDigest = "not-the-ledger-on-disk"
      record = record.withCopyStatus(.removed)
    }
    guard case .swept(let lock, _) = try await sweep(FakeCopies()) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertEqual(try savedRun()?.outcome, PlaybookRunOutcome(.interrupted))
  }

  /// ⟲ L3: the swept audit's `<pid>.sock` goes once nothing runs under that pid.
  func testTheSweptAuditsSocketIsRemoved() async throws {
    let audit = try OrphanedAudit(in: URL(fileURLWithPath: copy.path))
    audits.append(audit)
    try leaveRunInFlight(process: audit.leader)
    let ours = try leaveSocket(for: audit.leader.pid)

    guard case .swept(let lock, _) = try await sweep(FakeCopies()) else { return XCTFail("did not sweep") }
    defer { lock.release() }

    XCTAssertFalse(FileManager.default.fileExists(atPath: ours), "the swept audit's socket is still there")
  }

  /// ⟲ L3: a socket whose pid still runs — the same process, or a stranger that reused the pid — stays.
  func testASocketWhosePidStillRunsStays() throws {
    let me = try XCTUnwrap(ProcessStartIdentity.read(pid: getpid()))
    let socket = try leaveSocket(for: me.pid)
    let reused = ProcessStartIdentity(pid: me.pid, processGroupID: me.processGroupID, startMicroseconds: me.startMicroseconds - 1)

    XCTAssertFalse(RunProcessReaper.removeStaleSocket(of: me, directory: sockets.path))
    XCTAssertFalse(RunProcessReaper.removeStaleSocket(of: reused, directory: sockets.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: socket))
  }
}

extension URL {
  /// Makes the folder (test helper) and returns it.
  func creatingFolder() throws -> URL {
    try FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
    return self
  }
}
