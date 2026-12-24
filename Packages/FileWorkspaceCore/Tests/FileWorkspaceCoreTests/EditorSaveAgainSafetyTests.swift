import Darwin
import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// review-saveux (2026-10-02): Save Here Again and Save As never write the user's text somewhere they
/// did not choose, never replace a file that appears, work on a volume that can't rename exclusively,
/// and give a gone file back its mode. Real files.
final class EditorSaveAgainSafetyTests: XCTestCase {
  private static let typed = "typed\n"

  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorSaveAgainSafetyTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    // A locked file would stop the clean-up.
    if let paths = FileManager.default.enumerator(atPath: tempDir.path) {
      for case let path as String in paths {
        lchflags(tempDir.appendingPathComponent(path).path, 0)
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

  private func link(_ url: URL, to destination: String) throws {
    try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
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

  /// `url`'s open file, edited, and then deleted: a tab whose file is gone.
  private func goneTab(_ url: URL) throws -> EditorBuffer {
    let buffer = try edited(url)
    try FileManager.default.removeItem(at: url)
    return buffer
  }

  // MARK: - Out of the project (MED-1)

  /// An agent replaced the file with a link out of the project: Save Here Again writes nothing there,
  /// and goes to Save As.
  func testSaveHereAgainNeverFollowsALinkOutOfTheProject() throws {
    let project = try folder("project")
    let outside = try folder("outside")
    let url = try file("notes.md", "old\n", in: project)
    let buffer = try goneTab(url)
    try link(url, to: "../outside/evil.plist")

    XCTAssertEqual(try EditorBufferSaver().saveAgain(buffer, within: project), .mustSaveElsewhere(.outsideProject))

    XCTAssertEqual(try listing(outside), [], "nothing written out of the project")
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: url.path), "../outside/evil.plist")
  }

  /// A folder on the way became a link out of the project.
  func testSaveHereAgainNeverWritesThroughAFolderLinkedOutOfTheProject() throws {
    let project = try folder("project")
    let outside = try folder("outside")
    let docs = project.appendingPathComponent("docs", isDirectory: true)
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
    let buffer = try goneTab(try file("notes.md", "old\n", in: docs))
    try FileManager.default.removeItem(at: docs)
    try link(docs, to: "../outside")

    XCTAssertEqual(try EditorBufferSaver().saveAgain(buffer, within: project), .mustSaveElsewhere(.outsideProject))

    XCTAssertEqual(try listing(outside), [])
  }

  /// Inside the project a link's file still comes back (CLAUDE.md -> AGENTS.md), through a folder too.
  func testSaveHereAgainFollowsALinkThatStaysInTheProject() throws {
    let project = try folder("project")
    let docs = project.appendingPathComponent("docs", isDirectory: true)
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
    let target = try file("AGENTS.md", "old\n", in: docs)
    let linked = project.appendingPathComponent("CLAUDE.md")
    try link(linked, to: "docs/AGENTS.md")
    let buffer = try edited(linked)
    try FileManager.default.removeItem(at: target)

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: project) else { return XCTFail("not saved") }

    XCTAssertEqual(try bytes(target), Array(Self.typed.utf8))
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path), "docs/AGENTS.md")
  }

  // MARK: - A volume that can't rename exclusively (MED-2)

  /// exFAT answers ENOTSUP: the name is claimed with a new empty file first, then the new file renamed
  /// over it.
  func testOnAVolumeThatCantRenameExclusivelySaveHereAgainStillPutsTheFileBack() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try goneTab(url)
    var replacement = FileReplacement()
    replacement.renameExclusive = { _, _ in ENOTSUP }

    guard case .saved = try EditorBufferSaver(replacement: replacement).saveAgain(buffer, within: tempDir) else {
      return XCTFail("not saved")
    }

    XCTAssertEqual(try bytes(url), Array(Self.typed.utf8))
    XCTAssertEqual(try listing(), ["notes.md"], "no new file is left beside it")
  }

  /// There too, a file that appears while the new one is written is never replaced.
  func testOnAVolumeThatCantRenameExclusivelyAFileThatAppearsIsNeverReplaced() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try goneTab(url)
    var replacement = FileReplacement()
    replacement.renameExclusive = { _, _ in ENOTSUP }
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

  // MARK: - Save As

  /// M16: a file appears at the chosen name while the new one is written. It is never replaced; the Save
  /// As throws, so the tab keeps its old file and its edits.
  func testSaveAsNeverReplacesAFileThatAppearsWhileItWrites() throws {
    let a = try file("a.md", "old\n")
    let tabs = EditorTabs().opening(try goneTab(a))
    let chosen = tempDir.appendingPathComponent("c.md")
    var replacement = FileReplacement()
    let flush = replacement.sync
    replacement.sync = { descriptor in
      try? Data("the agent's\n".utf8).write(to: chosen)
      return flush(descriptor)
    }

    XCTAssertThrowsError(try tabs.savingAs(a, to: chosen, within: tempDir, with: EditorBufferSaver(replacement: replacement)))

    XCTAssertEqual(try bytes(chosen), Array("the agent's\n".utf8))
    XCTAssertEqual(try listing(), ["c.md"], "the new file is removed")
    XCTAssertEqual(tabs.dirtyURLs, [a])
  }

  /// LOW-1: the save panel's Replace on a link that points at nothing replaces the link itself — never
  /// a new file wherever the link points.
  func testSaveAsOntoALinkThatPointsAtNothingReplacesTheLinkItself() throws {
    let outside = try folder("outside")
    let a = try file("a.md", "old\n")
    let tabs = EditorTabs().opening(try goneTab(a))
    let chosen = tempDir.appendingPathComponent("c.md")
    try link(chosen, to: "outside/evil.plist")

    let saved = try XCTUnwrap(tabs.savingAs(a, to: chosen, within: tempDir, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(saved.urls, [chosen])
    XCTAssertFalse(LinkChain.isLink(chosen), "the link was replaced by the file")
    XCTAssertEqual(try bytes(chosen), Array(Self.typed.utf8))
    XCTAssertEqual(try listing(outside), [], "nothing written where the link pointed")
  }

  /// LOW-2: the chosen name is a link to a file another tab holds — the same file on disk.
  func testSaveAsOntoALinkToAFileOpenInAnotherTabWritesNothing() throws {
    let a = try file("a.md", "old\n")
    let b = try file("b.md", "b\n")
    let tabs = EditorTabs().opening(try goneTab(a)).opening(try EditorBuffer.open(url: b))
    let chosen = tempDir.appendingPathComponent("l.md")
    try link(chosen, to: "b.md")

    XCTAssertThrowsError(try tabs.savingAs(a, to: chosen, within: tempDir, with: EditorBufferSaver())) { error in
      XCTAssertEqual(error as? SaveRefusal, .openInAnotherTab(chosen))
    }
    XCTAssertEqual(try bytes(b), Array("b\n".utf8))
  }

  /// LOW-2: "B.md" is "b.md" on a case-insensitive volume.
  func testSaveAsOntoAnotherSpellingOfAFileOpenInAnotherTabWritesNothing() throws {
    let a = try file("a.md", "old\n")
    let b = try file("b.md", "b\n")
    let chosen = tempDir.appendingPathComponent("B.md")
    guard FileManager.default.fileExists(atPath: chosen.path) else {
      throw XCTSkip("this volume is case-sensitive")
    }
    let tabs = EditorTabs().opening(try goneTab(a)).opening(try EditorBuffer.open(url: b))

    XCTAssertThrowsError(try tabs.savingAs(a, to: chosen, within: tempDir, with: EditorBufferSaver())) { error in
      XCTAssertEqual(error as? SaveRefusal, .openInAnotherTab(chosen))
    }
    XCTAssertEqual(try bytes(b), Array("b\n".utf8))
  }

  /// LOW-6: a locked file chosen in the panel is refused, and keeps its text.
  func testSaveAsOntoALockedFileWritesNothing() throws {
    let a = try file("a.md", "old\n")
    let tabs = EditorTabs().opening(try goneTab(a))
    let locked = try file("c.md", "locked\n")
    XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)

    XCTAssertThrowsError(try tabs.savingAs(a, to: locked, within: tempDir, with: EditorBufferSaver())) { error in
      XCTAssertEqual(error as? SaveRefusal, .locked(locked))
    }
    XCTAssertEqual(try bytes(locked), Array("locked\n".utf8))
    XCTAssertEqual(try listing(), ["c.md"])
  }

  // MARK: - The mode a gone file had (LOW-5)

  /// A script came back 0644, no longer runnable.
  func testSaveHereAgainGivesBackTheModeTheFileHad() throws {
    let url = try file("run.sh", "#!/bin/sh\n")
    XCTAssertEqual(chmod(url.path, 0o755), 0)
    let buffer = try goneTab(url)

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(mode(url), 0o755)
  }

  /// The mode as of the last save, not as of the open: it changed between them.
  func testSaveHereAgainGivesBackTheModeAsOfTheLastSave() throws {
    let url = try file("notes.md", "old\n")
    XCTAssertEqual(chmod(url.path, 0o644), 0)
    let opened = try edited(url, to: "first\n")
    XCTAssertEqual(chmod(url.path, 0o600), 0)
    guard case .saved(let saved) = try EditorBufferSaver().save(opened) else { return XCTFail("not saved") }
    let buffer = try saved.replacingBytes(in: 0..<saved.snapshot.source.count, with: Self.typed).get()
    try FileManager.default.removeItem(at: url)

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(mode(url), 0o600)
  }

  /// A buffer whose file's mode was never known gets a new file's mode.
  func testABufferWithNoKnownModeComesBackWithANewFilesMode() throws {
    let url = tempDir.appendingPathComponent("notes.md")
    let source = Array("old\n".utf8)
    let opened = EditorBuffer(
      url: url, snapshot: DocumentSnapshot(source: source, flavor: .both), base: RevisionedBytes(source))
    let buffer = try opened.replacingBytes(in: 0..<source.count, with: Self.typed).get()

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    let mask = umask(0)
    umask(mask)
    XCTAssertEqual(mode(url), 0o666 & ~mask)
  }
}
