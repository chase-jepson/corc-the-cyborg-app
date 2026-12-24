import Darwin
import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// review-saveux round 2 (2026-10-02): a file Save Here Again puts back is never more open than a new
/// file, and gets the mode the file has now when the tab followed it; Save As never writes through a
/// link out of the project; the claim on a volume that can't rename exclusively is cleaned up only when
/// it is still ours. Real files.
final class EditorSaveModeAndLinkTests: XCTestCase {
  private static let typed = "typed\n"

  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorSaveModeAndLinkTests-\(UUID().uuidString)", isDirectory: true)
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

  private func edited(_ buffer: EditorBuffer, to text: String = typed) throws -> EditorBuffer {
    try buffer.replacingBytes(in: 0..<buffer.snapshot.source.count, with: text).get()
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

  // MARK: - The mode a gone file comes back with

  /// P5b: opened at 0666, chmodded to 0600 (no new bytes, so nothing followed it), then deleted. The
  /// remembered 0666 is stale; the file comes back no more open than a new file, never world-writable.
  func testAStaleWiderModeComesBackNoMoreOpenThanANewFile() throws {
    let url = try file("notes.md", "old\n")
    XCTAssertEqual(chmod(url.path, 0o666), 0)
    let buffer = try edited(EditorBuffer.open(url: url))
    XCTAssertEqual(chmod(url.path, 0o600), 0)
    try FileManager.default.removeItem(at: url)

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(mode(url), newFileMode())
    XCTAssertEqual(mode(url) & 0o002, 0, "world-writable")
  }

  /// P5c: an agent rewrote the file as 0600 and the clean tab followed it. The tab takes the mode the
  /// file has now, and the file comes back 0600, not 0666.
  func testAFollowedTabTakesTheModeTheFileHasNow() throws {
    let url = try file("notes.md", "old\n")
    XCTAssertEqual(chmod(url.path, 0o666), 0)
    let tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    try Data("the agent's\n".utf8).write(to: url)
    XCTAssertEqual(chmod(url.path, 0o600), 0)

    let followed = tabs.followingDisk(changedPaths: [url]) { try? Array(Data(contentsOf: $0)) }
    let buffer = try edited(try XCTUnwrap(followed.buffer(for: url)))
    XCTAssertEqual(buffer.snapshot.source, Array(Self.typed.utf8), "precondition: the tab followed and was edited")
    try FileManager.default.removeItem(at: url)

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(mode(url), 0o600)
  }

  /// Reload From Disk takes the mode the file has now, as following the disk does.
  func testReloadFromDiskTakesTheModeTheFileHasNow() throws {
    let url = try file("notes.md", "old\n")
    XCTAssertEqual(chmod(url.path, 0o644), 0)
    let dirty = try edited(EditorBuffer.open(url: url), to: "mine\n")
    try Data("the agent's\n".utf8).write(to: url)
    XCTAssertEqual(chmod(url.path, 0o600), 0)
    guard case .conflict(let conflict) = try EditorBufferSaver().save(dirty) else { return XCTFail("not a conflict") }
    guard case .reloadedExternal(let reloaded) = EditorBufferReconciler().resolve(conflict, choosing: .reload, for: dirty)
    else { return XCTFail("not reloaded") }
    let buffer = try edited(reloaded)
    try FileManager.default.removeItem(at: url)

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(mode(url), 0o600)
  }

  /// Merge takes the mode the file has now too (the twin of Reload From Disk above).
  func testMergeTakesTheModeTheFileHasNow() throws {
    let url = try file("notes.md", "one\ntwo\nthree\n")
    XCTAssertEqual(chmod(url.path, 0o644), 0)
    let dirty = try edited(EditorBuffer.open(url: url), to: "one\ntwo\nthree\nmine\n")
    try Data("the agent's\none\ntwo\nthree\n".utf8).write(to: url)
    XCTAssertEqual(chmod(url.path, 0o600), 0)
    guard case .conflict(let conflict) = try EditorBufferSaver().save(dirty) else { return XCTFail("not a conflict") }
    guard case .merged(let merged, _) = EditorBufferReconciler().resolve(conflict, choosing: .merge, for: dirty)
    else { return XCTFail("not merged") }
    try FileManager.default.removeItem(at: url)

    guard case .saved = try EditorBufferSaver().saveAgain(merged, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(mode(url), 0o600)
  }

  /// setuid, setgid and sticky never come back on a file Save Here Again makes; 0755 still does.
  func testSetuidNeverComesBack() throws {
    let url = try file("tool", "#!/bin/sh\n")
    XCTAssertEqual(chmod(url.path, 0o4755), 0)
    XCTAssertEqual(mode(url), 0o4755, "precondition: setuid is set")
    let buffer = try edited(EditorBuffer.open(url: url))
    try FileManager.default.removeItem(at: url)

    guard case .saved = try EditorBufferSaver().saveAgain(buffer, within: tempDir) else { return XCTFail("not saved") }

    XCTAssertEqual(mode(url), 0o755)
  }

  // MARK: - Save As and a link (P3b)

  /// P3b: report.md links to a file out of the project. The panel's Replace was for "report.md", not
  /// for that file: the link itself is replaced, and the file outside keeps its text.
  func testSaveAsOntoALinkOutOfTheProjectReplacesTheLinkNotTheFileOutside() throws {
    let project = try folder("project")
    let outside = try folder("outside")
    let precious = try file("zshrc", "precious\n", in: outside)
    let report = project.appendingPathComponent("report.md")
    try FileManager.default.createSymbolicLink(atPath: report.path, withDestinationPath: "../outside/zshrc")
    let a = try file("a.md", "old\n", in: project)
    let tabs = EditorTabs().opening(try edited(EditorBuffer.open(url: a)))
    try FileManager.default.removeItem(at: a)

    let saved = try XCTUnwrap(tabs.savingAs(a, to: report, within: project, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(saved.urls, [report])
    XCTAssertFalse(LinkChain.isLink(report), "the link was replaced by the file")
    XCTAssertEqual(try bytes(report), Array(Self.typed.utf8))
    XCTAssertEqual(try bytes(precious), Array("precious\n".utf8), "the file outside is untouched")
  }

  /// A link inside the project is still written through, as every save of a linked file is.
  func testSaveAsOntoALinkInsideTheProjectWritesTheFileItPointsTo() throws {
    let project = try folder("project")
    let target = try file("AGENTS.md", "old\n", in: project)
    let linked = project.appendingPathComponent("CLAUDE.md")
    try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "AGENTS.md")
    let a = try file("a.md", "old\n", in: project)
    let tabs = EditorTabs().opening(try edited(EditorBuffer.open(url: a)))
    try FileManager.default.removeItem(at: a)

    _ = try XCTUnwrap(tabs.savingAs(a, to: linked, within: project, with: EditorBufferSaver()).savedTabs)

    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path), "AGENTS.md")
    XCTAssertEqual(try bytes(target), Array(Self.typed.utf8))
  }

  // MARK: - Inside the project (N11)

  /// "/x/project-evil" starts with "/x/project" but is not inside it.
  func testASiblingFolderWhoseNameStartsLikeTheProjectIsNotInsideIt() throws {
    let project = try folder("project")
    let sibling = try folder("project-evil")

    XCTAssertFalse(LinkChain.isInside(sibling.appendingPathComponent("f.md"), root: project))
    XCTAssertTrue(LinkChain.isInside(project.appendingPathComponent("f.md"), root: project))
    XCTAssertFalse(LinkChain.isInside(tempDir.appendingPathComponent("f.md"), root: project), "the parent is not inside")
  }

  // MARK: - The claim on a volume that can't rename exclusively (N4)

  /// The rename over the claimed name fails: the empty claim and the new file are both removed.
  func testAFailedRenameOverTheClaimRemovesTheClaim() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(EditorBuffer.open(url: url))
    try FileManager.default.removeItem(at: url)
    var replacement = FileReplacement()
    replacement.renameExclusive = { _, _ in ENOTSUP }
    replacement.renameOverClaim = { _, _ in EIO }

    XCTAssertThrowsError(try EditorBufferSaver(replacement: replacement).saveAgain(buffer, within: tempDir))

    XCTAssertEqual(try listing(), [])
  }

  /// Another writer replaced the claim before the failed rename: its file is not ours, and stays.
  func testAFailedRenameOverTheClaimLeavesAnotherWritersFile() throws {
    let url = try file("notes.md", "old\n")
    let buffer = try edited(EditorBuffer.open(url: url))
    try FileManager.default.removeItem(at: url)
    var replacement = FileReplacement()
    replacement.renameExclusive = { _, _ in ENOTSUP }
    replacement.renameOverClaim = { _, to in
      try? Data("the agent's\n".utf8).write(to: URL(fileURLWithPath: to), options: .atomic)
      return EIO
    }

    XCTAssertThrowsError(try EditorBufferSaver(replacement: replacement).saveAgain(buffer, within: tempDir))

    XCTAssertEqual(try bytes(url), Array("the agent's\n".utf8))
    XCTAssertEqual(try listing(), ["notes.md"])
  }
}
