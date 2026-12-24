import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// Rename… and drag-move of an open file used to close its tab and reopen it from disk, silently
/// dropping unsaved edits. The tab now follows the file: same buffer, same unsaved edits, and the next
/// save writes to the new path with no false "changed on disk". Real files in a temp folder.
final class EditorTabsRetargetTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorTabsRetargetTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testRenamingADirtyFileKeepsItsEditsAndSavesToTheNewName() throws {
    let dirty = try edited("a.txt", "A", to: "A edited")
    let renamed = tempDir.appendingPathComponent("b.txt")
    try FileManager.default.moveItem(at: dirty.url, to: renamed)

    let tabs = EditorTabs().opening(dirty).retargeting(movedFrom: dirty.url, to: renamed)

    XCTAssertEqual(tabs.urls, [renamed])
    XCTAssertEqual(tabs.activeURL, renamed)
    XCTAssertEqual(tabs.dirtyURLs, [renamed], "the unsaved edit is still there")
    try assertSaves(tabs, url: renamed, text: "A edited")
    XCTAssertFalse(FileManager.default.fileExists(atPath: dirty.url.path))
  }

  func testMovingADirtyFileIntoAFolderKeepsItsEdits() throws {
    let dirty = try edited("a.txt", "A", to: "A edited")
    let folder = tempDir.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let moved = folder.appendingPathComponent("a.txt")
    try FileManager.default.moveItem(at: dirty.url, to: moved)

    let tabs = EditorTabs().opening(dirty).retargeting(movedFrom: dirty.url, to: moved)

    XCTAssertEqual(tabs.dirtyURLs, [moved])
    try assertSaves(tabs, url: moved, text: "A edited")
  }

  func testRenamingACleanFileMovesItsTab() throws {
    let clean = try EditorBuffer.open(url: writeFile("a.txt", "A"))
    let renamed = tempDir.appendingPathComponent("b.txt")
    try FileManager.default.moveItem(at: clean.url, to: renamed)

    let tabs = EditorTabs().opening(clean).retargeting(movedFrom: clean.url, to: renamed)

    XCTAssertEqual(tabs.urls, [renamed])
    XCTAssertEqual(tabs.dirtyURLs, [])
  }

  /// Renaming a folder carries every open file inside it, dirty ones included; a sibling whose name
  /// only starts the same ("dir-other") is not inside it.
  func testRenamingAFolderCarriesTheOpenDirtyFileInside() throws {
    let folder = tempDir.appendingPathComponent("dir", isDirectory: true)
    let sibling = tempDir.appendingPathComponent("dir-other", isDirectory: true)
    try [folder, sibling].forEach { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    let inside = try edited("dir/x.txt", "X", to: "X edited")
    let outside = try EditorBuffer.open(url: writeFile("dir-other/y.txt", "Y"))
    let renamedFolder = tempDir.appendingPathComponent("dir2", isDirectory: true)
    try FileManager.default.moveItem(at: folder, to: renamedFolder)

    let tabs = EditorTabs().opening(inside).opening(outside).retargeting(movedFrom: folder, to: renamedFolder)

    let movedInside = renamedFolder.appendingPathComponent("x.txt")
    XCTAssertEqual(tabs.urls, [movedInside, outside.url])
    XCTAssertEqual(tabs.activeURL, outside.url, "the active tab was not in the folder")
    XCTAssertEqual(tabs.dirtyURLs, [movedInside])
    try assertSaves(tabs, url: movedInside, text: "X edited")
  }

  // MARK: - Fixture

  private func assertSaves(_ tabs: EditorTabs, url: URL, text: String, line: UInt = #line) throws {
    let buffer = try XCTUnwrap(tabs.buffer(for: url), line: line)
    guard case .saved = try EditorBufferSaver().save(buffer) else {
      return XCTFail("the save was refused (a false \"changed on disk\")", line: line)
    }
    XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), text, line: line)
  }

  private func writeFile(_ name: String, _ text: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func edited(_ name: String, _ original: String, to text: String) throws -> EditorBuffer {
    let buffer = try EditorBuffer.open(url: writeFile(name, original))
    return try buffer.replacingFullText(from: buffer.url, with: text).get()
  }
}
