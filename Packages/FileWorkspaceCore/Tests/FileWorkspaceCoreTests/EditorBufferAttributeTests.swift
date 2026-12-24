import Darwin
import XCTest

@testable import FileWorkspaceCore

/// A save keeps what a file carries besides its bytes. The atomic write put a new file in its place:
/// it kept the permissions and dropped every extended attribute — Finder tags, a text encoding, a
/// quarantine flag — on plain and linked files alike.
final class EditorBufferAttributeTests: XCTestCase {
  private static let note = "dev.commandos.test-note"
  private static let other = "dev.commandos.test-other"
  private static let tagsAttribute = "com.apple.metadata:_kMDItemUserTags"

  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorBufferAttributeTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  /// A file with `text`, readable by its group too (0640: neither a new file's 0644 nor a temporary
  /// file's 0600).
  private func file(_ name: String, _ text: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    XCTAssertEqual(chmod(url.path, 0o640), 0)
    return url
  }

  private func tag(_ url: URL, _ tags: [String]) throws {
    try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
  }

  /// Read through a new URL: a URL keeps the resource values it already read.
  private func tags(_ url: URL) throws -> [String] {
    try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
  }

  private func setAttribute(_ name: String, _ value: String, on url: URL) {
    XCTAssertEqual(setxattr(url.path, name, value, value.utf8.count, 0, 0), 0)
  }

  /// Every extended attribute of `url`, by name.
  private func attributes(_ url: URL) -> [String: [UInt8]] {
    let size = listxattr(url.path, nil, 0, 0)
    guard size > 0 else { return [:] }
    var names = [CChar](repeating: 0, count: size)
    let read = listxattr(url.path, &names, size, 0)
    var result: [String: [UInt8]] = [:]
    for name in names.prefix(max(read, 0)).split(separator: 0).map({ String(decoding: $0.map(UInt8.init), as: UTF8.self) }) {
      let length = getxattr(url.path, name, nil, 0, 0, 0)
      var value = [UInt8](repeating: 0, count: max(length, 0))
      _ = getxattr(url.path, name, &value, value.count, 0, 0)
      result[name] = value
    }
    return result
  }

  private func mode(_ url: URL) -> mode_t {
    var info = stat()
    XCTAssertEqual(stat(url.path, &info), 0)
    return info.st_mode & 0o7777
  }

  private func text(_ url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8)
  }

  /// Opens `url`, replaces its whole text with `text`, and saves it.
  private func saveEdited(
    _ url: URL, to text: String, with saver: EditorBufferSaver = EditorBufferSaver(),
    overwritingReadOnly: Bool = false
  ) throws -> EditorSaveResult {
    let buffer = try EditorBuffer.open(url: url)
    let edited = try buffer.replacingBytes(in: 0..<buffer.snapshot.source.count, with: text).get()
    return try saver.save(edited, overwritingReadOnly: overwritingReadOnly)
  }

  // MARK: - Kept

  func testATaggedFileKeepsItsTagsAndOtherAttributesAfterASave() throws {
    let url = try file("notes.md", "old\n")
    try tag(url, ["Red", "Project"])
    setAttribute(Self.note, "kept", on: url)
    let before = attributes(url)
    XCTAssertNotNil(before[Self.tagsAttribute])

    guard case .saved = try saveEdited(url, to: "new\n") else { return XCTFail("not saved") }

    XCTAssertEqual(try text(url), "new\n")
    XCTAssertEqual(attributes(url), before)
    XCTAssertEqual(try tags(url), ["Red", "Project"])
    XCTAssertEqual(mode(url), 0o640, "the permissions are unchanged")
  }

  /// Review MED-2's save through a link writes the target: the target keeps its tags, and the link stays.
  func testThroughALinkTheTargetKeepsItsTagsAndAttributes() throws {
    let target = try file("AGENTS.md", "old\n")
    try tag(target, ["Green"])
    setAttribute(Self.note, "kept", on: target)
    let before = attributes(target)
    let linked = tempDir.appendingPathComponent("CLAUDE.md")
    try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "AGENTS.md")

    guard case .saved = try saveEdited(linked, to: "new\n") else { return XCTFail("not saved") }

    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path), "AGENTS.md")
    XCTAssertEqual(try text(target), "new\n")
    XCTAssertEqual(attributes(target), before)
    XCTAssertEqual(try tags(linked), ["Green"])
    XCTAssertEqual(mode(target), 0o640, "the permissions are unchanged")
  }

  /// A read-only file can still be saved (its folder is writable) once the user chooses Overwrite (R7).
  /// Its mode goes on the new file last: a read-only mode set first would refuse the attributes.
  func testAReadOnlyFileKeepsItsAttributesAndModeAfterASave() throws {
    let url = try file("notes.md", "old\n")
    try tag(url, ["Red"])
    setAttribute(Self.note, "kept", on: url)
    let before = attributes(url)
    XCTAssertEqual(chmod(url.path, 0o440), 0)

    guard case .saved = try saveEdited(url, to: "new\n", overwritingReadOnly: true) else { return XCTFail("not saved") }

    XCTAssertEqual(try text(url), "new\n")
    XCTAssertEqual(attributes(url), before)
    XCTAssertEqual(mode(url), 0o440)
  }

  func testASaveLeavesOnlyTheFileInItsFolder() throws {
    let url = try file("notes.md", "old\n")

    guard case .saved = try saveEdited(url, to: "new\n") else { return XCTFail("not saved") }

    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), ["notes.md"])
  }

  // MARK: - On disk before it is in place

  /// The new file is owner-only until it gets the old mode last: a 0640 file's new text is never open
  /// to everyone, even for a moment.
  func testTheNewFileIsOwnerOnlyUntilItGetsTheOldMode() throws {
    let url = try file("notes.md", "old\n")
    setAttribute(Self.note, "kept", on: url)
    let modes = Reports()
    var replacement = FileReplacement()
    let write = replacement.setAttribute
    replacement.setAttribute = { descriptor, name, value in
      var info = stat()
      _ = fstat(descriptor, &info)
      modes.add(String(info.st_mode & 0o777, radix: 8))
      return write(descriptor, name, value)
    }

    guard case .saved = try saveEdited(url, to: "new\n", with: EditorBufferSaver(replacement: replacement)) else {
      return XCTFail("not saved")
    }

    XCTAssertFalse(modes.all.isEmpty)
    XCTAssertEqual(Set(modes.all), ["600"], "the new file was open to others before it got the old mode")
    XCTAssertEqual(mode(url), 0o640)
  }

  /// The new bytes are flushed to disk before the rename, as `Data.write(.atomic)` did: otherwise a
  /// panic or power loss right after a save could leave the name on an empty file, the old text gone.
  func testASaveFlushesTheNewBytesBeforeTheRename() throws {
    let url = try file("notes.md", "old\n")
    let seen = Reports()
    var replacement = FileReplacement()
    let flush = replacement.sync
    replacement.sync = { descriptor in
      var info = stat()
      _ = fstat(descriptor, &info)
      let onDisk = (try? String(contentsOf: url, encoding: .utf8)) ?? "?"
      seen.add("size \(info.st_size), mode \(String(info.st_mode & 0o777, radix: 8)), file \(onDisk.debugDescription)")
      return flush(descriptor)
    }

    guard case .saved = try saveEdited(url, to: "new text\n", with: EditorBufferSaver(replacement: replacement)) else {
      return XCTFail("not saved")
    }

    XCTAssertEqual(seen.all, [#"size 9, mode 640, file "old\n""#], "flushed once: after the bytes and mode, before the rename")
    XCTAssertEqual(try text(url), "new text\n")
  }

  /// The flush fails (a write-back I/O error): the save fails, the file keeps its old text, and the new
  /// file is removed.
  func testAFailedFlushFailsTheSaveAndKeepsTheOldText() throws {
    let url = try file("notes.md", "old\n")
    var replacement = FileReplacement()
    replacement.sync = { _ in EIO }

    XCTAssertThrowsError(try saveEdited(url, to: "new\n", with: EditorBufferSaver(replacement: replacement)))

    XCTAssertEqual(try text(url), "old\n")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), ["notes.md"])
  }

  // MARK: - One that cannot be kept

  /// The new file refuses one attribute: it is reported by name, never by value, and the save still
  /// goes through with the rest kept.
  func testAnAttributeTheNewFileRefusesIsReportedAndTheSaveStillSucceeds() throws {
    let url = try file("notes.md", "old\n")
    setAttribute(Self.note, "private value", on: url)
    setAttribute(Self.other, "kept", on: url)
    let reports = Reports()
    var replacement = FileReplacement()
    let write = replacement.setAttribute
    replacement.setAttribute = { descriptor, name, value in
      name == Self.note ? EPERM : write(descriptor, name, value)
    }
    replacement.dropped = { name, file, code in reports.add("\(name) \(file.lastPathComponent) \(code)") }

    guard case .saved = try saveEdited(url, to: "new\n", with: EditorBufferSaver(replacement: replacement)) else {
      return XCTFail("not saved")
    }

    XCTAssertEqual(try text(url), "new\n")
    XCTAssertEqual(reports.all, ["\(Self.note) notes.md \(EPERM)"])
    XCTAssertNil(attributes(url)[Self.note])
    XCTAssertEqual(attributes(url)[Self.other], Array("kept".utf8))
    XCTAssertEqual(mode(url), 0o640)
  }

  /// The save fails after its new file was made (here the file became a folder meanwhile): the new
  /// file is removed, so nothing stray is left in the project.
  func testAFailedSaveLeavesNoNewFileBehind() throws {
    let url = try file("notes.md", "old\n")
    setAttribute(Self.note, "kept", on: url)
    var replacement = FileReplacement()
    let write = replacement.setAttribute
    replacement.setAttribute = { descriptor, name, value in
      try? FileManager.default.removeItem(at: url)
      try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
      return write(descriptor, name, value)
    }

    XCTAssertThrowsError(try saveEdited(url, to: "new\n", with: EditorBufferSaver(replacement: replacement)))

    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), ["notes.md"])
  }
}

/// What a test's `FileReplacement.dropped` was told, in order.
private final class Reports: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []

  func add(_ item: String) {
    lock.withLock { items.append(item) }
  }

  var all: [String] {
    lock.withLock { items }
  }
}
