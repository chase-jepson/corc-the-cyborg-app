import Darwin
import XCTest

@testable import FileWorkspaceCore

/// ⌘S asks first about a read-only file (R7) and a file gone from its path (R9), and refuses a locked
/// one, writing nothing until the user answers (owner rulings, 2026-10-02). Real files.
final class EditorSaveAskFirstTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorSaveAskFirstTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    // A locked file, a read-only file or a closed folder would stop the clean-up.
    if let paths = FileManager.default.enumerator(atPath: tempDir.path) {
      for case let path as String in paths {
        let full = tempDir.appendingPathComponent(path).path
        chflags(full, 0)
        chmod(full, 0o755)
      }
    }
    chmod(tempDir.path, 0o755)
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func file(_ name: String, _ text: String, in folder: URL? = nil) throws -> URL {
    let url = (folder ?? tempDir).appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func text(_ url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8)
  }

  private func mode(_ url: URL) -> mode_t {
    var info = stat()
    XCTAssertEqual(stat(url.path, &info), 0)
    return info.st_mode & 0o7777
  }

  /// `url` opened, then its whole text replaced with `text`: a tab with unsaved edits.
  private func edited(_ url: URL, to text: String) throws -> EditorBuffer {
    let buffer = try EditorBuffer.open(url: url)
    return try buffer.replacingBytes(in: 0..<buffer.snapshot.source.count, with: text).get()
  }

  // MARK: - Read-only (R7)

  func testAReadOnlyFileIsAskedAboutAndNothingIsWritten() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url, to: "new\n")
    XCTAssertEqual(chmod(url.path, 0o444), 0)

    XCTAssertEqual(try EditorBufferSaver().save(buffer), .mustAsk(.readOnly))

    XCTAssertEqual(try text(url), "old\n")
    XCTAssertEqual(mode(url), 0o444)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), ["notes.md"])
  }

  func testOverwriteSavesAReadOnlyFileAndItStaysReadOnly() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url, to: "new\n")
    XCTAssertEqual(chmod(url.path, 0o444), 0)

    guard case .saved(let saved) = try EditorBufferSaver().save(buffer, overwritingReadOnly: true) else {
      return XCTFail("not saved")
    }

    XCTAssertEqual(try text(url), "new\n")
    XCTAssertEqual(mode(url), 0o444)
    XCTAssertFalse(saved.isDirty)
  }

  func testAWritableFileIsSavedWithoutAsking() throws {
    let url = try file("notes.md", "old\n")

    guard case .saved = try EditorBufferSaver().save(edited(url, to: "new\n")) else { return XCTFail("not saved") }

    XCTAssertEqual(try text(url), "new\n")
  }

  /// The question is about the file the save writes: the one the link points to.
  func testALinkToAReadOnlyFileIsAskedAbout() throws {
    let target = try file("AGENTS.md", "old\n")
    let linked = tempDir.appendingPathComponent("CLAUDE.md")
    try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "AGENTS.md")
    let buffer = try edited(linked, to: "new\n")
    XCTAssertEqual(chmod(target.path, 0o444), 0)

    XCTAssertEqual(try EditorBufferSaver().save(buffer), .mustAsk(.readOnly))
    guard case .saved = try EditorBufferSaver().save(buffer, overwritingReadOnly: true) else {
      return XCTFail("not saved")
    }

    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path), "AGENTS.md")
    XCTAssertEqual(try text(target), "new\n")
    XCTAssertEqual(mode(target), 0o444)
  }

  /// The folder refuses the rename a save ends with: asking would only lead to that error.
  func testAReadOnlyFileInAClosedFolderIsNotAskedAboutAndTheSaveFails() throws {
    let folder = tempDir.appendingPathComponent("closed", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let url = try file("notes.md", "old\n", in: folder)
    let buffer = try edited(url, to: "new\n")
    XCTAssertEqual(chmod(url.path, 0o444), 0)
    XCTAssertEqual(chmod(folder.path, 0o555), 0)

    XCTAssertThrowsError(try EditorBufferSaver().save(buffer)) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
    }
    XCTAssertEqual(try text(url), "old\n")
  }

  // MARK: - Locked

  func testALockedFileIsRefusedEvenWithOverwriteAndKeepsItsText() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url, to: "new\n")
    XCTAssertEqual(chflags(url.path, UInt32(UF_IMMUTABLE)), 0)

    for overwriting in [false, true] {
      XCTAssertThrowsError(try EditorBufferSaver().save(buffer, overwritingReadOnly: overwriting)) { error in
        XCTAssertEqual(error as? SaveRefusal, .locked(url))
      }
    }
    XCTAssertEqual(try text(url), "old\n")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), ["notes.md"])
  }

  // MARK: - Gone (R9)

  func testAFileDeletedSinceItOpenedIsAskedAboutAndNotRecreated() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url, to: "new\n")
    try FileManager.default.removeItem(at: url)

    XCTAssertEqual(try EditorBufferSaver().save(buffer), .mustAsk(.missing(isFolderThere: true)))

    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), [])
  }

  func testAFileWhoseFolderIsGoneIsAskedAboutWithTheFolderGone() throws {
    let folder = tempDir.appendingPathComponent("docs", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let url = try file("notes.md", "old\n", in: folder)
    let buffer = try edited(url, to: "new\n")
    try FileManager.default.moveItem(at: folder, to: tempDir.appendingPathComponent("docs-moved"))

    XCTAssertEqual(try EditorBufferSaver().save(buffer), .mustAsk(.missing(isFolderThere: false)))

    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the folder is not recreated")
    XCTAssertEqual(try text(tempDir.appendingPathComponent("docs-moved/notes.md")), "old\n")
  }

  /// The file a link points to is gone; the link is still there.
  func testALinkWhoseFileIsGoneIsAskedAbout() throws {
    let target = try file("AGENTS.md", "old\n")
    let linked = tempDir.appendingPathComponent("CLAUDE.md")
    try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "AGENTS.md")
    let buffer = try edited(linked, to: "new\n")
    try FileManager.default.removeItem(at: target)

    XCTAssertEqual(try EditorBufferSaver().save(buffer), .mustAsk(.missing(isFolderThere: true)))
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
  }
}
