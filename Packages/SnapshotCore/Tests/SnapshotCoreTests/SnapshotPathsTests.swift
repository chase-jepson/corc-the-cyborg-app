import Foundation
import XCTest

@testable import SnapshotCore

/// The guard judges paths where the disk resolves them: a symlinked home once let a run write its
/// fixture and Application Support outside the run folder.
final class SnapshotPathsTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: SnapshotPaths.resolved(NSTemporaryDirectory()))
      .appendingPathComponent("snapshot-paths-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  func testASymlinkIsFollowed() throws {
    let target = folder.appendingPathComponent("target", isDirectory: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let link = folder.appendingPathComponent("home")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    XCTAssertEqual(SnapshotPaths.resolved(link.path), target.path)
    XCTAssertEqual(SnapshotPaths.resolved(link.path + "/Library/Application Support"), target.path + "/Library/Application Support")
    XCTAssertTrue(SnapshotPaths.isSymlink(link.path))
    XCTAssertFalse(SnapshotPaths.isSymlink(target.path))
  }

  func testAMissingTailIsKeptAfterTheDeepestRealFolder() {
    XCTAssertEqual(SnapshotPaths.resolved(folder.path + "/prefs/dev.commandos.snapshot"), folder.path + "/prefs/dev.commandos.snapshot")
  }

  func testTheTmpAliasResolves() {
    XCTAssertEqual(SnapshotPaths.resolved("/tmp"), "/private/tmp")
  }

  func testTheAccountHomeIsTheUsersRealHome() throws {
    XCTAssertEqual(try XCTUnwrap(SnapshotPaths.accountHome()), FileManager.default.homeDirectoryForCurrentUser.path)
  }
}
