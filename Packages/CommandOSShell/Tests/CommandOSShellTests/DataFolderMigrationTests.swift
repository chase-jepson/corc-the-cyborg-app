import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// The data folder's one rename on a fake Application Support folder (R1 #3, #5, #6): what each row does on
/// disk, the link, the record, modes, a re-run, and the states it never touches.
final class DataFolderMigrationTests: XCTestCase {
  private var support: FakeApplicationSupport!

  override func setUpWithError() throws {
    support = try FakeApplicationSupport()
  }

  override func tearDown() {
    support.remove()
  }

  // MARK: - The move

  /// ⟲ The old folder moves whole to the new name: every byte, link and mode in the same place.
  func testTheMoveKeepsEveryByte() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let before = try TreeHash(support.old)
    XCTAssertEqual(before.lines.count, DataFolderFixture.entryCount + 1, "the fixture is not what it claims")

    let outcome = support.migration().run()

    XCTAssertEqual(outcome.row, .migrate)
    XCTAssertEqual(outcome.folder, support.new)
    XCTAssertEqual(outcome.warnings, [])
    XCTAssertEqual(try TreeHash(support.new, excluding: [DataFolderMigrationRecord.folderName]), before)
  }

  /// ⟲ The link at the old name is RELATIVE (`corc-the-cyborg`), and old paths reach the moved data.
  func testTheLinkIsRelativeAndOldPathsStillResolve() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")

    let outcome = support.migration().run()

    XCTAssertTrue(outcome.madeLink)
    XCTAssertEqual(support.entry(support.old), .link(target: "corc-the-cyborg"))
    let oldPath = support.old.appendingPathComponent("handoffs/a1b2c3-kickoff.md")
    XCTAssertEqual(
      try String(contentsOf: oldPath, encoding: .utf8), "Read this file first: /private/tmp/handoffs/old.md\n")
  }

  /// ⟲ (review-r1 SHOULD-1) The lock is still held when the rename runs: a new descriptor's `flock` is refused,
  /// even from this process.
  func testTheLockIsHeldThroughTheRename() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let lockFile = support.migration().lockFile
    let free = OutcomeCode()
    let fileSystem = FaultyDataFolderFileSystem(before: [.rename: { free.set(canTakeLock(lockFile) ? 1 : 0) }])

    let outcome = support.migration(fileSystem: fileSystem).run()

    XCTAssertEqual(outcome.row, .migrate)
    XCTAssertEqual(free.value, 0, "the lock was free when the rename ran")
  }

  /// ⟲ (review-r1 S2) The link follows the rename with no call between, and one flush comes after both.
  func testTheLinkFollowsTheRenameAtOnce() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let fileSystem = FaultyDataFolderFileSystem()

    _ = support.migration(fileSystem: fileSystem).run()

    let calls = fileSystem.calls
    let rename = try XCTUnwrap(calls.firstIndex(of: .rename))
    XCTAssertEqual(Array(calls[rename...]), [.rename, .link, .flush], "\(calls)")
  }

  /// ⟲ (review-r1 S2) A deferred instance that makes the old folder again while the parent flush runs (the
  /// slow step) finds the link there, never a free name: no split.
  func testAWriterDuringTheFlushFindsTheLink() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let old = support.old
    let made = OutcomeCode()
    let fileSystem = FaultyDataFolderFileSystem(before: [.flush: { made.set(mkdir(old.path, 0o700) == 0 ? 0 : errno) }])

    let outcome = support.migration(fileSystem: fileSystem).run()

    XCTAssertEqual(made.value, EEXIST, "the writer made a new folder at the old name")
    XCTAssertEqual(outcome, DataFolderOutcome(row: .migrate, folder: support.new, madeLink: true))
    XCTAssertEqual(support.entry(support.old), .link(target: "corc-the-cyborg"))
  }

  /// ⟲ The record: from, to, time, the build's commit and `themeSwitched: false`, readable back.
  func testTheMoveWritesTheRecord() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")

    _ = support.migration().run()

    let record = try XCTUnwrap(try DataFolderMigrationRecord.read(inDataFolder: support.new))
    XCTAssertEqual(
      record,
      DataFolderMigrationRecord(
        from: support.old.path, to: support.new.path, time: fixedTime, appCommit: "abc1234", themeSwitched: false))
    let text = try String(contentsOf: DataFolderMigrationRecord.url(inDataFolder: support.new), encoding: .utf8)
    XCTAssertTrue(text.contains(#""themeSwitched" : false"#), text)
  }

  /// The theme switch writes the record back with `themeSwitched: true` (RN2 calls this).
  func testTheRecordCanBeWrittenBackWithTheThemeSwitched() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    _ = support.migration().run()
    let record = try XCTUnwrap(try DataFolderMigrationRecord.read(inDataFolder: support.new))

    try record.with(themeSwitched: true).write(inDataFolder: support.new)

    let switched = try XCTUnwrap(try DataFolderMigrationRecord.read(inDataFolder: support.new))
    XCTAssertTrue(switched.themeSwitched)
    XCTAssertEqual(
      switched,
      DataFolderMigrationRecord(
        from: support.old.path, to: support.new.path, time: fixedTime, appCommit: "abc1234", themeSwitched: true))
    XCTAssertNil(try DataFolderMigrationRecord.read(inDataFolder: support.root))
  }

  /// ⟲ Modes: the moved folder stays 0700 and every file 0600; the record's folder is 0700, the record 0600.
  func testTheMoveKeepsTheModes() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")

    _ = support.migration().run()

    let tree = try TreeHash(support.new)
    XCTAssertEqual(tree.lines.first, "./ dir 700")
    for line in tree.lines.dropFirst() {
      let isFolder = line.contains("/ dir ")
      if line.contains(" link -> ") { continue }
      XCTAssertTrue(line.contains(isFolder ? " dir 700" : " file 600 "), line)
    }
    XCTAssertTrue(tree.lines.contains { $0.hasPrefix("migration/ dir 700") }, "\(tree.lines)")
    XCTAssertTrue(tree.lines.contains { $0.hasPrefix("migration/rename-2026.json file 600 ") }, "\(tree.lines)")
  }

  /// ⟲ The lock is released before the launch goes on, so the bridge can take `run/agent.lock`.
  func testTheLockIsReleasedAfterTheMove() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")

    let outcome = support.migration().run()

    XCTAssertEqual(outcome.row, .migrate)
    XCTAssertTrue(canTakeLock(support.new.appendingPathComponent("run/agent.lock")), "the move kept the lock")
  }

  /// ⟲ Idempotent: three runs (three launches), one end state. The record is written once.
  func testThreeRunsLeaveOneEndState() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let clock = SteppingClock()

    let first = support.migration(now: clock.now).run()
    let end = try TreeHash(support.new)
    let link = support.entry(support.old)
    var rows = [first.row]
    for _ in 0..<2 {
      rows.append(support.migration(now: clock.now).run().row)
      XCTAssertEqual(try TreeHash(support.new), end)
      XCTAssertEqual(support.entry(support.old), link)
    }

    XCTAssertEqual(rows, [.migrate, .alreadyMoved, .alreadyMoved])
    XCTAssertEqual(try DataFolderMigrationRecord.read(inDataFolder: support.new)?.time, fixedTime)
  }

  /// ⟲ `run` resolves once: a second call returns the first outcome and touches nothing.
  func testTheResolutionRunsOnce() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let fileSystem = FaultyDataFolderFileSystem()
    let migration = support.migration(fileSystem: fileSystem)

    let first = migration.run()
    let calls = fileSystem.calls
    let second = migration.run()

    XCTAssertEqual(first.row, .migrate)
    XCTAssertEqual(second, first)
    XCTAssertEqual(fileSystem.calls, calls, "a second run touched the disk")
  }

  // MARK: - Rows that only look

  /// ⟲ A fresh install: nothing is made at either name — the writers make the new folder.
  func testAFreshInstallMakesNothing() throws {
    let outcome = support.migration().run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .freshInstall, folder: support.new))
    XCTAssertEqual(support.entry(support.old), .absent)
    XCTAssertEqual(support.entry(support.new), .absent)
    // The writers make the new folder later: still no record in it.
    try FileManager.default.createDirectory(at: support.new, withIntermediateDirectories: true)
    XCTAssertNil(try DataFolderMigrationRecord.read(inDataFolder: support.new))
  }

  /// ⟲ A new folder with no old name (a crash after the rename): the next launch makes the link.
  func testAMissingLinkIsMadeOnTheNextRun() throws {
    try DataFolderFixture.make(at: support.new, marker: "new")
    let before = try TreeHash(support.new)

    let outcome = support.migration().run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .alreadyMoved, folder: support.new, madeLink: true))
    XCTAssertEqual(support.entry(support.old), .link(target: "corc-the-cyborg"))
    XCTAssertEqual(try TreeHash(support.new), before, "a link completion wrote into the folder")
  }

  /// ⟲ A Debug override and a snapshot run use their folder and never touch the disk.
  func testGivenFoldersNeverTouchTheDisk() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let before = try TreeHash(support.old)
    let given = support.base.appendingPathComponent("given", isDirectory: true)
    let kinds: [(DataFolderLaunchKind, DataFolderRow)] = [
      (.debugOverride(given), .debugOverride), (.snapshotRun(given), .snapshotRun),
    ]
    for (kind, row) in kinds {
      let fileSystem = FaultyDataFolderFileSystem()

      let outcome = support.migration(kind, fileSystem: fileSystem).run()

      XCTAssertEqual(outcome, DataFolderOutcome(row: row, folder: given))
      XCTAssertEqual(fileSystem.calls, [], "\(kind)")
    }
    XCTAssertEqual(try TreeHash(support.old), before)
    XCTAssertEqual(support.entry(support.new), .absent)
  }

  /// ⟲ Any other Debug run only looks: where the data is now, no move, no link, no lock.
  func testADebugRunWithoutTheMigrationRootOnlyLooks() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let fileSystem = FaultyDataFolderFileSystem()

    let outcome = support.migration(.debugWithoutMigrationRoot, fileSystem: fileSystem).run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .debugWithoutMigrationRoot, folder: support.old))
    XCTAssertEqual(fileSystem.calls, [.entry, .entry])
    XCTAssertEqual(support.entry(support.new), .absent)

    try FileManager.default.removeItem(at: support.old)
    try DataFolderFixture.make(at: support.new, marker: "new")
    let moved = support.migration(.debugWithoutMigrationRoot).run()
    XCTAssertEqual(moved, DataFolderOutcome(row: .debugWithoutMigrationRoot, folder: support.new))
    XCTAssertEqual(support.entry(support.old), .absent, "a Debug run made the link")
  }

  // MARK: - Conflicts: no move, no merge, both untouched (R1 #5, SHOULD-A)

  /// ⟲ An EMPTY folder at the new name is a conflict: a plain `rename` would replace it. The old folder,
  /// which holds the data, is used (review-r1 Q1).
  func testAnEmptyNewFolderIsAConflictAndBothStayUntouched() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    try DataFolderFixture.makeFolder(support.new)
    let before = try TreeHash(support.old)

    let outcome = support.migration().run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .conflict(.bothPresent), folder: support.old))
    XCTAssertEqual(try TreeHash(support.old), before)
    XCTAssertEqual(try TreeHash(support.new).lines, ["./ dir 700"])
  }

  /// ⟲ (SHOULD-A) An empty new folder that appears AFTER the look, just before the rename: `RENAME_EXCL`
  /// refuses it. The move fails, nothing moves, and the old folder is still used.
  func testAnEmptyNewFolderThatAppearsBeforeTheRenameIsNeverReplaced() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let before = try TreeHash(support.old)
    let new = support.new
    let fileSystem = FaultyDataFolderFileSystem(before: [.rename: { _ = mkdir(new.path, 0o700) }])

    let outcome = support.migration(fileSystem: fileSystem).run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .failed(.renameFailed(code: EEXIST)), folder: support.old))
    XCTAssertEqual(try TreeHash(support.old), before, "the old folder changed (a record left in it?)")
    XCTAssertEqual(try TreeHash(support.new).lines.count, 1, "the empty new folder was replaced")
  }

  /// ⟲ The decision is made on what is there while the lock is held: a folder that appears at the new name
  /// between the first look and the lock is a conflict, and no rename is tried.
  func testTheDecisionIsMadeUnderTheLock() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let before = try TreeHash(support.old)
    let new = support.new
    let fileSystem = FaultyDataFolderFileSystem(after: [.tryLock: { _ = mkdir(new.path, 0o700) }])

    let outcome = support.migration(fileSystem: fileSystem).run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .conflict(.bothPresent), folder: support.old))
    XCTAssertFalse(fileSystem.calls.contains(.rename), "\(fileSystem.calls)")
    XCTAssertEqual(try TreeHash(support.old), before)
  }

  /// ⟲ The seam's rename itself refuses an existing EMPTY folder, and changes neither side.
  func testTheExclusiveRenameRefusesAnEmptyFolder() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    try DataFolderFixture.makeFolder(support.new)
    let before = try TreeHash(support.old)

    XCTAssertThrowsError(
      try LiveDataFolderFileSystem().renameExclusive(from: support.old.path, to: support.new.path)
    ) { error in
      XCTAssertEqual(error as? DataFolderIOError, DataFolderIOError(code: EEXIST))
    }
    XCTAssertEqual(try TreeHash(support.old), before)
    XCTAssertEqual(try TreeHash(support.new).lines.count, 1)
  }

  /// ⟲ Non-empty folders on both sides (pinned fixtures): no move, no merge, both untouched; the old one is
  /// used.
  func testTwoFullFoldersAreAConflictAndBothStayUntouched() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    try DataFolderFixture.make(at: support.new, marker: "new")
    let old = try TreeHash(support.old)
    let new = try TreeHash(support.new)
    XCTAssertNotEqual(old, new, "the fixtures must differ")

    let outcome = support.migration().run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .conflict(.bothPresent), folder: support.old))
    XCTAssertEqual(try TreeHash(support.old), old)
    XCTAssertEqual(try TreeHash(support.new), new)
  }

  /// ⟲ (review-r1 LOW-1) The move ran but the link failed, then something made an empty folder at the old
  /// name: the new folder holds the move's record and the data, so it is used — before install and at launch.
  /// A conflict, so nothing moves and the user is told.
  func testAFolderBackAtTheOldNameAfterTheMoveUsesTheNewFolder() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    let moved = support.migration(fileSystem: FaultyDataFolderFileSystem(failing: [.link: EACCES])).run()
    XCTAssertEqual(moved.row, .migrate)
    try DataFolderFixture.makeFolder(support.old)
    let old = try TreeHash(support.old)
    let new = try TreeHash(support.new)

    let early = support.slot().url
    let outcome = support.migration().run()

    XCTAssertEqual(early, support.new)
    XCTAssertEqual(outcome, DataFolderOutcome(row: .conflict(.oldFolderAfterMove), folder: support.new))
    XCTAssertEqual(try TreeHash(support.old), old)
    XCTAssertEqual(try TreeHash(support.new), new)
  }

  /// ⟲ A record in the new folder that names ANOTHER folder as `to` is not a move into it: the old folder.
  func testARecordOfAMoveElsewhereKeepsTheOldFolder() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    try DataFolderFixture.make(at: support.new, marker: "new")
    try DataFolderMigrationRecord(
      from: support.old.path, to: "/private/tmp/elsewhere/corc-the-cyborg", time: fixedTime, appCommit: "abc1234",
      themeSwitched: false
    ).write(inDataFolder: support.new)

    let early = support.slot().url
    let outcome = support.migration().run()

    XCTAssertEqual(early, support.old)
    XCTAssertEqual(outcome, DataFolderOutcome(row: .conflict(.bothPresent), folder: support.old))
  }

  /// ⟲ A foreign link at the old name is never followed, moved or deleted, and its target is untouched.
  func testAForeignLinkIsNeverFollowed() throws {
    let elsewhere = support.base.appendingPathComponent("elsewhere", isDirectory: true)
    try DataFolderFixture.make(at: elsewhere, marker: "elsewhere")
    let target = try TreeHash(elsewhere)
    XCTAssertEqual(symlink(elsewhere.path, support.old.path), 0)

    let outcome = support.migration().run()

    XCTAssertEqual(outcome, DataFolderOutcome(row: .conflict(.foreignLink(target: elsewhere.path)), folder: support.new))
    XCTAssertEqual(support.entry(support.old), .link(target: elsewhere.path))
    XCTAssertEqual(support.entry(support.new), .absent)
    XCTAssertEqual(try TreeHash(elsewhere), target)
    XCTAssertTrue(canTakeLock(elsewhere.appendingPathComponent("run/agent.lock")))
  }

  /// ⟲ A dangling link is left alone: ours with no new folder, and a foreign one to nothing.
  func testADanglingLinkIsLeftAlone() throws {
    XCTAssertEqual(symlink("corc-the-cyborg", support.old.path), 0)
    XCTAssertEqual(support.migration().run().row, .conflict(.linkWithoutNewFolder))
    XCTAssertEqual(support.entry(support.old), .link(target: "corc-the-cyborg"))
    XCTAssertEqual(support.entry(support.new), .absent)

    XCTAssertEqual(unlink(support.old.path), 0)
    let nowhere = support.base.appendingPathComponent("nowhere").path
    XCTAssertEqual(symlink(nowhere, support.old.path), 0)
    XCTAssertEqual(support.migration().run().row, .conflict(.foreignLink(target: nowhere)))
    XCTAssertEqual(support.entry(support.old), .link(target: nowhere))
    XCTAssertEqual(support.entry(support.new), .absent)
  }

  /// ⟲ A name that can't be read (here: Application Support is a file) moves nothing.
  func testANameThatCannotBeReadMovesNothing() throws {
    let file = support.base.appendingPathComponent("not-a-folder")
    try Data("x".utf8).write(to: file)
    let outcome = support.migration(root: file).run()

    XCTAssertEqual(outcome.row, .failed(.couldNotInspect(.old, code: ENOTDIR)))
    XCTAssertEqual(outcome.folder, CommandOSDataFolder.url(inApplicationSupport: file))
  }

  // MARK: - The socket (R1 #6)

  /// ⟲ The bridge socket in the new folder stays within `bind`'s 103 bytes for this Mac's home and for a
  /// user name of up to 37 characters. The new name is 6 bytes longer than the old.
  func testTheSocketFitsInTheNewFolder() throws {
    let limit = try Self.agentStateConstant(#"maximumBytes = (\d+)"#, in: "Layout/BridgeSocket.swift")
    XCTAssertEqual(limit, "103")
    let socket = "/" + (try Self.agentStateConstant(#"runFolderName = "([^"]+)""#, in: "Layout/AgentDataLayout.swift"))
      + "/" + (try Self.agentStateConstant(#"socketFileName = "([^"]+)""#, in: "Layout/AgentDataLayout.swift"))
    func socketPath(home: String) -> String {
      let applicationSupport = URL(fileURLWithPath: home + "/Library/Application Support", isDirectory: true)
      return CommandOSDataFolder.renamedURL(inApplicationSupport: applicationSupport).path + socket
    }

    let longestHome = "/" + "Users" + "/" + String(repeating: "u", count: 37)
    for home in [NSHomeDirectory(), longestHome] {
      XCTAssertLessThanOrEqual(socketPath(home: home).utf8.count, 103, socketPath(home: home))
    }
    let root = URL(fileURLWithPath: "/private/tmp/x", isDirectory: true)
    XCTAssertEqual(
      CommandOSDataFolder.renamedURL(inApplicationSupport: root).path.utf8.count
        - CommandOSDataFolder.url(inApplicationSupport: root).path.utf8.count, 6)
  }

  /// ⟲ (review-r1 S1) The lock tried is AgentStateCore's bridge lock, `run/agent.lock`: its names are pinned
  /// to that source, and so is how it builds the path from them.
  func testTheLockFileIsTheBridgeLock() throws {
    let layout = "Layout/AgentDataLayout.swift"
    let run = try Self.agentStateConstant(#"static let runFolderName = "([^"]+)""#, in: layout)
    let lock = try Self.agentStateConstant(#"static let bridgeLockFileName = "([^"]+)""#, in: layout)
    for line in [
      "public var runFolder: URL { folder(Self.runFolderName, in: dataFolder) }",
      "public var bridgeLockFile: URL { file(Self.bridgeLockFileName, in: runFolder) }",
    ] {
      XCTAssertNotNil(try Self.agentStateConstant("(" + NSRegularExpression.escapedPattern(for: line) + ")", in: layout))
    }

    XCTAssertEqual(support.migration().lockFile.path, support.old.path + "/" + run + "/" + lock)
  }

  /// A constant from AgentStateCore's source: this package cannot import it (it has no dependencies).
  private static func agentStateConstant(_ pattern: String, in file: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("AgentStateCore/Sources/AgentStateCore").appendingPathComponent(file)
    let text = try String(contentsOf: url, encoding: .utf8)
    let expression = try NSRegularExpression(pattern: pattern)
    let match = try XCTUnwrap(expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), pattern)
    return String(text[try XCTUnwrap(Range(match.range(at: 1), in: text))])
  }
}
