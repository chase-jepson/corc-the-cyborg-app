import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// Review MED-2: a tab opened through a link to a file (`CLAUDE.md -> AGENTS.md`) saves through the link,
/// as most editors do. Before, the atomic write renamed a new file over the link: the link was gone, the
/// target kept the old text, and the two files silently differed.
final class EditorBufferLinkTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorBufferLinkTests-\(UUID().uuidString)", isDirectory: true)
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

  private func link(_ name: String, to destination: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    return url
  }

  private func text(_ url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8)
  }

  /// Where `url` points, or nil when it is not a link.
  private func destination(_ url: URL) -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
  }

  /// Opens `url`, replaces its whole text with `text`, and saves it.
  private func saveEdited(_ url: URL, to text: String) throws -> EditorSaveResult {
    let buffer = try EditorBuffer.open(url: url)
    let edited = try buffer.replacingBytes(in: 0..<buffer.snapshot.source.count, with: text).get()
    return try EditorBufferSaver().save(edited)
  }

  // MARK: - Saving

  func testSavingALinkedFileWritesTheTargetAndKeepsTheLink() throws {
    let target = try file("AGENTS.md", "old\n")
    let linked = try link("CLAUDE.md", to: "AGENTS.md")

    guard case .saved(let saved) = try saveEdited(linked, to: "new\n") else { return XCTFail("not saved") }

    XCTAssertEqual(destination(linked), "AGENTS.md", "the link is still a link to the same file")
    XCTAssertEqual(try text(target), "new\n")
    XCTAssertEqual(try text(linked), "new\n")
    XCTAssertEqual(saved.url, linked, "the tab keeps the name it was opened by")
    XCTAssertEqual(saved.base.bytes, Array("new\n".utf8))
  }

  func testSavingThroughAChainOfLinksWritesTheLastTarget() throws {
    let target = try file("real.txt", "old\n")
    let first = try link("first", to: "real.txt")
    let second = try link("second", to: "first")

    guard case .saved = try saveEdited(second, to: "new\n") else { return XCTFail("not saved") }

    XCTAssertEqual(destination(second), "first")
    XCTAssertEqual(destination(first), "real.txt")
    XCTAssertEqual(try text(target), "new\n")
  }

  /// The target changed on disk after the tab opened: the save is refused, and the link and the other
  /// writer's text are left as they are.
  func testAnOtherWritersEditOfTheTargetIsAConflictAtSave() throws {
    let target = try file("AGENTS.md", "old\n")
    let linked = try link("CLAUDE.md", to: "AGENTS.md")
    let buffer = try EditorBuffer.open(url: linked)
    try Data("agent\n".utf8).write(to: target)
    let edited = try buffer.replacingBytes(in: 0..<buffer.snapshot.source.count, with: "mine\n").get()

    guard case .conflict = try EditorBufferSaver().save(edited) else { return XCTFail("not a conflict") }

    XCTAssertEqual(try text(target), "agent\n")
    XCTAssertEqual(destination(linked), "AGENTS.md")
  }

  // MARK: - Following the disk

  /// The editor's own save, reported as a change of the target, reloads nothing: no "changed on disk".
  func testItsOwnSaveIsNotAChangeOnDisk() throws {
    let target = try file("AGENTS.md", "old\n")
    let linked = try link("CLAUDE.md", to: "AGENTS.md")
    guard case .saved(let saved) = try saveEdited(linked, to: "new\n") else { return XCTFail("not saved") }
    let tabs = EditorTabs().opening(saved)

    let followed = tabs.followingDisk(changedPaths: [target, linked]) { url in
      (try? Data(contentsOf: url)).map(Array.init)
    }

    XCTAssertEqual(followed, tabs)
  }

  /// A link's own size and date never change when its target does. Stamping the link meant a clean tab
  /// opened through it followed the target's first change, then never another.
  func testALinkedFileIsStampedByItsTarget() throws {
    let target = try file("AGENTS.md", "one\n")
    let linked = try link("CLAUDE.md", to: "AGENTS.md")
    let first = DiskReader.read([linked], known: [:])
    try Data("two, longer\n".utf8).write(to: target)

    let second = DiskReader.read([linked], known: first.stamps)

    XCTAssertEqual(second.bytes[linked], Array("two, longer\n".utf8))
  }

  func testACleanLinkedTabFollowsEachChangeOfItsTarget() throws {
    let target = try file("AGENTS.md", "one\n")
    let linked = try link("CLAUDE.md", to: "AGENTS.md")
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: linked))
    var stamps: [URL: DiskStamp] = [:]

    for text in ["two, longer\n", "three, longer still\n"] {
      try Data(text.utf8).write(to: target)
      let candidates = tabs.followCandidates(touchedBy: [linked])
      let read = DiskReader.read(candidates.map(\.url), known: stamps)
      stamps = read.stamps
      var reads: [FollowCandidate: [UInt8]] = [:]
      for candidate in candidates { reads[candidate] = read.bytes[candidate.url] }
      tabs = tabs.followingDisk(reads: reads)

      XCTAssertEqual(tabs.active?.snapshot.source, Array(text.utf8))
    }
  }
}
