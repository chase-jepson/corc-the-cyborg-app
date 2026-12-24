import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// The two signals of another instance (R1 #3, LOW-4, LOW-10): the old folder's `run/agent.lock` held by
/// another process — a spawned holder here, as a running app holds it — and another running app with this
/// bundle id. Either one defers the move, and the try never waits. Every wait has a deadline.
final class DataFolderMigrationLockTests: XCTestCase {
  /// A try-lock returns in milliseconds; this is far beyond it, and far below the holder's 60 s life.
  private static let neverWaitsLimit: TimeInterval = 10
  private var support: FakeApplicationSupport!
  private var holder: LockHolder?

  override func setUpWithError() throws {
    support = try FakeApplicationSupport()
    try DataFolderFixture.make(at: support.old, marker: "old")
  }

  override func tearDown() {
    holder?.stop()
    support.remove()
  }

  private var lockFile: URL { support.old.appendingPathComponent("run/agent.lock") }

  /// ⟲ The lock held by another process defers the move: the old folder is used, and nothing changes.
  func testALockHeldByAnotherProcessDefersTheMove() throws {
    try holdLockOrFail()
    let before = try TreeHash(support.old)

    let outcome = try XCTUnwrap(runBounded(support.migration(), within: Self.neverWaitsLimit), "the move waited")

    XCTAssertEqual(outcome, DataFolderOutcome(row: .deferred(.lockHeld), folder: support.old))
    XCTAssertEqual(try TreeHash(support.old), before)
    XCTAssertEqual(support.entry(support.new), .absent)
  }

  /// ⟲ (LOW-10) The try never waits for the holder: the call returns long before the holder lets go.
  func testTheLockCheckNeverWaits() throws {
    try holdLockOrFail()
    let started = Date()

    let outcome = runBounded(support.migration(), within: Self.neverWaitsLimit)

    XCTAssertNotNil(outcome, "the move waited for the lock")
    XCTAssertLessThan(Date().timeIntervalSince(started), Self.neverWaitsLimit)
    holder?.stop()
    // A mutant that waits gets the lock once the holder dies; let it finish before the folder goes.
    _ = runBounded(support.migration(), within: Self.neverWaitsLimit)
  }

  /// ⟲ (LOW-4) Another running app with this bundle id defers the move, though the lock is free.
  func testAnotherRunningAppDefersTheMove() throws {
    let before = try TreeHash(support.old)

    let outcome = support.migration(otherAppRunning: true).run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .deferred(.otherAppRunning), folder: support.old))
    XCTAssertEqual(try TreeHash(support.old), before)
    XCTAssertEqual(support.entry(support.new), .absent)
    XCTAssertTrue(canTakeLock(lockFile), "a deferred move kept the lock")
  }

  /// ⟲ A lock file that is a link is never followed: the check fails, and the move waits for a later launch.
  func testALockFileThatIsALinkDefersTheMove() throws {
    XCTAssertEqual(unlink(lockFile.path), 0)
    let decoy = support.base.appendingPathComponent("decoy.lock")
    try Data().write(to: decoy)
    XCTAssertEqual(symlink(decoy.path, lockFile.path), 0)
    let before = try TreeHash(support.old)

    let outcome = support.migration().run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .deferred(.lockCheckFailed(code: ELOOP)), folder: support.old))
    XCTAssertEqual(try TreeHash(support.old), before)
    XCTAssertEqual(support.entry(support.new), .absent)
  }

  /// No lock file at all: no app holds one, so the move runs (and makes no lock file).
  func testNoLockFileMeansNoHolder() throws {
    XCTAssertEqual(unlink(lockFile.path), 0)

    let outcome = support.migration().run()

    XCTAssertEqual(outcome.row, .migrate)
    XCTAssertEqual(support.entry(support.new.appendingPathComponent("run/agent.lock")), .absent)
  }

  /// ⟲ (review-r1 L4) A hold dropped without `release` frees the flock: a lost hold never keeps the bridge
  /// from its lock.
  func testADroppedHoldFreesTheLock() throws {
    do {
      guard case .taken(let hold) = LiveDataFolderFileSystem().tryLock(lockFile.path) else {
        return XCTFail("the lock was not taken — the test is void")
      }
      XCTAssertFalse(canTakeLock(lockFile), "the hold does not hold the lock — the test is void")
      withExtendedLifetime(hold) {}
    }

    XCTAssertTrue(canTakeLock(lockFile), "a dropped hold kept the lock")
  }

  /// The holder must really hold the lock, or the tests above prove nothing.
  func testTheHolderHoldsTheLock() throws {
    try holdLockOrFail()

    XCTAssertFalse(canTakeLock(lockFile))
    holder?.stop()
    XCTAssertTrue(canTakeLock(lockFile))
  }

  /// Starts the holder and waits, bounded, until it holds the lock.
  private func holdLockOrFail() throws {
    let holder = try LockHolder(holding: lockFile, readyMarker: support.base.appendingPathComponent("holder-ready"))
    self.holder = holder
    guard holder.waitUntilHolding() else {
      XCTFail("the lock holder never said it held the lock — the test is void")
      throw POSIXError(.ETIMEDOUT)
    }
  }
}
