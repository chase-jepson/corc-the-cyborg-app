import CommandOSShell
import Darwin
import Foundation
import XCTest

/// The plan's §4.2 table as a pure function (R1 #1): each row from what is on disk and the two
/// other-instance signals. The effects are tested on a fake Application Support folder elsewhere.
final class DataFolderMigrationResolutionTests: XCTestCase {
  private let ours = DataFolderEntry.link(target: CommandOSDataFolder.renamedFolderName)
  private let free = DataFolderOtherInstance(lock: .free, otherAppRunning: false)
  private let override = URL(fileURLWithPath: "/private/tmp/r1-override/data", isDirectory: true)

  private func decide(
    _ old: DataFolderEntry, _ new: DataFolderEntry, kind: DataFolderLaunchKind = .migrating,
    lock: DataFolderLockState = .free, otherAppRunning: Bool = false
  ) -> DataFolderDecision {
    DataFolderResolution.decide(
      kind, disk: DataFolderDisk(old: old, new: new),
      otherInstance: DataFolderOtherInstance(lock: lock, otherAppRunning: otherAppRunning))
  }

  private var everyDisk: [DataFolderDisk] {
    let entries: [DataFolderEntry] = [
      .absent, .folder, ours, .link(target: "/private/tmp/elsewhere"), .other, .unreadable(code: EACCES),
    ]
    return entries.flatMap { old in entries.map { DataFolderDisk(old: old, new: $0) } }
      + [DataFolderDisk(old: .folder, new: .folder, newHoldsMoveRecord: true)]
  }

  // MARK: - Rows that never move anything

  /// ⟲ Row "Debug override given": the override, whatever is on disk; never a move.
  func testADebugOverrideUsesTheOverrideAndNeverMoves() {
    for disk in everyDisk {
      let decision = DataFolderResolution.decide(.debugOverride(override), disk: disk, otherInstance: free)
      XCTAssertEqual(decision, DataFolderDecision(row: .debugOverride, place: .given(override), action: .none), "\(disk)")
    }
  }

  /// ⟲ Row "Snapshot run": the snapshot's own folder; never a move.
  func testASnapshotRunUsesItsOwnFolderAndNeverMoves() {
    for disk in everyDisk {
      let decision = DataFolderResolution.decide(.snapshotRun(override), disk: disk, otherInstance: free)
      XCTAssertEqual(decision, DataFolderDecision(row: .snapshotRun, place: .given(override), action: .none), "\(disk)")
    }
  }

  /// ⟲ Row "Any other Debug build": where the data is now; never a move, never a link — even when the move
  /// would run in Release.
  func testAnyOtherDebugRunUsesWhereTheDataIsAndNeverMoves() {
    for disk in everyDisk {
      let decision = DataFolderResolution.decide(.debugWithoutMigrationRoot, disk: disk, otherInstance: free)
      let place: DataFolderPlace = DataFolderResolution.whereTheDataIsNow(disk) == .old ? .old : .new
      XCTAssertEqual(decision, DataFolderDecision(row: .debugWithoutMigrationRoot, place: place, action: .none), "\(disk)")
    }
    XCTAssertEqual(decide(.folder, .absent, kind: .debugWithoutMigrationRoot).place, .old)
    XCTAssertEqual(decide(.absent, .folder, kind: .debugWithoutMigrationRoot).place, .new)
  }

  // MARK: - Where the data is now (MUST-4)

  /// ⟲ The old folder while it is a real folder, whatever is at the new name (review-r1 Q1), else the new
  /// one; the old one when either name can't be read.
  func testWhereTheDataIsNow() {
    let unreadable = DataFolderEntry.unreadable(code: EACCES)
    for disk in everyDisk {
      let isOld =
        disk.old == unreadable || disk.new == unreadable || (disk.old == .folder && !disk.newHoldsMoveRecord)
      XCTAssertEqual(DataFolderResolution.whereTheDataIsNow(disk), isOld ? .old : .new, "\(disk)")
    }
    XCTAssertEqual(DataFolderResolution.whereTheDataIsNow(DataFolderDisk(old: .folder, new: .folder)), .old)
    XCTAssertEqual(DataFolderResolution.whereTheDataIsNow(DataFolderDisk(old: .absent, new: .absent)), .new)
  }

  /// ⟲ (MUST-4) A read before install and the folder the launch resolves agree, in every row but the move
  /// itself (whose folder is the new one only after the rename).
  func testEveryRowButTheMoveResolvesToWhereTheDataIsNow() {
    let signals: [DataFolderOtherInstance] = [
      free, DataFolderOtherInstance(lock: .held, otherAppRunning: false),
      DataFolderOtherInstance(lock: .free, otherAppRunning: true),
      DataFolderOtherInstance(lock: .checkFailed(code: ELOOP), otherAppRunning: false),
    ]
    for disk in everyDisk {
      for otherInstance in signals {
        let decision = DataFolderResolution.decide(.migrating, disk: disk, otherInstance: otherInstance)
        guard decision.action != .migrate else { continue }
        let now: DataFolderPlace = DataFolderResolution.whereTheDataIsNow(disk) == .old ? .old : .new
        XCTAssertEqual(decision.place, now, "\(disk) \(otherInstance) → \(decision.row)")
      }
    }
  }

  // MARK: - Release (or a Debug run under --corc-migration-root)

  /// ⟲ Row "new absent, old absent": the new folder, made later by its writers.
  func testNeitherFolderIsAFreshInstall() {
    XCTAssertEqual(decide(.absent, .absent), DataFolderDecision(row: .freshInstall, place: .new, action: .none))
  }

  /// ⟲ Row "new present; old absent": the new folder, and the link is made.
  func testANewFolderAloneGetsItsLink() {
    XCTAssertEqual(decide(.absent, .folder), DataFolderDecision(row: .alreadyMoved, place: .new, action: .completeLink))
  }

  /// ⟲ Row "new present; old is OUR relative link to new": the new folder, nothing to do.
  func testANewFolderWithOurLinkNeedsNothing() {
    XCTAssertEqual(decide(ours, .folder), DataFolderDecision(row: .alreadyMoved, place: .new, action: .none))
  }

  /// ⟲ Row "old is a real folder, new absent, no other instance": MIGRATE.
  func testAnOldFolderAloneWithNoOtherInstanceMoves() {
    XCTAssertEqual(decide(.folder, .absent), DataFolderDecision(row: .migrate, place: .new, action: .migrate))
  }

  /// ⟲ Row "another instance": the lock held OR another running app, either one alone, defers.
  func testAnotherInstanceDefersTheMove() {
    XCTAssertEqual(
      decide(.folder, .absent, lock: .held), DataFolderDecision(row: .deferred(.lockHeld), place: .old, action: .none))
    XCTAssertEqual(
      decide(.folder, .absent, otherAppRunning: true),
      DataFolderDecision(row: .deferred(.otherAppRunning), place: .old, action: .none))
    XCTAssertEqual(decide(.folder, .absent, lock: .held, otherAppRunning: true).row, .deferred(.lockHeld))
  }

  /// ⟲ A lock that could not be checked, or was not, is not "free": defer.
  func testAnUncheckedLockDefers() {
    XCTAssertEqual(decide(.folder, .absent, lock: .checkFailed(code: ELOOP)).row, .deferred(.lockCheckFailed(code: ELOOP)))
    XCTAssertEqual(decide(.folder, .absent, lock: .notChecked).row, .deferred(.lockNotChecked))
    XCTAssertEqual(decide(.folder, .absent, lock: .checkFailed(code: ELOOP)).place, .old)
  }

  /// ⟲ Row "old is a real folder AND new present (empty or not)": CONFLICT, no move, and the OLD folder —
  /// it holds the data (review-r1 Q1). Anything at the new name counts: a folder, a link, a file.
  func testAnOldFolderWithAnythingAtTheNewNameIsAConflictOnTheOldFolder() {
    for new: DataFolderEntry in [.folder, ours, .link(target: "/private/tmp/elsewhere"), .other] {
      XCTAssertEqual(
        decide(.folder, new), DataFolderDecision(row: .conflict(.bothPresent), place: .old, action: .none), "\(new)")
    }
  }

  /// ⟲ (review-r1 LOW-1) Two real folders, and the new one holds the record of a move into it: the data
  /// moved and a folder came back at the old name. A conflict on the NEW folder; nothing moves.
  func testAMoveRecordInTheNewFolderMeansTheNewFolder() {
    let disk = DataFolderDisk(old: .folder, new: .folder, newHoldsMoveRecord: true)

    XCTAssertEqual(
      DataFolderResolution.decide(.migrating, disk: disk, otherInstance: free),
      DataFolderDecision(row: .conflict(.oldFolderAfterMove), place: .new, action: .none))
    XCTAssertEqual(DataFolderResolution.whereTheDataIsNow(disk), .new)
    XCTAssertEqual(decide(.folder, .folder).row, .conflict(.bothPresent), "no record: the old folder's conflict")
  }

  /// ⟲ Row "old is a link to anything other than new": CONFLICT, the link never followed — whatever is at
  /// the new name. A link to the new folder by an absolute path is not ours either.
  func testAForeignLinkAtTheOldNameIsAConflict() {
    let targets = [
      "/private/tmp/elsewhere", "../corc-the-cyborg", "./corc-the-cyborg", "corc-the-cyborg/",
      "/private/tmp/r1/Application Support/corc-the-cyborg",
    ]
    for target in targets {
      for new: DataFolderEntry in [.absent, .folder, .other] {
        XCTAssertEqual(
          decide(.link(target: target), new),
          DataFolderDecision(row: .conflict(.foreignLink(target: target)), place: .new, action: .none), "\(target) \(new)")
      }
    }
  }

  /// ⟲ Row "a dangling link": our link with no real folder at the new name is a CONFLICT too.
  func testOurLinkWithoutTheNewFolderIsAConflict() {
    for new: DataFolderEntry in [.absent, .other, .link(target: "/private/tmp/elsewhere")] {
      XCTAssertEqual(
        decide(ours, new), DataFolderDecision(row: .conflict(.linkWithoutNewFolder), place: .new, action: .none), "\(new)")
    }
  }

  /// ⟲ States the table does not name move nothing: a file at the old name, or a link or file at the new
  /// name with no old folder.
  func testAFileAtEitherNameIsAConflict() {
    for new: DataFolderEntry in [.absent, .folder, .other] {
      XCTAssertEqual(decide(.other, new).row, .conflict(.oldIsNotAFolder), "\(new)")
    }
    for new: DataFolderEntry in [.other, .link(target: "/private/tmp/elsewhere"), ours] {
      XCTAssertEqual(decide(.absent, new).row, .conflict(.newIsNotAFolder), "\(new)")
    }
  }

  /// ⟲ Row "migration failed" (here: a name could not be read): the old folder, nothing moves.
  func testANameThatCannotBeReadMovesNothing() {
    XCTAssertEqual(
      decide(.unreadable(code: EACCES), .absent),
      DataFolderDecision(row: .failed(.couldNotInspect(.old, code: EACCES)), place: .old, action: .none))
    XCTAssertEqual(
      decide(.folder, .unreadable(code: EIO)),
      DataFolderDecision(row: .failed(.couldNotInspect(.new, code: EIO)), place: .old, action: .none))
  }

  /// The signals matter only where the move is possible.
  func testTheSignalsAreCheckedOnlyWhenTheMoveIsPossible() {
    for disk in everyDisk {
      let possible = disk == DataFolderDisk(old: .folder, new: .absent)
      XCTAssertEqual(DataFolderResolution.needsOtherInstanceCheck(.migrating, disk: disk), possible, "\(disk)")
      XCTAssertFalse(DataFolderResolution.needsOtherInstanceCheck(.debugWithoutMigrationRoot, disk: disk))
    }
  }
}
