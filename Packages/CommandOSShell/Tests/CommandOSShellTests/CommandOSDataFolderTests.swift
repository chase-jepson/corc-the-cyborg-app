import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// The data folder holds `agent-sessions.json` (relaunch) and `usage-probe/`: a changed path would
/// orphan every saved session, so the names are pinned. Until the app installs a folder, `url` is where the
/// data is now and creates nothing (R1 #2, MUST-4). These tests use a fake Application Support folder:
/// none reads this Mac's.
final class CommandOSDataFolderTests: XCTestCase {
  private var support: FakeApplicationSupport!

  override func setUpWithError() throws {
    support = try FakeApplicationSupport()
  }

  override func tearDown() {
    support.remove()
  }

  func testTheOldAndNewNamesInsideApplicationSupport() {
    let applicationSupport = URL(fileURLWithPath: "/private/tmp/Library/Application Support", isDirectory: true)
    XCTAssertEqual(
      CommandOSDataFolder.url(inApplicationSupport: applicationSupport).path,
      "/private/tmp/Library/Application Support/CommandOS")
    XCTAssertEqual(
      CommandOSDataFolder.renamedURL(inApplicationSupport: applicationSupport).path,
      "/private/tmp/Library/Application Support/corc-the-cyborg")
    XCTAssertTrue(CommandOSDataFolder.renamedURL(inApplicationSupport: applicationSupport).hasDirectoryPath)
  }

  // MARK: - Before install: where the data is now (R1 #2)

  /// ⟲ Today's Mac, with only the old real folder: every reader gets the old folder, as before step 6.
  func testOnlyTheOldFolderMeansTheOldFolder() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")

    XCTAssertEqual(support.slot().url, support.old)
  }

  /// After the move (or our link at the old name), the new folder.
  func testAMovedFolderMeansTheNewFolder() throws {
    try DataFolderFixture.make(at: support.new, marker: "new")
    XCTAssertEqual(support.slot().url, support.new)
    XCTAssertEqual(symlink(CommandOSDataFolder.renamedFolderName, support.old.path), 0)
    XCTAssertEqual(support.slot().url, support.new)
  }

  /// ⟲ (review-r1 Q1) Two folders (a conflict): a read before install gets the OLD folder, which holds the
  /// data, and so does the launch that resolves the conflict. Both agree (MUST-4).
  func testAConflictKeepsTheOldFolderBeforeAndAfterTheLaunch() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")
    try DataFolderFixture.makeFolder(support.new)

    let early = support.slot().url
    let outcome = support.migration().run()

    XCTAssertEqual(early, support.old)
    XCTAssertEqual(outcome, DataFolderOutcome(row: .conflict(.bothPresent), folder: support.old))
  }

  /// ⟲ Before install, `url` creates nothing at either name.
  func testAReadBeforeInstallCreatesNothing() {
    let url = support.slot().url

    XCTAssertEqual(url, support.new)
    XCTAssertEqual(support.entry(support.old), .absent)
    XCTAssertEqual(support.entry(support.new), .absent)
  }

  /// ⟲ (MUST-4) A writer that reads `url` BEFORE the install and makes its folder there, then a move that
  /// defers: no new folder exists, so the next launch can still move the data.
  func testAReadBeforeInstallThenADeferredMoveLeavesNoNewFolder() throws {
    try DataFolderFixture.make(at: support.old, marker: "old")

    let early = support.slot().url
    // What `AgentLauncher.defaultDescriptorStore()` and the usage probes do with the folder they read.
    try FileManager.default.createDirectory(
      at: early.appendingPathComponent("usage-probe"), withIntermediateDirectories: true)
    let outcome = support.migration(otherAppRunning: true).run()

    XCTAssertEqual(outcome.row, .deferred(.otherAppRunning))
    XCTAssertEqual(support.entry(support.new), .absent, "a read before install made the new folder")
    XCTAssertEqual(support.migration().run().row, .migrate)
  }

  // MARK: - Install: set once

  /// ⟲ The first install counts, for the rest of the run: a later install, or a change on disk, does not
  /// move the folder.
  func testOnlyTheFirstInstallCounts() throws {
    let slot = support.slot()
    let resolved = support.base.appendingPathComponent("resolved", isDirectory: true)

    slot.install(.resolved(resolved))
    slot.install(.override(support.base.appendingPathComponent("later", isDirectory: true)))
    try DataFolderFixture.make(at: support.old, marker: "old")

    XCTAssertEqual(slot.url, resolved)
    XCTAssertFalse(slot.isOverridden)
  }

  func testAnInstalledOverrideIsAnOverride() {
    let slot = support.slot()
    let override = support.base.appendingPathComponent("override", isDirectory: true)

    slot.install(.override(override))

    XCTAssertEqual(slot.url, override)
    XCTAssertTrue(slot.isOverridden)
  }
}
