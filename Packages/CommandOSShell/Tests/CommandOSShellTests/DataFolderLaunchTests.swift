import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// The App's launch path (RN2 #2, #3): `DataFolderLaunch.resolve` installs the outcome's folder in EVERY row
/// (review-r1 L5), and `switchThemeOnce` switches only from the record of a move into that folder, once. All on
/// fake Application Support folders under /private/tmp.
final class DataFolderLaunchTests: XCTestCase {
  private var support: FakeApplicationSupport!

  override func setUpWithError() throws {
    support = try FakeApplicationSupport()
  }

  override func tearDown() {
    support.remove()
  }

  private var migrating: DataFolderLaunchPlan {
    DataFolderLaunchPlan(kind: .migrating, in: support.root, switchesTheme: true)
  }

  // MARK: The install

  /// ⟲ (review-r1 L5) Each row installs the folder its outcome names: the slot reads that folder after the
  /// launch, whatever the row — the old one for a conflict, a deferral or a failure, the new one otherwise.
  func testEveryRowInstallsTheOutcomesFolder() throws {
    // (what to make, other app running, the row, the folder used)
    let cases: [(String, (FakeApplicationSupport) throws -> Void, Bool, DataFolderRow, Bool)] = [
      ("fresh", { _ in }, false, .freshInstall, true),
      ("migrate", { try DataFolderFixture.make(at: $0.old, marker: "old") }, false, .migrate, true),
      ("deferred", { try DataFolderFixture.make(at: $0.old, marker: "old") }, true, .deferred(.otherAppRunning), false),
      (
        "bothPresent",
        {
          try DataFolderFixture.make(at: $0.old, marker: "old")
          try DataFolderFixture.makeFolder($0.new)
        }, false, .conflict(.bothPresent), false
      ),
      ("alreadyMoved", { try DataFolderFixture.make(at: $0.new, marker: "new") }, false, .alreadyMoved, true),
    ]
    for (name, make, otherApp, row, usesNew) in cases {
      let support = try FakeApplicationSupport()
      defer { support.remove() }
      try make(support)
      let plan = DataFolderLaunchPlan(kind: .migrating, in: support.root, switchesTheme: true)
      let (outcome, slot) = support.launch(plan, otherAppRunning: otherApp)
      XCTAssertEqual(outcome.row, row, name)
      let expected = usesNew ? support.new : support.old
      XCTAssertEqual(outcome.folder, expected, name)
      XCTAssertEqual(slot.url, expected, "\(name): the folder this run uses is not the one installed")
      XCTAssertFalse(slot.isOverridden, name)
    }
  }

  /// ⟲ A Debug override run installs its folder as the override; nothing on disk is looked at or made.
  func testTheOverrideIsInstalledAsTheOverride() throws {
    let folder = support.base.appendingPathComponent("override", isDirectory: true)
    let plan = DataFolderLaunchPlan(kind: .debugOverride(folder), in: support.root, switchesTheme: false)
    let (outcome, slot) = support.launch(plan)
    XCTAssertEqual(outcome.row, .debugOverride)
    XCTAssertEqual(slot.url, folder)
    XCTAssertTrue(slot.isOverridden)
    XCTAssertEqual(support.entry(support.new), .absent)
    XCTAssertEqual(support.entry(folder), .absent)
  }

  /// ⟲ A Debug launch without the migration root never moves the folder (RN2 #7): the old folder stays, no
  /// link, no record, and it is the folder used.
  func testADebugLaunchWithoutTheRootNeverMoves() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let before = try TreeHash(support.old)
    let plan = DataFolderLaunchPlan(kind: .debugWithoutMigrationRoot, in: support.root, switchesTheme: false)
    let (outcome, slot) = support.launch(plan)
    XCTAssertEqual(outcome.row, .debugWithoutMigrationRoot)
    XCTAssertEqual(slot.url, support.old)
    XCTAssertEqual(support.entry(support.old), .folder)
    XCTAssertEqual(support.entry(support.new), .absent)
    XCTAssertEqual(try TreeHash(support.old), before)
  }

  // MARK: The theme switch

  /// ⟲ The launch that moved the folder switches the theme once and writes the record back; the next launch
  /// finds `themeSwitched: true` and changes nothing.
  func testTheMoveSwitchesTheThemeOnce() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let first = support.launch(migrating).outcome
    var calls: [Bool] = []
    let step = DataFolderLaunch.switchThemeOnce(migrating, outcome: first) { calls.append($0); return !$0 }
    XCTAssertEqual(step, .switched)
    XCTAssertEqual(calls, [false])
    let record = try XCTUnwrap(DataFolderMigrationRecord.read(inDataFolder: support.new))
    XCTAssertTrue(record.themeSwitched)
    XCTAssertEqual(record.to, support.new.path)

    let second = support.launch(migrating).outcome
    XCTAssertEqual(second.row, .alreadyMoved)
    let again = DataFolderLaunch.switchThemeOnce(migrating, outcome: second) { calls.append($0); return !$0 }
    XCTAssertEqual(again, .alreadySwitched)
    XCTAssertEqual(calls, [false, true])
  }

  // MARK: A move again after an undo (review-rn2 L2)

  /// Help's undo by hand (troubleshooting.md): quit, delete the link at the old name, rename the new folder back.
  /// The settings stay as they are.
  private func undoTheRenameByHand() throws {
    XCTAssertEqual(support.entry(support.old), .link(target: CommandOSDataFolder.renamedFolderName))
    try FileManager.default.removeItem(at: support.old)
    try FileManager.default.moveItem(at: support.new, to: support.old)
  }

  /// ⟲ After a switch, an undo by hand and a relaunch, the folder moves again but the theme is not switched
  /// again: the new record carries `themeSwitched: true`, so the theme Chase picked after the switch stays.
  func testAManualUndoThenARelaunchDoesNotSwitchAgain() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    var calls: [Bool] = []
    let first = support.launch(migrating).outcome
    XCTAssertEqual(DataFolderLaunch.switchThemeOnce(migrating, outcome: first) { calls.append($0); return !$0 }, .switched)

    try undoTheRenameByHand()
    let again = support.launch(migrating).outcome
    XCTAssertEqual(again.row, .migrate)
    XCTAssertEqual(
      DataFolderLaunch.switchThemeOnce(migrating, outcome: again) { calls.append($0); return !$0 }, .alreadySwitched)
    XCTAssertEqual(calls, [false, true], "the second move switched the theme again")
    XCTAssertEqual(try DataFolderMigrationRecord.read(inDataFolder: support.new)?.themeSwitched, true)
  }

  /// ⟲ A move with no older record in the old folder switches the theme once.
  func testAMoveWithNoOlderRecordSwitchesOnce() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    XCTAssertNil(try DataFolderMigrationRecord.read(inDataFolder: support.new))
    let outcome = support.launch(migrating).outcome
    XCTAssertEqual(outcome.row, .migrate)
    var calls: [Bool] = []
    XCTAssertEqual(DataFolderLaunch.switchThemeOnce(migrating, outcome: outcome) { calls.append($0); return !$0 }, .switched)
    XCTAssertEqual(calls, [false])
  }

  /// ⟲ An older record that says the switch has not run (a move undone before its first switch) still lets this
  /// move switch once; so does one that can't be read.
  func testAnOlderRecordThatSaysFalseSwitchesOnce() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    try DataFolderMigrationRecord(
      from: support.old.path, to: support.new.path, time: fixedTime.addingTimeInterval(-86_400), appCommit: "older",
      themeSwitched: false
    ).write(inDataFolder: support.old)
    let outcome = support.launch(migrating).outcome
    XCTAssertEqual(outcome.row, .migrate)
    var calls: [Bool] = []
    XCTAssertEqual(DataFolderLaunch.switchThemeOnce(migrating, outcome: outcome) { calls.append($0); return !$0 }, .switched)
    XCTAssertEqual(calls, [false])

    let corrupt = try FakeApplicationSupport()
    defer { corrupt.remove() }
    try DataFolderFixture.make(at: corrupt.old, marker: "old")
    let file = DataFolderMigrationRecord.url(inDataFolder: corrupt.old)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{\"themeSwitched\": tru".utf8).write(to: file)
    let plan = DataFolderLaunchPlan(kind: .migrating, in: corrupt.root, switchesTheme: true)
    let moved = corrupt.launch(plan).outcome
    XCTAssertEqual(moved.row, .migrate)
    XCTAssertEqual(DataFolderLaunch.switchThemeOnce(plan, outcome: moved) { calls.append($0); return !$0 }, .switched)
    XCTAssertEqual(calls, [false, false])
  }

  /// ⟲ (backlog "crash-before-record") A launch that dies right after the rename, before the link: the record
  /// moved with the data, so the next launch makes the link and still switches the theme once.
  func testACrashAfterTheRenameStillSwitchesTheThemeAtTheNextLaunch() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let crashing = FaultyDataFolderFileSystem(crash: .after(.rename))
    let dying = support.launch(migrating, fileSystem: crashing).outcome
    XCTAssertTrue(crashing.crashed)
    XCTAssertEqual(dying.row, .migrate)
    XCTAssertEqual(support.entry(support.old), .absent, "the crash came before the link")

    let next = support.launch(migrating).outcome
    XCTAssertEqual(next.row, .alreadyMoved)
    XCTAssertTrue(next.madeLink)
    var calls: [Bool] = []
    XCTAssertEqual(DataFolderLaunch.switchThemeOnce(migrating, outcome: next) { calls.append($0); return !$0 }, .switched)
    XCTAssertEqual(calls, [false])
  }

  /// ⟲ A plan that does not switch (Debug without the full rehearsal) never calls `decide` and never writes
  /// the record, even right after a move.
  func testAPlanThatDoesNotSwitchNeverDecides() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let plan = DataFolderLaunchPlan(kind: .migrating, in: support.root, switchesTheme: false)
    let outcome = support.launch(plan).outcome
    XCTAssertEqual(outcome.row, .migrate)
    let step = DataFolderLaunch.switchThemeOnce(plan, outcome: outcome) { _ in
      XCTFail("decide was called")
      return true
    }
    XCTAssertEqual(step, .notThisLaunch)
    XCTAssertEqual(try DataFolderMigrationRecord.read(inDataFolder: support.new)?.themeSwitched, false)
  }

  /// ⟲ No record of a move into the folder used — a fresh install, a deferral (the record a crash left in
  /// the old folder names the new one), an update — never calls `decide`.
  func testNoRecordNeverDecides() throws {
    let fresh = support.launch(migrating).outcome
    XCTAssertEqual(DataFolderLaunch.switchThemeOnce(migrating, outcome: fresh) { _ in XCTFail("fresh"); return true }, .noRecord)

    let deferred = try FakeApplicationSupport()
    defer { deferred.remove() }
    try DataFolderFixture.make(at: deferred.old, marker: "old")
    // The record a crash left in the old folder just before the rename: it names the new folder.
    try DataFolderMigrationRecord(
      from: deferred.old.path, to: deferred.new.path, time: fixedTime, appCommit: "abc1234", themeSwitched: false
    ).write(inDataFolder: deferred.old)
    let plan = DataFolderLaunchPlan(kind: .migrating, in: deferred.root, switchesTheme: true)
    let outcome = deferred.launch(plan, otherAppRunning: true).outcome
    XCTAssertEqual(outcome.row, .deferred(.otherAppRunning))
    XCTAssertEqual(DataFolderLaunch.switchThemeOnce(plan, outcome: outcome) { _ in XCTFail("deferred"); return true }, .noRecord)
  }

  /// ⟲ (review-th1) A corrupt record switches nothing and is left as it is.
  func testACorruptRecordSwitchesNothing() throws {
    try DataFolderFixture.make(at: support.new, marker: "new")
    let file = DataFolderMigrationRecord.url(inDataFolder: support.new)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{\"from\": \"x\", \"themeSwitched\": fals".utf8).write(to: file)
    let outcome = support.launch(migrating).outcome
    XCTAssertEqual(outcome.row, .alreadyMoved)
    let step = DataFolderLaunch.switchThemeOnce(migrating, outcome: outcome) { _ in XCTFail("corrupt"); return true }
    guard case .recordUnreadable = step else { return XCTFail("expected recordUnreadable, got \(step)") }
    XCTAssertEqual(try Data(contentsOf: file), Data("{\"from\": \"x\", \"themeSwitched\": fals".utf8))
  }

  /// ⟲ A record that cannot be written back is reported; the theme was set, so the next launch switches again.
  func testARecordThatCannotBeWrittenIsReported() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let outcome = support.launch(migrating).outcome
    let faulty = FaultyDataFolderFileSystem(failing: [.writeFile: EACCES])
    let step = DataFolderLaunch.switchThemeOnce(migrating, outcome: outcome, fileSystem: faulty) { _ in true }
    XCTAssertEqual(step, .switchedRecordNotWritten(code: EACCES))
    XCTAssertEqual(try DataFolderMigrationRecord.read(inDataFolder: support.new)?.themeSwitched, false)
  }
}
