import Darwin
import XCTest

@testable import FileWorkspaceCore

/// R9's answers for a file gone from its path (owner ruling, 2026-10-02): Save Here Again puts it back,
/// Save As saves it elsewhere and the tab follows. The typed text is never lost: what fails writes
/// nothing and keeps the tab as it was. Real files.
final class EditorSaveAgainTests: XCTestCase {
  /// A BOM, CRLF breaks and no final break: the exact bytes must come back.
  private static let typed = "\u{FEFF}line one\r\nline two"

  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorSaveAgainTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func file(_ name: String, _ text: String, in folder: URL? = nil) throws -> URL {
    let url = (folder ?? tempDir).appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func folder(_ name: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  private func bytes(_ url: URL) throws -> [UInt8] {
    Array(try Data(contentsOf: url))
  }

  private func mode(_ url: URL) -> mode_t {
    var info = stat()
    XCTAssertEqual(stat(url.path, &info), 0)
    return info.st_mode & 0o7777
  }

  private func edited(_ url: URL, to text: String = typed) throws -> EditorBuffer {
    let buffer = try EditorBuffer.open(url: url)
    return try buffer.replacingBytes(in: 0..<buffer.snapshot.source.count, with: text).get()
  }

  private func listing(_ folder: URL? = nil) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: (folder ?? tempDir).path).sorted()
  }

  /// A new file's mode: 0666 less the umask.
  private func newFileMode() -> mode_t {
    let mask = umask(0)
    umask(mask)
    return 0o666 & ~mask
  }

  // MARK: - Save Here Again

  func testSaveHereAgainPutsTheFileBackWithItsExactBytesAndMode() throws {
    let url = try file("notes.md", "old\n")
    XCTAssertEqual(chmod(url.path, 0o640), 0)
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)

    guard case .saved(let saved) = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else {
      return XCTFail("not saved")
    }

    XCTAssertEqual(try bytes(url), Array(Self.typed.utf8))
    XCTAssertEqual(saved.url, url)
    XCTAssertFalse(saved.isDirty, "the tab's dot goes")
    XCTAssertEqual(mode(url), 0o640, "the mode it had when opened")
    XCTAssertEqual(try listing(), ["notes.md"], "no new file is left beside it")
  }

  /// After Save Here Again, the next ⌘S is a plain save: no question, no conflict.
  func testTheNextSaveAfterSaveHereAgainIsAPlainSave() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)
    guard case .saved(let saved) = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    let next = try saved.replacingBytes(in: 0..<saved.snapshot.source.count, with: "later").get()
    guard case .saved = try EditorBufferSaver().save(next) else { return XCTFail("not a plain save") }

    XCTAssertEqual(try bytes(url), Array("later".utf8))
  }

  func testSaveHereAgainWithTheFolderGoneWritesNothing() throws {
    let docs = try folder("docs")
    let url = try file("notes.md", "old\n", in: docs)
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: docs)

    XCTAssertEqual(try EditorBufferSaver().saveAgain(buffer, within: tempDir), .mustSaveElsewhere(.folderGone))

    XCTAssertFalse(FileManager.default.fileExists(atPath: docs.path), "the folder is not recreated")
    XCTAssertEqual(try listing(), [])
  }

  /// The file a link points to is put back; the link stays a link.
  func testSaveHereAgainThroughALinkPutsBackTheFileItPointsTo() throws {
    let target = try file("AGENTS.md", "old\n")
    let linked = tempDir.appendingPathComponent("CLAUDE.md")
    try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "AGENTS.md")
    let buffer = try edited(linked)
    try FileManager.default.removeItem(at: target)

    guard case .saved(let saved) = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path), "AGENTS.md")
    XCTAssertEqual(try bytes(target), Array(Self.typed.utf8))
    XCTAssertEqual(saved.url, linked, "the tab still holds the link")
  }

  /// Back meanwhile with the text the tab was opened with: the usual save writes over it.
  func testSaveHereAgainOnAFileThatIsBackUnchangedIsTheUsualSave() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)
    _ = try file("notes.md", "old\n")

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(try bytes(url), Array(Self.typed.utf8))
  }

  /// Back meanwhile with other text (an agent wrote it): never overwritten — the conflict banner shows.
  func testSaveHereAgainNeverOverwritesAFileThatIsBackChanged() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)
    _ = try file("notes.md", "the agent's\n")

    guard case .conflict = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not a conflict") }

    XCTAssertEqual(try bytes(url), Array("the agent's\n".utf8))
  }

  /// A file appears at the path while the new one is written: the new one never replaces it.
  func testSaveHereAgainNeverReplacesAFileThatAppearsWhileItWrites() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)
    var replacement = FileReplacement()
    let flush = replacement.sync
    replacement.sync = { descriptor in
      try? Data("the agent's\n".utf8).write(to: url)
      return flush(descriptor)
    }

    guard case .conflict = try EditorBufferSaver(replacement: replacement).saveAgain(buffer, within: tempDir) else {
      return XCTFail("not a conflict")
    }

    XCTAssertEqual(try bytes(url), Array("the agent's\n".utf8))
    XCTAssertEqual(try listing(), ["notes.md"], "the new file is removed")
  }

  /// Flushed before the rename, as every save is: a crash right after must not leave an empty file.
  func testSaveHereAgainFlushesTheNewBytesBeforeTheRename() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)
    let seen = Seen()
    var replacement = FileReplacement()
    let flush = replacement.sync
    replacement.sync = { descriptor in
      var info = stat()
      _ = fstat(descriptor, &info)
      seen.add("size \(info.st_size), at path \(FileManager.default.fileExists(atPath: url.path))")
      return flush(descriptor)
    }

    guard case .saved = try EditorBufferSaver(replacement: replacement).saveAgain(buffer, within: tempDir) else {
      return XCTFail("not saved")
    }

    XCTAssertEqual(seen.all, ["size \(Self.typed.utf8.count), at path false"])
  }

  func testAFailedFlushPutsNothingBack() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)
    var replacement = FileReplacement()
    replacement.sync = { _ in EIO }

    XCTAssertThrowsError(try EditorBufferSaver(replacement: replacement).saveAgain(buffer, within: tempDir))

    XCTAssertEqual(try listing(), [])
  }

  // MARK: - Save As

  func testSaveAsWritesANewFileAndTheTabFollowsItInPlace() throws {
    let a = try file("a.md", "old\n")
    let b = try file("b.md", "b\n")
    var tabs = EditorTabs().opening(try edited(a)).opening(try EditorBuffer.open(url: b))
    try FileManager.default.removeItem(at: a)
    let elsewhere = try folder("elsewhere").appendingPathComponent("c.md")

    tabs = try XCTUnwrap(tabs.savingAs(a, to: elsewhere, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(tabs.urls, [elsewhere, b], "same place in the strip")
    XCTAssertEqual(tabs.activeURL, b, "the active tab stays active")
    XCTAssertEqual(try bytes(elsewhere), Array(Self.typed.utf8))
    XCTAssertEqual(tabs.dirtyURLs, [], "the dot goes")
    XCTAssertFalse(FileManager.default.fileExists(atPath: a.path), "the old path is not written")
    XCTAssertEqual(mode(elsewhere), newFileMode())
  }

  func testSaveAsOfTheActiveTabKeepsItActive() throws {
    let a = try file("a.md", "old\n")
    var tabs = EditorTabs().opening(try edited(a))
    try FileManager.default.removeItem(at: a)
    let c = tempDir.appendingPathComponent("c.md")

    tabs = try XCTUnwrap(tabs.savingAs(a, to: c, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(tabs.activeURL, c)
    XCTAssertEqual(tabs.active.map(\.snapshot.source), Array(Self.typed.utf8))
  }

  /// The save panel's Replace was chosen: the file there is replaced, keeping its mode and tags.
  func testSaveAsOverAFileReplacesItAndKeepsItsModeAndTags() throws {
    let a = try file("a.md", "old\n")
    let tabs = EditorTabs().opening(try edited(a))
    try FileManager.default.removeItem(at: a)
    let there = try file("there.md", "there\n")
    XCTAssertEqual(chmod(there.path, 0o640), 0)
    try (there as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)

    let saved = try XCTUnwrap(tabs.savingAs(a, to: there, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(saved.urls, [there])
    XCTAssertEqual(try bytes(there), Array(Self.typed.utf8))
    XCTAssertEqual(mode(there), 0o640)
    XCTAssertEqual(try URL(fileURLWithPath: there.path).resourceValues(forKeys: [.tagNamesKey]).tagNames, ["Red"])
  }

  /// Two tabs would hold one file: refused, nothing written, nothing moved.
  func testSaveAsOntoAFileOpenInAnotherTabWritesNothing() throws {
    let a = try file("a.md", "old\n")
    let b = try file("b.md", "b\n")
    let tabs = EditorTabs().opening(try edited(a)).opening(try EditorBuffer.open(url: b))
    try FileManager.default.removeItem(at: a)

    XCTAssertThrowsError(try tabs.savingAs(a, to: b, within: tempDir, with: EditorBufferSaver())) { error in
      XCTAssertEqual(error as? SaveRefusal, .openInAnotherTab(b))
    }
    XCTAssertEqual(try bytes(b), Array("b\n".utf8))
    XCTAssertEqual(try listing(), ["b.md"])
  }

  /// The panel starts in the file's folder while it is there, else in the project's folder.
  func testSaveAsStartsInTheFilesFolderThenTheProjects() throws {
    let docs = try folder("docs")
    let url = docs.appendingPathComponent("notes.md")

    XCTAssertEqual(SaveAsFolder.start(for: url, projectRoot: tempDir), docs)
    try FileManager.default.removeItem(at: docs)
    XCTAssertEqual(SaveAsFolder.start(for: url, projectRoot: tempDir), tempDir)
    XCTAssertNil(SaveAsFolder.start(for: url, projectRoot: tempDir.appendingPathComponent("gone-project")))
  }

  /// A failed write throws, so the caller keeps the tab as it was: the text stays, unsaved.
  func testAFailedSaveAsThrows() throws {
    let a = try file("a.md", "old\n")
    let tabs = EditorTabs().opening(try edited(a))
    try FileManager.default.removeItem(at: a)
    let nowhere = tempDir.appendingPathComponent("no-such-folder/c.md")

    XCTAssertThrowsError(try tabs.savingAs(a, to: nowhere, within: tempDir, with: EditorBufferSaver()))
  }
}

/// What a test's injected step saw, in order.
private final class Seen: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []

  func add(_ item: String) {
    lock.withLock { items.append(item) }
  }

  var all: [String] {
    lock.withLock { items }
  }
}
