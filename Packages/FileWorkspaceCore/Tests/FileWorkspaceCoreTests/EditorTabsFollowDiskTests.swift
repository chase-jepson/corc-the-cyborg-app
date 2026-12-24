import XCTest

@testable import FileWorkspaceCore

final class EditorTabsFollowDiskTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorTabsFollowDiskTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func file(_ name: String, _ text: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func readDisk(_ url: URL) -> [UInt8]? {
    try? Array(Data(contentsOf: url))
  }

  private func text(of tabs: EditorTabs, _ url: URL) throws -> String {
    String(decoding: try XCTUnwrap(tabs.buffer(for: url)).snapshot.source, as: UTF8.self)
  }

  func testACleanTabWhoseFileChangedReloadsTheDiskBytes() throws {
    let url = try file("README.md", "# proj\n")
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    try Data("# proj\nEXTERNAL change by an agent\n".utf8).write(to: url)

    let followed = tabs.followingDisk(changedPaths: [tempDir], readDisk: readDisk)

    XCTAssertEqual(try text(of: followed, url), "# proj\nEXTERNAL change by an agent\n")
    XCTAssertFalse(followed.isDirty(url), "reloaded from disk, so still clean")
  }

  /// Its save meets the conflict banner, as before. The unsaved edits are never replaced.
  func testADirtyTabWhoseFileChangedIsLeftForTheConflictAtSave() throws {
    let url = try file("README.md", "# proj\n")
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
      .applyingEdit(from: url, text: "LOCAL # proj\n")
    try Data("# proj\nEXTERNAL\n".utf8).write(to: url)

    let followed = tabs.followingDisk(changedPaths: [tempDir], readDisk: readDisk)

    XCTAssertEqual(followed, tabs)
    guard case .conflict = try EditorBufferSaver().save(try XCTUnwrap(followed.active)) else {
      return XCTFail("the save must still raise the conflict")
    }
  }

  /// A touch, or the editor's own save: the bytes on disk are the bytes the tab already has.
  func testUnchangedBytesOnDiskLeaveTheTabAlone() throws {
    let url = try file("README.md", "# proj\n")
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)

    XCTAssertEqual(tabs.followingDisk(changedPaths: [tempDir], readDisk: readDisk), tabs)
  }

  /// Deleted or renamed on disk: the tab keeps its text; the missing-file handling applies.
  func testAFileGoneFromDiskLeavesTheTabAlone() throws {
    let url = try file("README.md", "# proj\n")
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    try FileManager.default.removeItem(at: url)

    XCTAssertEqual(tabs.followingDisk(changedPaths: [tempDir], readDisk: readDisk), tabs)
  }

  func testOnlyTheChangedCleanTabReloadsAndTheActiveTabStays() throws {
    let changed = try file("a.md", "a\n")
    let untouched = try file("b.md", "b\n")
    let tabs = EditorTabs()
      .opening(try EditorBuffer.open(url: changed))
      .opening(try EditorBuffer.open(url: untouched))
    try Data("a changed\n".utf8).write(to: changed)

    let followed = tabs.followingDisk(changedPaths: [tempDir], readDisk: readDisk)

    XCTAssertEqual(try text(of: followed, changed), "a changed\n")
    XCTAssertEqual(followed.buffer(for: untouched), tabs.buffer(for: untouched))
    XCTAssertEqual(followed.activeURL, untouched)
  }

  /// A build or git operation changes many files; only tabs whose file (or a folder above it) is in
  /// the event batch are read at all.
  func testOnlyTabsTouchedByTheEventBatchAreRead() throws {
    let changed = try file("a.md", "a\n")
    let other = try file("b.md", "b\n")
    let tabs = EditorTabs()
      .opening(try EditorBuffer.open(url: changed))
      .opening(try EditorBuffer.open(url: other))
    try Data("a changed\n".utf8).write(to: changed)
    try Data("b changed\n".utf8).write(to: other)
    var read: [String] = []

    let followed = tabs.followingDisk(changedPaths: [changed]) { url in
      read.append(url.lastPathComponent)
      return try? Array(Data(contentsOf: url))
    }

    XCTAssertEqual(read, ["a.md"])
    XCTAssertEqual(try text(of: followed, changed), "a changed\n")
    XCTAssertEqual(try text(of: followed, other), "b\n")
  }

  /// FSEvents may report only a folder when it coalesces events; tabs under it are read.
  func testAChangedFolderCoversTheTabsUnderIt() throws {
    let url = try file("README.md", "# proj\n")
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    try Data("# proj changed\n".utf8).write(to: url)

    let followed = tabs.followingDisk(changedPaths: [tempDir.resolvingSymlinksInPath()], readDisk: readDisk)

    XCTAssertEqual(try text(of: followed, url), "# proj changed\n")
  }

  func testFollowCandidatesSkipDirtyAndUntouchedTabs() throws {
    let clean = try file("clean.md", "c\n")
    let dirty = try file("dirty.md", "d\n")
    let untouched = try file("untouched.md", "u\n")
    let tabs = EditorTabs()
      .opening(try EditorBuffer.open(url: clean))
      .opening(try EditorBuffer.open(url: dirty))
      .opening(try EditorBuffer.open(url: untouched))
      .applyingEdit(from: dirty, text: "edited\n")

    XCTAssertEqual(tabs.followCandidates(touchedBy: [clean, dirty]).map(\.url), [clean])
  }

  /// The user typed while the file was being read off the main actor: the tab is dirty now, so the
  /// bytes read are not applied.
  func testReadBytesAreNotAppliedToATabThatTurnedDirty() throws {
    let url = try file("README.md", "# proj\n")
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
      .applyingEdit(from: url, text: "typed # proj\n")

    let picked = FollowCandidate(url: url, baseRevision: try XCTUnwrap(tabs.active).base.revision)

    let followed = tabs.followingDisk(reads: [picked: Array("EXTERNAL\n".utf8)])

    XCTAssertEqual(followed, tabs)
  }

  /// Picked clean, then the user typed and saved while its file was read: the bytes read predate
  /// that save, and applying them would revert it.
  func testReadBytesAreNotAppliedToATabSavedSinceItWasPicked() throws {
    let url = try file("README.md", "B0\n")
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    let picked = try XCTUnwrap(tabs.followCandidates(touchedBy: [url]).first)
    tabs = tabs.applyingEdit(from: url, text: "B0\nk\n")
    guard case .saved(let saved) = try EditorBufferSaver().save(try XCTUnwrap(tabs.active)) else {
      return XCTFail("save")
    }
    tabs = tabs.replacing(saved)

    let followed = tabs.followingDisk(reads: [picked: Array("B0\n".utf8)])

    XCTAssertEqual(followed, tabs)
  }

  /// FSEvents reports real paths; a tab opened through a symlink (like /var → /private/var) must still
  /// match the batch path of its file.
  func testATabOpenedThroughASymlinkMatchesTheRealPath() throws {
    let realDir = tempDir.appendingPathComponent("real", isDirectory: true)
    try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
    let alias = tempDir.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: realDir)
    try Data("x\n".utf8).write(to: realDir.appendingPathComponent("README.md"))
    let throughLink = alias.appendingPathComponent("README.md")
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: throughLink))

    let batchPath = realDir.resolvingSymlinksInPath().appendingPathComponent("README.md")

    XCTAssertEqual(tabs.followCandidates(touchedBy: [batchPath]).map(\.url), [throughLink])
  }
}
