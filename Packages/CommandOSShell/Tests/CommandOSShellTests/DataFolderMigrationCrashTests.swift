import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// Faults and crashes at each step of the move (R1 #4): the record, before, at and after the rename, and at
/// the link. After each, the folder the launch resolves holds every byte (a tree hash before and after). The
/// record goes into the old folder before the rename, so the rename carries it (review-r1 L3).
/// A crash stops every later step from reaching the disk; the next launch is a fresh migration on the real
/// file system.
final class DataFolderMigrationCrashTests: XCTestCase {
  private var support: FakeApplicationSupport!
  private var before: TreeHash!

  override func setUpWithError() throws {
    support = try FakeApplicationSupport()
    try DataFolderFixture.make(at: support.old, marker: "old")
    before = try TreeHash(support.old)
  }

  override func tearDown() {
    support.remove()
  }

  private func run(_ fileSystem: FaultyDataFolderFileSystem) -> DataFolderOutcome {
    support.migration(fileSystem: fileSystem).run()
  }

  /// The next launch, after a crash.
  private func nextLaunch() -> DataFolderOutcome {
    support.migration().run()
  }

  private func assertHoldsEveryByte(_ folder: URL, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(
      try TreeHash(folder, excluding: [DataFolderMigrationRecord.folderName]), before, folder.path, file: file,
      line: line)
  }

  // MARK: - Before the rename

  /// ⟲ A look that fails moves nothing: the old folder, every byte.
  func testALookThatFailsMovesNothing() {
    let outcome = run(FaultyDataFolderFileSystem(failing: [.entry: EACCES]))

    XCTAssertEqual(outcome, DataFolderOutcome(row: .failed(.couldNotInspect(.old, code: EACCES)), folder: support.old))
    assertHoldsEveryByte(outcome.folder)
    XCTAssertEqual(support.entry(support.new), .absent)
  }

  /// ⟲ A lock check that fails defers: the old folder, every byte.
  func testALockCheckThatFailsDefers() {
    let outcome = run(FaultyDataFolderFileSystem(failing: [.tryLock: EACCES]))

    XCTAssertEqual(outcome, DataFolderOutcome(row: .deferred(.lockCheckFailed(code: EACCES)), folder: support.old))
    assertHoldsEveryByte(outcome.folder)
  }

  /// ⟲ A crash just before the rename leaves the old folder whole; the next launch moves it. The record the
  /// crash left in the old folder names the new one, so it is never read there.
  func testACrashBeforeTheRenameIsFinishedByTheNextLaunch() throws {
    let fileSystem = FaultyDataFolderFileSystem(crash: .before(.rename))
    _ = run(fileSystem)
    XCTAssertTrue(fileSystem.crashed)
    assertHoldsEveryByte(support.old)
    XCTAssertEqual(support.entry(DataFolderMigrationRecord.url(inDataFolder: support.old)), .other)
    XCTAssertNil(try DataFolderMigrationRecord.read(inDataFolder: support.old))

    let next = nextLaunch()

    XCTAssertEqual(next.row, .migrate)
    assertHoldsEveryByte(next.folder)
    XCTAssertEqual(support.entry(support.old), .link(target: "corc-the-cyborg"))
    XCTAssertEqual(try DataFolderMigrationRecord.read(inDataFolder: support.new)?.themeSwitched, false)
  }

  /// ⟲ The same crash, then a launch that defers: it stays on the old folder and finds no record of a move
  /// there, so the theme switch cannot run on data that never moved.
  func testACrashBeforeTheRenameThenADeferralFindsNoRecord() throws {
    _ = run(FaultyDataFolderFileSystem(crash: .before(.rename)))

    let next = support.migration(otherAppRunning: true).run()

    XCTAssertEqual(next, DataFolderOutcome(row: .deferred(.otherAppRunning), folder: support.old))
    XCTAssertNil(try DataFolderMigrationRecord.read(inDataFolder: next.folder))
  }

  // MARK: - At the rename

  /// ⟲ A rename that fails (another volume, no permission) changes nothing; the old folder is used. The
  /// record written into it is taken back out: the old folder is byte for byte as it was, `migration/` too.
  func testARenameThatFailsKeepsTheOldFolder() throws {
    for code in [EXDEV, EPERM, EEXIST] {
      let outcome = run(FaultyDataFolderFileSystem(failing: [.rename: code]))

      XCTAssertEqual(outcome, DataFolderOutcome(row: .failed(.renameFailed(code: code)), folder: support.old), "\(code)")
      XCTAssertEqual(try TreeHash(support.old), before, "\(code): the old folder kept a record")
      XCTAssertEqual(support.entry(support.new), .absent)
    }
  }

  /// ⟲ An older record in the old folder (a move, then a go-back) comes back byte for byte when the rename fails.
  func testARenameThatFailsPutsAnOlderRecordBack() throws {
    let older = DataFolderMigrationRecord(
      from: support.old.path, to: support.new.path, time: fixedTime.addingTimeInterval(-86_400), appCommit: "older",
      themeSwitched: true)
    try older.write(inDataFolder: support.old)
    let withOlder = try TreeHash(support.old)

    let outcome = run(FaultyDataFolderFileSystem(failing: [.rename: EXDEV]))

    XCTAssertEqual(outcome.row, .failed(.renameFailed(code: EXDEV)))
    XCTAssertEqual(try TreeHash(support.old), withOlder)
  }

  /// ⟲ (review-r1 LOW-2) A record write that fails AFTER the file is in place (its flush) still counts as
  /// placed: a failed rename takes it back, and an older record comes back too.
  func testARecordWhoseFlushFailsIsStillTakenBack() throws {
    let outcome = run(FaultyDataFolderFileSystem(failing: [.rename: EXDEV], failingAfter: [.writeFile: EIO]))

    XCTAssertEqual(
      outcome,
      DataFolderOutcome(row: .failed(.renameFailed(code: EXDEV)), folder: support.old, warnings: [.flushFailed(code: EIO)]))
    XCTAssertEqual(try TreeHash(support.old), before, "the record stayed in the old folder")

    let older = DataFolderMigrationRecord(
      from: support.old.path, to: support.new.path, time: fixedTime.addingTimeInterval(-86_400), appCommit: "older",
      themeSwitched: true)
    try older.write(inDataFolder: support.old)
    let withOlder = try TreeHash(support.old)
    _ = run(FaultyDataFolderFileSystem(failing: [.rename: EXDEV], failingAfter: [.writeFile: EIO]))
    XCTAssertEqual(try TreeHash(support.old), withOlder, "the older record did not come back")
  }

  /// The same flush failure on a move that succeeds: a warning, and the record moved with the data.
  func testARecordWhoseFlushFailsStillMoves() throws {
    let outcome = run(FaultyDataFolderFileSystem(failingAfter: [.writeFile: EIO]))

    XCTAssertEqual(
      outcome, DataFolderOutcome(row: .migrate, folder: support.new, madeLink: true, warnings: [.flushFailed(code: EIO)]))
    XCTAssertEqual(try DataFolderMigrationRecord.read(inDataFolder: support.new)?.themeSwitched, false)
  }

  /// ⟲ A record that can't be taken back is a warning; it names the new folder, so it is never read in the old.
  func testARecordThatCannotBeTakenBackIsAWarning() throws {
    let outcome = run(FaultyDataFolderFileSystem(failing: [.rename: EXDEV, .removeFile: EACCES]))

    XCTAssertEqual(
      outcome,
      DataFolderOutcome(
        row: .failed(.renameFailed(code: EXDEV)), folder: support.old, warnings: [.recordCleanupFailed(code: EACCES)]))
    assertHoldsEveryByte(outcome.folder)
    XCTAssertNil(try DataFolderMigrationRecord.read(inDataFolder: outcome.folder))
  }

  /// ⟲ A crash right after the rename (no link or flush yet): the record moved with the data, and the next
  /// launch finds the new folder alone and makes the link.
  func testACrashAfterTheRenameIsFinishedByTheNextLaunch() throws {
    let fileSystem = FaultyDataFolderFileSystem(crash: .after(.rename))
    _ = run(fileSystem)
    XCTAssertTrue(fileSystem.crashed)
    XCTAssertEqual(support.entry(support.old), .absent)

    let next = nextLaunch()

    XCTAssertEqual(next, DataFolderOutcome(row: .alreadyMoved, folder: support.new, madeLink: true))
    assertHoldsEveryByte(next.folder)
    XCTAssertEqual(support.entry(support.old), .link(target: "corc-the-cyborg"))
    let record = try XCTUnwrap(try DataFolderMigrationRecord.read(inDataFolder: support.new), "the record did not move")
    XCTAssertFalse(record.themeSwitched)
  }

  // MARK: - After the rename

  /// ⟲ The one parent flush failing is a warning: the folder moved, every byte is in it.
  func testAFlushThatFailsIsAWarning() {
    let outcome = run(FaultyDataFolderFileSystem(failing: [.flush: EIO]))

    XCTAssertEqual(outcome.row, .migrate)
    XCTAssertEqual(outcome.folder, support.new)
    XCTAssertEqual(outcome.warnings, [.flushFailed(code: EIO)])
    assertHoldsEveryByte(outcome.folder)
  }

  // MARK: - At the link

  /// ⟲ A link that fails is a warning: the data is already safe in the new folder, and the next launch
  /// makes the link.
  func testALinkThatFailsIsAWarningAndTheNextLaunchMakesIt() {
    let outcome = run(FaultyDataFolderFileSystem(failing: [.link: EACCES]))

    XCTAssertEqual(
      outcome, DataFolderOutcome(row: .migrate, folder: support.new, warnings: [.linkFailed(code: EACCES)]))
    assertHoldsEveryByte(outcome.folder)
    XCTAssertEqual(support.entry(support.old), .absent)

    let next = nextLaunch()

    XCTAssertEqual(next, DataFolderOutcome(row: .alreadyMoved, folder: support.new, madeLink: true))
    assertHoldsEveryByte(next.folder)
  }

  /// ⟲ A crash at the link: the next launch makes it.
  func testACrashAtTheLinkIsFinishedByTheNextLaunch() {
    _ = run(FaultyDataFolderFileSystem(crash: .before(.link)))

    let next = nextLaunch()

    XCTAssertEqual(next, DataFolderOutcome(row: .alreadyMoved, folder: support.new, madeLink: true))
    assertHoldsEveryByte(next.folder)
    XCTAssertEqual(support.entry(support.old), .link(target: "corc-the-cyborg"))
  }

  /// ⟲ A crash after the link, before the flush: the next launch needs nothing, and the record is there.
  func testACrashAfterTheLinkKeepsTheRecord() throws {
    _ = run(FaultyDataFolderFileSystem(crash: .after(.link)))

    let next = nextLaunch()

    XCTAssertEqual(next, DataFolderOutcome(row: .alreadyMoved, folder: support.new))
    assertHoldsEveryByte(next.folder)
    XCTAssertEqual(try DataFolderMigrationRecord.read(inDataFolder: support.new)?.themeSwitched, false)
  }

  // MARK: - At the record

  /// ⟲ A record that can't be written is a warning: the folder still moves, the link is made, and no record
  /// or empty `migration/` is left anywhere.
  func testARecordThatFailsIsAWarning() throws {
    let outcome = run(FaultyDataFolderFileSystem(failing: [.writeFile: ENOSPC]))

    XCTAssertEqual(
      outcome,
      DataFolderOutcome(row: .migrate, folder: support.new, madeLink: true, warnings: [.recordFailed(code: ENOSPC)]))
    XCTAssertEqual(try TreeHash(outcome.folder), before)
    XCTAssertNil(try DataFolderMigrationRecord.read(inDataFolder: support.new))
  }
}
