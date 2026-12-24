import Darwin
import XCTest

@testable import FileWorkspaceCore

/// File ▸ Save As… (⇧⌘S, owner ruling R24, 2026-10-02): the active tab's text under a new name or in a
/// new place, through R9's Save As (`EditorTabs.savingAs`), and the tab follows the new file. The old
/// file stays as it was last saved: Save As never writes, moves or deletes it, so a read-only or locked
/// old file asks nothing, while another read-only file chosen in the panel is asked about first (R7).
/// The tab's own file, chosen again, is a Save (`SaveAsChoice`); a hard link to it is not. Real files.
final class EditorSaveAsCommandTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorSaveAsCommandTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    // A locked or read-only file would stop the clean-up.
    if let paths = FileManager.default.enumerator(atPath: tempDir.path) {
      for case let path as String in paths {
        let full = tempDir.appendingPathComponent(path).path
        chflags(full, 0)
        chmod(full, 0o755)
      }
    }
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

  private func text(_ url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8)
  }

  private func mode(_ url: URL) -> mode_t {
    var info = stat()
    XCTAssertEqual(stat(url.path, &info), 0)
    return info.st_mode & 0o7777
  }

  private func flags(_ url: URL) -> UInt32 {
    var info = stat()
    XCTAssertEqual(stat(url.path, &info), 0)
    return info.st_flags
  }

  /// `url` opened, then its whole text replaced with `text`: a tab with unsaved edits.
  private func edited(_ url: URL, to text: String) throws -> EditorBuffer {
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

  // MARK: - The old file

  /// Save As is not Rename: the old file keeps the text it was last saved with, and stays where it is.
  func testSaveAsLeavesTheOldFileAsItWasLastSaved() throws {
    let a = try file("a.md", "saved\n")
    let b = try file("b.md", "b\n")
    var tabs = EditorTabs().opening(try edited(a, to: "typed\n")).opening(try EditorBuffer.open(url: b))
      .activating(a)
    let c = tempDir.appendingPathComponent("c.md")

    tabs = try XCTUnwrap(tabs.savingAs(a, to: c, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(try text(a), "saved\n", "the old file is written")
    XCTAssertEqual(try text(c), "typed\n")
    XCTAssertEqual(tabs.urls, [c, b], "the tab follows the new file, in the same place")
    XCTAssertEqual(tabs.activeURL, c)
    XCTAssertEqual(tabs.dirtyURLs, [], "the dot goes")
    XCTAssertEqual(try listing(), ["a.md", "b.md", "c.md"], "the old file is moved or deleted")
  }

  /// A tab with no unsaved changes may be saved as a copy: the tab then shows the copy.
  func testSaveAsOfACleanTabWritesACopyAndTheTabFollowsIt() throws {
    let a = try file("a.md", "text\n")
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: a))
    let copy = try folder("copies").appendingPathComponent("a copy.md")

    tabs = try XCTUnwrap(tabs.savingAs(a, to: copy, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(tabs.urls, [copy])
    XCTAssertEqual(tabs.activeURL, copy)
    XCTAssertEqual(try text(copy), "text\n")
    XCTAssertEqual(try text(a), "text\n")
    XCTAssertEqual(mode(copy), newFileMode())
  }

  /// The old file is read-only: nothing asks, because nothing writes it. The copy is a new file, with a
  /// new file's mode, so it can be edited and saved.
  func testSaveAsOfAReadOnlyFileWritesAnEditableCopyAndLeavesItReadOnly() throws {
    let a = try file("a.md", "saved\n")
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))
    XCTAssertEqual(chmod(a.path, 0o444), 0)
    let c = tempDir.appendingPathComponent("c.md")

    let saved = try XCTUnwrap(tabs.savingAs(a, to: c, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(saved.urls, [c])
    XCTAssertEqual(try text(c), "typed\n")
    XCTAssertEqual(mode(c), newFileMode())
    XCTAssertEqual(try text(a), "saved\n")
    XCTAssertEqual(mode(a), 0o444)
  }

  /// The old file is locked: Save As still writes the copy, and the old file stays locked, as it was.
  func testSaveAsOfALockedFileWritesTheCopyAndLeavesItLocked() throws {
    let a = try file("a.md", "saved\n")
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))
    XCTAssertEqual(chflags(a.path, UInt32(UF_IMMUTABLE)), 0)
    let c = tempDir.appendingPathComponent("c.md")

    let saved = try XCTUnwrap(tabs.savingAs(a, to: c, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(saved.urls, [c])
    XCTAssertEqual(try text(c), "typed\n")
    XCTAssertEqual(try text(a), "saved\n")
    XCTAssertEqual(flags(a) & UInt32(UF_IMMUTABLE), UInt32(UF_IMMUTABLE))
  }

  // MARK: - The tab's own file

  /// The panel starts on the file's own name in its folder, so Save then Replace picks the tab's file.
  func testTheTabsOwnPathIsItsOwnFile() throws {
    let a = try file("a.md", "saved\n")

    XCTAssertTrue(SaveAsChoice.isOwnFile(a, ofTabAt: a))
    XCTAssertTrue(SaveAsChoice.isOwnFile(URL(fileURLWithPath: tempDir.path + "/./a.md"), ofTabAt: a))
  }

  /// On a case-insensitive volume (the default), "A.md" names the same file as "a.md".
  func testAnotherSpellingOfTheTabsFileIsItsOwnFile() throws {
    let a = try file("a.md", "saved\n")
    let spelling = tempDir.appendingPathComponent("A.md")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: spelling.path), "the temporary folder is case-sensitive")

    XCTAssertTrue(SaveAsChoice.isOwnFile(spelling, ofTabAt: a))
  }

  /// A link to the tab's file, or the file a tab opened through a link shows: one file.
  func testALinkAndTheFileItPointsToAreOneFile() throws {
    let a = try file("a.md", "saved\n")
    let link = tempDir.appendingPathComponent("link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)

    XCTAssertTrue(SaveAsChoice.isOwnFile(link, ofTabAt: a))
    XCTAssertTrue(SaveAsChoice.isOwnFile(a, ofTabAt: link))
  }

  func testAnotherFileOrANewNameIsNotTheTabsOwnFile() throws {
    let a = try file("a.md", "saved\n")
    let b = try file("b.md", "saved\n")

    XCTAssertFalse(SaveAsChoice.isOwnFile(b, ofTabAt: a), "another file with the same text")
    XCTAssertFalse(SaveAsChoice.isOwnFile(tempDir.appendingPathComponent("c.md"), ofTabAt: a))
  }

  /// With the file gone, its path is a new file for Save As to write, as R9's Save As always did.
  func testTheTabsPathIsNotItsOwnFileOnceTheFileIsGone() throws {
    let a = try file("a.md", "saved\n")
    try FileManager.default.removeItem(at: a)

    XCTAssertFalse(SaveAsChoice.isOwnFile(a, ofTabAt: a))
  }

  /// review-saveas LOW-1: a hard link is another name with the same bytes, so choosing it is choosing
  /// another file. The save's rename gives that name a file of its own: the tab's file keeps its text,
  /// and the tab follows the name chosen.
  func testAHardLinkToTheTabsFileIsAnotherFile() throws {
    let a = try file("a.md", "saved\n")
    let b = tempDir.appendingPathComponent("b.md")
    try FileManager.default.linkItem(at: a, to: b)
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))

    XCTAssertFalse(SaveAsChoice.isOwnFile(b, ofTabAt: a))
    XCTAssertFalse(SaveAsChoice.isOwnFile(a, ofTabAt: b))
    let saved = try XCTUnwrap(tabs.savingAs(a, to: b, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(saved.urls, [b])
    XCTAssertEqual(try text(b), "typed\n")
    XCTAssertEqual(try text(a), "saved\n", "the tab's file is written through the link")
  }

  /// With a hard link there, the tab's own name — spelled another way, or through a symbolic link — is
  /// still its own file.
  func testWithAHardLinkThereTheTabsOwnNameIsStillItsOwnFile() throws {
    let a = try file("a.md", "saved\n")
    try FileManager.default.linkItem(at: a, to: tempDir.appendingPathComponent("b.md"))
    let link = tempDir.appendingPathComponent("link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)

    XCTAssertTrue(SaveAsChoice.isOwnFile(a, ofTabAt: a))
    XCTAssertTrue(SaveAsChoice.isOwnFile(URL(fileURLWithPath: tempDir.path + "/./a.md"), ofTabAt: a))
    XCTAssertTrue(SaveAsChoice.isOwnFile(link, ofTabAt: a))
    XCTAssertTrue(SaveAsChoice.isOwnFile(a, ofTabAt: link))
    let spelling = tempDir.appendingPathComponent("A.md")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: spelling.path), "the temporary folder is case-sensitive")
    XCTAssertTrue(SaveAsChoice.isOwnFile(spelling, ofTabAt: a))
  }

  /// review-saveas: realpath failed though the file is there. The tab's own file is assumed: the App
  /// then saves it as ⌘S does, which checks for a change on disk, where "another file" would send Save
  /// As's replace at the tab's own file with no check.
  func testWhenRealpathFailsTheTabsOwnFileIsAssumed() throws {
    let a = try file("a.md", "saved\n")
    let b = tempDir.appendingPathComponent("b.md")
    try FileManager.default.linkItem(at: a, to: b)
    let failing: (URL) -> String? = { _ in nil }
    let failingForB: (URL) -> String? = { $0 == b ? nil : LinkChain.realPath($0) }

    XCTAssertTrue(SaveAsChoice.isOwnFile(a, ofTabAt: a, realPath: failing))
    XCTAssertTrue(SaveAsChoice.isOwnFile(b, ofTabAt: a, realPath: failing))
    XCTAssertTrue(SaveAsChoice.isOwnFile(b, ofTabAt: a, realPath: failingForB))
    XCTAssertFalse(SaveAsChoice.isOwnFile(b, ofTabAt: a, realPath: LinkChain.realPath), "the real realpath")
  }

  // MARK: - Another file that is read-only (R7)

  /// review-saveas LOW-2: the panel's Replace chose another file, and it is read-only. Save As asks
  /// first, as ⌘S does (R7), and writes nothing until the user answers.
  func testSaveAsOverAnotherReadOnlyFileAsksFirstAndWritesNothing() throws {
    let a = try file("a.md", "saved\n")
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))
    let b = try file("b.md", "theirs\n")
    XCTAssertEqual(chmod(b.path, 0o444), 0)

    let result = try tabs.savingAs(a, to: b, within: tempDir, with: EditorBufferSaver())

    XCTAssertEqual(result, .mustAsk(.replacingReadOnly))
    XCTAssertEqual(try text(b), "theirs\n")
    XCTAssertEqual(mode(b), 0o444)
    XCTAssertEqual(try text(a), "saved\n")
    XCTAssertEqual(try listing(), ["a.md", "b.md"], "a temporary file was left behind")
  }

  /// Overwrite writes it, and it keeps its mode: read-only stays read-only, as with R7's Overwrite.
  func testOverwriteSavesAsOverAReadOnlyFileAndItKeepsItsMode() throws {
    let a = try file("a.md", "saved\n")
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))
    let b = try file("b.md", "theirs\n")
    XCTAssertEqual(chmod(b.path, 0o444), 0)

    let result = try tabs.savingAs(a, to: b, within: tempDir, with: EditorBufferSaver(), overwritingReadOnly: true)

    let saved = try XCTUnwrap(result.savedTabs)
    XCTAssertEqual(saved.urls, [b])
    XCTAssertEqual(saved.dirtyURLs, [])
    XCTAssertEqual(try text(b), "typed\n")
    XCTAssertEqual(mode(b), 0o444)
    XCTAssertEqual(try text(a), "saved\n")
  }

  /// Through a link inside the project, the read-only file it points to is the one asked about.
  func testSaveAsOverALinkToAReadOnlyFileAsksFirst() throws {
    let a = try file("a.md", "saved\n")
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))
    let target = try file("AGENTS.md", "theirs\n")
    XCTAssertEqual(chmod(target.path, 0o444), 0)
    let link = tempDir.appendingPathComponent("CLAUDE.md")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "AGENTS.md")

    XCTAssertEqual(
      try tabs.savingAs(a, to: link, within: tempDir, with: EditorBufferSaver()), .mustAsk(.replacingReadOnly))
    XCTAssertEqual(try text(target), "theirs\n")
  }

  /// review-saveas LOW-2b: a file the user can neither write nor read (mode 0000, or a root-owned 0600
  /// left by a sudo run) in a folder they can write is asked about too. ⌘S's verdict skips the question
  /// there because its own read fails first; Save As never reads the file, so its replace would go
  /// through. Overwrite then writes it, and it keeps its mode.
  func testSaveAsOverAFileTheUserCantReadOrWriteAsksFirst() throws {
    let a = try file("a.md", "saved\n")
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))
    let b = try file("b.md", "theirs\n")
    XCTAssertEqual(chmod(b.path, 0), 0)

    XCTAssertEqual(
      try tabs.savingAs(a, to: b, within: tempDir, with: EditorBufferSaver()), .mustAsk(.replacingReadOnly))
    XCTAssertEqual(mode(b), 0)
    XCTAssertEqual(try listing(), ["a.md", "b.md"], "a temporary file was left behind")
    XCTAssertEqual(chmod(b.path, 0o600), 0)
    XCTAssertEqual(try text(b), "theirs\n", "written before the user answered")
    XCTAssertEqual(chmod(b.path, 0), 0)

    let saved = try tabs.savingAs(a, to: b, within: tempDir, with: EditorBufferSaver(), overwritingReadOnly: true)
    XCTAssertEqual(try XCTUnwrap(saved.savedTabs).urls, [b])
    XCTAssertEqual(mode(b), 0)
    XCTAssertEqual(chmod(b.path, 0o600), 0)
    XCTAssertEqual(try text(b), "typed\n")
  }

  /// A locked file chosen in the panel stays refused, even with Overwrite.
  func testALockedFileChosenInThePanelIsRefusedEvenWithOverwrite() throws {
    let a = try file("a.md", "saved\n")
    let tabs = EditorTabs().opening(try edited(a, to: "typed\n"))
    let b = try file("b.md", "locked\n")
    XCTAssertEqual(chflags(b.path, UInt32(UF_IMMUTABLE)), 0)

    for overwriting in [false, true] {
      XCTAssertThrowsError(
        try tabs.savingAs(a, to: b, within: tempDir, with: EditorBufferSaver(), overwritingReadOnly: overwriting)
      ) { error in
        XCTAssertEqual(error as? SaveRefusal, .locked(b))
      }
    }
    XCTAssertEqual(try text(b), "locked\n")
  }
}

extension SaveAsResult where Saved == EditorTabs {
  /// The tabs after a Save As that wrote; nil when it asks first.
  var savedTabs: EditorTabs? {
    guard case .saved(let tabs) = self else { return nil }
    return tabs
  }
}
