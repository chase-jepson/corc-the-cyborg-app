import Foundation
import XCTest

@testable import WorktreeCore

/// A copy holding a file with unsaved editor edits is never removed (its edits would have nowhere to
/// go). review-tabs L2: "inside" must ignore case where the volume does (this Mac has both a Projects
/// and a projects spelling in use) and see through symlinks.
final class CopyUnsavedEditsTests: XCTestCase {
  private var scratch: URL!

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: PathIdentity.canonical(FileManager.default.temporaryDirectory.path))
      .appendingPathComponent("CopyUnsavedEditsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: scratch.appendingPathComponent("Projects/app.worktrees/copy"), withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: scratch)
  }

  func testAFileSpelledInAnotherCaseIsInsideOnACaseInsensitiveVolume() throws {
    try XCTSkipUnless(PathIdentity.isCaseInsensitiveVolume(at: scratch.path), "volume is case-sensitive")
    let copy = scratch.appendingPathComponent("Projects/app.worktrees/copy").path
    let tab = scratch.appendingPathComponent("projects/app.worktrees/copy/Sources/a.swift").path

    XCTAssertEqual(CopyUnsavedEdits.inside(copy, [tab]), [tab])
  }

  func testAFileReachedThroughASymlinkIsInside() throws {
    let link = scratch.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(
      at: link, withDestinationURL: scratch.appendingPathComponent("Projects/app.worktrees"))
    let copy = scratch.appendingPathComponent("Projects/app.worktrees/copy").path
    let tab = link.appendingPathComponent("copy/README.md").path

    XCTAssertEqual(CopyUnsavedEdits.inside(copy, [tab]), [tab])
    XCTAssertEqual(CopyUnsavedEdits.inside("/tmp", ["/private/tmp/x/a.txt"]), ["/private/tmp/x/a.txt"])
  }

  /// review-tabs follow-up T1: a tab on a symlink inside the copy that points OUTSIDE it. Removing the
  /// copy deletes the link — the tab's path — so it counts as inside.
  func testASymlinkedFileInsideTheCopyCountsAsInside() throws {
    let copy = scratch.appendingPathComponent("Projects/app.worktrees/copy")
    let outside = scratch.appendingPathComponent("outside.txt")
    try Data("o".utf8).write(to: outside)
    let link = copy.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

    XCTAssertEqual(CopyUnsavedEdits.inside(copy.path, [link.path]), [link.path])
  }

  /// The other way round: a link OUTSIDE the copy that points into it. The link survives the removal
  /// but dangles, so the tab's edits could no longer be saved: it counts as inside.
  func testASymlinkOutsideTheCopyPointingIntoItCountsAsInside() throws {
    let copy = scratch.appendingPathComponent("Projects/app.worktrees/copy")
    try Data("i".utf8).write(to: copy.appendingPathComponent("inner.txt"))
    let link = scratch.appendingPathComponent("into-copy.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: copy.appendingPathComponent("inner.txt"))

    XCTAssertEqual(CopyUnsavedEdits.inside(copy.path, [link.path]), [link.path])
  }

  /// review-tabs follow-up: a file spelled in another case and under the /var or /tmp symlink spelling.
  func testAFileInsideInAnotherCaseUnderTheSymlinkedTempPathIsInside() throws {
    try XCTSkipUnless(PathIdentity.isCaseInsensitiveVolume(at: scratch.path), "volume is case-sensitive")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CopyUnsavedEdits-\(UUID().uuidString)")
    let copy = root.appendingPathComponent("Copy")
    try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("a".utf8).write(to: copy.appendingPathComponent("a.txt"))
    let lower = root.appendingPathComponent("copy/a.txt").path

    XCTAssertEqual(CopyUnsavedEdits.inside(copy.path, [lower]), [lower])
    XCTAssertEqual(CopyUnsavedEdits.inside(copy.path, [root.appendingPathComponent("Copy2/a.txt").path]), [])
  }

  /// ⟲ The Worktrees refusal says how each held file reaches the copy. A path that goes through the
  /// copy's own folder is inside it, wherever a link inside points and however the folders above are
  /// spelled. A link outside the copy (to a file, a folder in it, or the copy itself) points into it.
  func testReachTellsAFileInsideFromALinkOutsidePointingIn() throws {
    let fm = FileManager.default
    let copy = scratch.appendingPathComponent("Projects/app.worktrees/copy")
    try fm.createDirectory(at: copy.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try Data("i".utf8).write(to: copy.appendingPathComponent("inner.txt"))
    let outside = scratch.appendingPathComponent("outside.txt")
    try Data("o".utf8).write(to: outside)
    let linkOut = copy.appendingPathComponent("link-out.txt")
    try fm.createSymbolicLink(at: linkOut, withDestinationURL: outside)
    let above = scratch.appendingPathComponent("above")
    try fm.createSymbolicLink(at: above, withDestinationURL: scratch.appendingPathComponent("Projects/app.worktrees"))
    let fileLink = scratch.appendingPathComponent("into-copy.txt")
    try fm.createSymbolicLink(at: fileLink, withDestinationURL: copy.appendingPathComponent("inner.txt"))
    let folderLink = scratch.appendingPathComponent("into-sub")
    try fm.createSymbolicLink(at: folderLink, withDestinationURL: copy.appendingPathComponent("sub"))
    let copyLink = scratch.appendingPathComponent("copy-link")
    try fm.createSymbolicLink(at: copyLink, withDestinationURL: copy)

    func reach(_ url: URL) -> CopyUnsavedEdits.Reach? { CopyUnsavedEdits.reach(of: url.path, into: copy.path) }
    XCTAssertEqual(reach(copy.appendingPathComponent("inner.txt")), .inside)
    XCTAssertEqual(reach(copy.appendingPathComponent("sub/new.swift")), .inside)
    XCTAssertEqual(reach(linkOut), .inside, "a link inside pointing out is deleted with the copy")
    XCTAssertEqual(reach(above.appendingPathComponent("copy/inner.txt")), .inside, "a link above the copy")
    XCTAssertEqual(reach(fileLink), .pointsIn)
    XCTAssertEqual(reach(folderLink.appendingPathComponent("a.swift")), .pointsIn)
    XCTAssertEqual(reach(copyLink.appendingPathComponent("inner.txt")), .pointsIn)
    XCTAssertNil(reach(outside))
    if PathIdentity.isCaseInsensitiveVolume(at: scratch.path) {
      XCTAssertEqual(reach(scratch.appendingPathComponent("projects/app.worktrees/copy/inner.txt")), .inside)
    }
  }

  func testASiblingFolderOrAnotherProjectIsNotInside() {
    let copy = scratch.appendingPathComponent("Projects/app.worktrees/copy").path
    let sibling = scratch.appendingPathComponent("Projects/app.worktrees/copy-2/a.swift").path
    let elsewhere = scratch.appendingPathComponent("Projects/app/a.swift").path

    XCTAssertEqual(CopyUnsavedEdits.inside(copy, [sibling, elsewhere]), [])
  }
}
