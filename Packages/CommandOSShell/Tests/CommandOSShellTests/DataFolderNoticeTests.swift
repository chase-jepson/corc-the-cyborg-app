import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// The launch's one plain notice about the data folder (plan §4.2, RN2 #5): its words for each row, verbatim
/// (provisional until Chase's review), and what Show in Finder selects. A row that needs nothing shows nothing.
final class DataFolderNoticeTests: XCTestCase {
  private let root = URL(fileURLWithPath: "/private/tmp/rn2-notice/Application Support", isDirectory: true)
  private var old: URL { CommandOSDataFolder.url(inApplicationSupport: root) }
  private var new: URL { CommandOSDataFolder.renamedURL(inApplicationSupport: root) }

  private func notice(_ row: DataFolderRow) -> DataFolderNotice? {
    DataFolderNotice(outcome: DataFolderOutcome(row: row, folder: new), applicationSupport: root)
  }

  /// ⟲ A launch that moved the folder, found it moved, or had nothing to move says nothing; nor does any
  /// Debug or snapshot row.
  func testQuietRowsSayNothing() {
    let quiet: [DataFolderRow] = [
      .migrate, .alreadyMoved, .freshInstall, .debugOverride, .snapshotRun, .debugWithoutMigrationRoot,
    ]
    for row in quiet {
      XCTAssertNil(notice(row), "\(row)")
    }
  }

  /// ⟲ A deferral says why the folder did not move yet, with no Show in Finder.
  func testADeferralSaysWhy() {
    let open = "Another copy of Corc is open, so I did not move the data folder yet. Quit it. "
      + "I try again at the next start."
    let unchecked = "I could not check for another open copy, so I did not move the data folder yet. "
      + "I try again at the next start."
    XCTAssertEqual(notice(.deferred(.lockHeld)), DataFolderNotice(message: open))
    XCTAssertEqual(notice(.deferred(.otherAppRunning)), DataFolderNotice(message: open))
    XCTAssertEqual(notice(.deferred(.lockCheckFailed(code: EACCES))), DataFolderNotice(message: unchecked))
    XCTAssertEqual(notice(.deferred(.lockNotChecked)), DataFolderNotice(message: unchecked))
  }

  /// ⟲ Two folders: both are named and shown in Finder; the words say which one is in use (corc's call
  /// 2026-10-27: the old one, unless the new one holds the move's record).
  func testTwoFoldersAreNamedAndShown() {
    XCTAssertEqual(
      notice(.conflict(.bothPresent)),
      DataFolderNotice(
        message: "I found two data folders, CommandOS and corc-the-cyborg. I moved nothing and kept using CommandOS. "
          + "Help ▸ Troubleshooting shows how to keep one.",
        reveal: [old, new]))
    XCTAssertEqual(
      notice(.conflict(.oldFolderAfterMove)),
      DataFolderNotice(
        message: "I found two data folders. corc-the-cyborg holds the record of the move, so I kept using it. "
          + "I moved nothing. Before you move either one, Help ▸ Troubleshooting shows how to check which one is newer.",
        reveal: [old, new]))
  }

  /// ⟲ What the app did not make, or a link with no folder behind it, is named and shown; nothing moved.
  func testOtherConflictsNameWhatIsWrong() {
    let foreign = DataFolderNotice(
      message: "CommandOS is not a data folder I made. I left it alone and use corc-the-cyborg. "
        + "See Help ▸ Troubleshooting.",
      reveal: [old])
    XCTAssertEqual(notice(.conflict(.foreignLink(target: "/private/tmp/elsewhere"))), foreign)
    XCTAssertEqual(notice(.conflict(.oldIsNotAFolder)), foreign)
    XCTAssertEqual(
      notice(.conflict(.linkWithoutNewFolder)),
      DataFolderNotice(
        message: "CommandOS points to corc-the-cyborg, but that folder is missing. I moved nothing. "
          + "See Help ▸ Troubleshooting.",
        reveal: [old]))
    XCTAssertEqual(
      notice(.conflict(.newIsNotAFolder)),
      DataFolderNotice(
        message: "corc-the-cyborg is not a folder. I moved nothing. See Help ▸ Troubleshooting.", reveal: [new]))
  }

  /// ⟲ A failure gives its error code and says the data stayed; no Show in Finder.
  func testAFailureGivesItsCode() {
    XCTAssertEqual(
      notice(.failed(.renameFailed(code: EXDEV))),
      DataFolderNotice(
        message: "I could not move the data folder (error \(EXDEV)). Your data is safe in CommandOS, and I use it "
          + "for now. I try again at the next start."))
    XCTAssertEqual(
      notice(.failed(.couldNotInspect(.new, code: EACCES))),
      DataFolderNotice(
        message: "I could not read where the data folder is (error \(EACCES)). I moved nothing. "
          + "I try again at the next start."))
  }
}
