import Foundation
import XCTest

@testable import WorktreeCore

/// review-tabs (2026-10-01, last LOW), kept as a permanent test: what counts as inside a copy about to
/// be removed. Removing the copy deletes every entry in it, symlinks included, so a tab whose path
/// goes THROUGH a symlinked folder inside the copy counts as inside, wherever that folder points.
/// "." and ".." resolve lexically; case follows the volume; /var and /private/var are one place.
final class CopyUnsavedEditsEntryTests: XCTestCase {
  private var root: URL!
  private var copy: URL!
  private var outside: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("CopyEntry-\(UUID().uuidString)")
    copy = root.appendingPathComponent("Copy")
    outside = root.appendingPathComponent("outside")
    for folder in [copy!, outside!, copy.appendingPathComponent("sub")] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data("f".utf8).write(to: outside.appendingPathComponent("f.txt"))
    try Data("a".utf8).write(to: copy.appendingPathComponent("a.txt"))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func inside(_ path: String) -> Bool { !CopyUnsavedEdits.inside(copy.path, [path]).isEmpty }

  /// A symlinked FOLDER inside the copy pointing out: removing the copy deletes the link, so the tab's
  /// path goes too.
  func testAFileThroughASymlinkedFolderInsideTheCopyIsInside() throws {
    let linkDir = copy.appendingPathComponent("linkdir")
    try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: outside)

    XCTAssertTrue(inside(linkDir.appendingPathComponent("f.txt").path))
    XCTAssertTrue(inside(linkDir.appendingPathComponent("deeper/gone.txt").path))
  }

  /// The reverse: a symlinked folder OUTSIDE pointing into the copy. The tab's file is the copy's own
  /// file, so removing the copy deletes it.
  func testAFileThroughASymlinkedFolderOutsidePointingInIsInside() throws {
    let linkDir = root.appendingPathComponent("into-copy")
    try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: copy)

    XCTAssertTrue(inside(linkDir.appendingPathComponent("a.txt").path))
  }

  func testDotDotInsideStaysInside() {
    XCTAssertTrue(inside(copy.path + "/sub/../a.txt"))
  }

  func testDotDotEscapingIsNotInside() {
    XCTAssertFalse(inside(copy.path + "/../outside/f.txt"))
    XCTAssertFalse(inside(copy.path + "/sub/../.."))
  }

  func testCaseVariantsAndThePrivatePrefix() throws {
    try XCTSkipUnless(PathIdentity.isCaseInsensitiveVolume(at: root.path), "volume is case-sensitive")
    XCTAssertTrue(inside(root.appendingPathComponent("copy/a.txt").path))
    XCTAssertTrue(inside("/private" + copy.path + "/a.txt") || copy.path.hasPrefix("/private"))
    XCTAssertFalse(inside(root.appendingPathComponent("Copy2/a.txt").path))
    XCTAssertTrue(PathIdentity.removal(of: root.appendingPathComponent("copy").path, reaches: copy.path + "/a.txt"))
  }

  func testPathsNotOnDiskInsideAndOut() {
    XCTAssertTrue(inside(copy.path + "/gone/deeper/x.txt"))
    XCTAssertTrue(inside(copy.path.lowercased() + "/gone/x.txt"))
    XCTAssertFalse(inside(root.path + "/gone/x.txt"))
  }
}
