import Darwin
import Foundation
import XCTest

@testable import AgentStateCore

/// S0 #2, the file side: durable lines, a torn last line ignored, a corrupt middle refused and never
/// rewritten, 0600 files, one writer.
final class FileEventJournalTests: XCTestCase {
  private var scratch: Scratch!
  private var opened: [FileEventJournal] = []
  private let stream = JournalStream.lineage

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    opened.forEach { $0.close() }
    scratch?.remove()
    super.tearDown()
  }

  private var folder: URL { scratch.folder("journal") }
  private var lockFile: URL { scratch.file("agent.lock") }
  private var streamFile: URL { folder.appendingPathComponent("lineage.log") }

  private func openWriter() throws -> FileEventJournal {
    let journal = try FileEventJournal.open(folder: folder, lockFile: lockFile)
    opened.append(journal)
    XCTAssertEqual(journal.access, .writer)
    return journal
  }

  /// Closes `journal` and opens the folder again: what a restart (or a crash) sees.
  private func reopen(_ journal: FileEventJournal) throws -> FileEventJournal {
    journal.close()
    return try openWriter()
  }

  private func fileBytes() throws -> Data { try Data(contentsOf: streamFile) }

  private func payloads(_ journal: FileEventJournal) throws -> [String] {
    try journal.readNow(stream: stream, after: 0).map { text($0.payload) }
  }

  func testRecordsAndReplaysSurviveAReopen() throws {
    let journal = try openWriter()
    let command = UUID()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: command, events: [bytes("a"), bytes("b")])

    let again = try reopen(journal)
    XCTAssertEqual(try payloads(again), ["a", "b"])
    XCTAssertEqual(try again.readNow(stream: stream, after: 0).map(\.commandID), [command, command])
    XCTAssertEqual(
      try again.appendNow(stream: stream, expectedRevision: 0, commandID: command, events: [bytes("a"), bytes("b")]), 1...2)
    XCTAssertEqual(try again.appendNow(stream: stream, expectedRevision: 2, commandID: UUID(), events: [bytes("c")]), 3...3)
  }

  /// ⟲ A line with no newline is a write that never finished: it is not read, and the next append cuts
  /// it and starts on a line of its own.
  func testTornLastLineIsIgnoredAndCutBeforeTheNextAppend() throws {
    let journal = try openWriter()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("committed")])
    let committed = try fileBytes()
    // Longer than the next line, so only a cut (not an overwrite) leaves the file clean.
    try appendRaw(bytes("{\"command\":\"torn" + String(repeating: "x", count: 4_096)), to: streamFile)

    let reader = FileEventJournal.openReadOnly(folder: folder)
    XCTAssertEqual(try payloads(reader), ["committed"])

    let again = try reopen(journal)
    XCTAssertEqual(try payloads(again), ["committed"])
    XCTAssertEqual(try again.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("next")]), 2...2)

    let after = try fileBytes()
    XCTAssertEqual(after.prefix(committed.count), committed)
    XCTAssertEqual(after.last, 0x0A)
    XCTAssertEqual(after.filter { $0 == 0x0A }.count, 2)
    XCTAssertEqual(try payloads(try reopen(again)), ["committed", "next"])
  }

  /// ⟲ A reader follows the file: a partial line waits for its newline; a replaced file or a shorter one
  /// is read again from the start.
  func testAReaderFollowsPartialReplacedAndShortenedFiles() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let a = try line(1, "a")
    let b = try line(2, "b")
    try a.write(to: streamFile)
    let reader = FileEventJournal.openReadOnly(folder: folder)
    XCTAssertEqual(try payloads(reader), ["a"])
    try appendRaw(b.prefix(10), to: streamFile)
    XCTAssertEqual(try payloads(reader), ["a"])
    try appendRaw(b.dropFirst(10), to: streamFile)
    XCTAssertEqual(try payloads(reader), ["a", "b"])

    let x = try line(1, "x")
    try (x + line(2, "y") + line(3, "z")).write(to: streamFile, options: .atomic)
    XCTAssertEqual(try payloads(reader), ["x", "y", "z"])
    let handle = try FileHandle(forWritingTo: streamFile)
    try handle.truncate(atOffset: UInt64(x.count))
    try handle.close()
    XCTAssertEqual(try payloads(reader), ["x"])
  }

  /// ⟲ Lines out of order, a write repeated, two lines run together and an empty line are each refused.
  func testGapsRepeatsMergedAndEmptyLinesAreRefused() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let command = UUID()
    let damaged: [(Data, String)] = [
      (try line(1, "a") + line(3, "c"), "it starts at revision 3, not 2"),
      (try line(1, "a", command: command) + line(2, "b", command: command), "it repeats an earlier write"),
      (try line(1, "a").dropLast() + line(2, "b"), "it is not a journal line"),
      (try line(1, "a") + Data([0x0A]) + line(2, "b"), "it is not a journal line"),
    ]
    for (file, reason) in damaged {
      try file.write(to: streamFile)
      XCTAssertThrowsError(try FileEventJournal.openReadOnly(folder: folder).readNow(stream: stream, after: 0)) { error in
        guard case .corrupt(_, _, let found)? = error as? JournalError else { return XCTFail("\(error)") }
        XCTAssertEqual(found, reason)
      }
    }
  }

  /// ⟲ A writer whose lock file was removed stops for good: the next opener locks a new file and may
  /// write, so two writers would cut each other's lines.
  func testAWriterWhoseLockFileWasRemovedStopsWriting() throws {
    let first = try openWriter()
    try first.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("base")])
    unlink(lockFile.path)
    let second = try openWriter()

    XCTAssertThrowsError(try first.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("first")])) {
      XCTAssertEqual($0 as? JournalError, .readOnly(.lockLost))
    }
    XCTAssertEqual(first.access, .readOnly(.lockLost))
    try second.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("second")])
    XCTAssertEqual(try payloads(FileEventJournal.openReadOnly(folder: folder)), ["base", "second"])
  }

  /// ⟲ Whole lines past the writer's last one are never cut as torn: another writer got past the lock,
  /// and its acknowledged lines stay. (Two lines, so no single-line check can be what refuses them.)
  func testAWholeLineFromAnotherWriterIsNeverCut() throws {
    let first = try openWriter()
    try first.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("base")])
    let other = try FileEventJournal.open(folder: folder, lockFile: scratch.file("another.lock"))
    opened.append(other)
    try other.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("acknowledged")])
    try other.appendNow(stream: stream, expectedRevision: 2, commandID: UUID(), events: [bytes("also acknowledged")])

    XCTAssertThrowsError(try first.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("first")])) {
      XCTAssertEqual($0 as? JournalError, .changedOutside(path: self.streamFile.path))
    }
    XCTAssertEqual(
      try payloads(FileEventJournal.openReadOnly(folder: folder)), ["base", "acknowledged", "also acknowledged"])
  }

  /// ⟲ A whole, valid line past the writer's last one that lost only its newline is not torn — here
  /// another writer added it and an edit took its newline after this writer loaded — so the append
  /// refuses rather than cut it and write a new line in its place.
  func testAWholeLastLineMissingItsNewlineIsNeverCut() throws {
    let journal = try openWriter()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("launch")])
    let other = try FileEventJournal.open(folder: folder, lockFile: scratch.file("another.lock"))
    opened.append(other)
    try other.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("cutover")])
    try stripLastNewline()
    let edited = try fileBytes()

    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("relaunch")])) {
      XCTAssertEqual($0 as? JournalError, .changedOutside(path: self.streamFile.path))
    }
    XCTAssertEqual(try fileBytes(), edited)
    // Stopped, but still holding the lock: its reads refuse the line too, never show history without it.
    XCTAssertEqual(journal.access, .readOnly(.changedOutside))
    XCTAssertThrowsError(try journal.readNow(stream: stream, after: 0)) {
      XCTAssertEqual($0 as? JournalError, .changedOutside(path: self.streamFile.path))
    }
  }

  /// ⟲ The same line found at load: a journal holding the lock refuses to read the stream (nobody else
  /// writes, so the line is not mid-write), and the lineage loads as unusable — automation off — never
  /// as the history without its last change. A reader without the lock leaves the line out.
  func testALockedLoadRefusesAWholeLastLineMissingItsNewline() async throws {
    let journal = try openWriter()
    let launched = try await LineageStore(journal: journal).append(
      [Lineage.started(1, .launch, conversation: "one")], onto: .empty, commandID: UUID())
    _ = try await LineageStore(journal: journal).append(
      [Lineage.started(2, .relaunch, conversation: "one")], onto: launched, commandID: UUID())
    journal.close()
    try stripLastNewline()

    let again = try openWriter()
    let load = await LineageStore(journal: again).load(expectingHistory: true)
    XCTAssertEqual(load, .unusable(.journal(.changedOutside(path: streamFile.path))))
    let readerLoad = await LineageStore(journal: FileEventJournal.openReadOnly(folder: folder)).load()
    XCTAssertEqual(readerLoad.lineage?.activeGeneration, .first)
  }

  /// ⟲ A writer that stopped (changedOutside) still gives its lock up on close(), so the journal opens
  /// again as the writer in this process — the recovery path the README names.
  func testCloseAfterAStopGivesTheLockBack() throws {
    let journal = try openWriter()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    let copy = try fileBytes()
    try FileManager.default.removeItem(at: streamFile)
    try copy.write(to: streamFile)
    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b")]))
    XCTAssertEqual(journal.access, .readOnly(.changedOutside))

    journal.close()
    XCTAssertEqual(journal.access, .readOnly(.changedOutside))
    let reopened = try openWriter()
    XCTAssertEqual(reopened.access, .writer)
    XCTAssertEqual(try reopened.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b")]), 2...2)
  }

  private func stripLastNewline() throws {
    let handle = try FileHandle(forWritingTo: streamFile)
    try handle.truncate(atOffset: try handle.seekToEnd() - 1)
    try handle.close()
  }

  /// ⟲ changedOutside is for good: after an older copy is put back, the next append is refused too, so
  /// the writer never builds a second history on the copy.
  func testAWriterThatFindsItsFileChangedStopsForGood() throws {
    let journal = try openWriter()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b")])
    let olderCopy = try fileBytes().split(separator: 0x0A).first.map { Data($0) + Data([0x0A]) }!
    try FileManager.default.removeItem(at: streamFile)
    try olderCopy.write(to: streamFile)

    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 2, commandID: UUID(), events: [bytes("c")])) {
      XCTAssertEqual($0 as? JournalError, .changedOutside(path: self.streamFile.path))
    }
    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("c")])) {
      XCTAssertEqual($0 as? JournalError, .readOnly(.changedOutside))
    }
    XCTAssertEqual(journal.access, .readOnly(.changedOutside))
    XCTAssertEqual(try fileBytes(), olderCopy)
  }

  /// ⟲ A line is written, then flushed, then acknowledged; a failed flush is never acknowledged — the
  /// line is taken back out, and the next append takes its revision.
  func testALineIsFlushedBeforeItIsAcknowledged() throws {
    let journal = try openWriter()
    let flushedSizes = LockedLines()
    journal.diskFlush = { descriptor in
      var info = stat()
      _ = fstat(descriptor, &info)
      flushedSizes.append(String(info.st_size))
      return true
    }
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    let size = try fileBytes().count
    XCTAssertEqual(flushedSizes.lines, [String(size)])

    journal.diskFlush = { _ in
      errno = EIO
      return false
    }
    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b")])) {
      XCTAssertEqual($0 as? JournalError, .ioFailed(path: self.streamFile.path, code: EIO))
    }
    XCTAssertEqual(try fileBytes().count, size)

    journal.diskFlush = PrivateFiles.flushToDisk
    XCTAssertEqual(try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("c")]), 2...2)
    XCTAssertEqual(try payloads(try reopen(journal)), ["a", "c"])
  }

  private func line(_ first: UInt64, _ payload: String, command: UUID = UUID()) throws -> Data {
    try JournalLine(first: first, command: command, payloads: [bytes(payload)]).encoded()
  }

  /// ⟲ A damaged committed line refuses the whole stream — reads and appends alike — and the file is
  /// left byte for byte as it was.
  func testCorruptMiddleLineIsRefusedAndNeverRewritten() throws {
    let journal = try openWriter()
    for (revision, payload) in ["one", "two", "three"].enumerated() {
      try journal.appendNow(stream: stream, expectedRevision: UInt64(revision), commandID: UUID(), events: [bytes(payload)])
    }
    var lines = try fileBytes().split(separator: 0x0A).map { Data($0) }
    XCTAssertEqual(lines.count, 3)
    lines[1] = bytes("not a journal line")
    try lines.map { $0 + Data([0x0A]) }.reduce(Data(), +).write(to: streamFile)
    let damaged = try fileBytes()

    let again = try reopen(journal)
    let expected = JournalError.corrupt(stream: "lineage", line: 2, reason: "it is not a journal line")
    XCTAssertThrowsError(try again.readNow(stream: stream, after: 0)) { XCTAssertEqual($0 as? JournalError, expected) }
    XCTAssertThrowsError(try again.appendNow(stream: stream, expectedRevision: 3, commandID: UUID(), events: [bytes("four")])) {
      XCTAssertEqual($0 as? JournalError, expected)
    }
    XCTAssertThrowsError(try FileEventJournal.openReadOnly(folder: folder).readNow(stream: stream, after: 0))
    XCTAssertEqual(try fileBytes(), damaged)
  }

  /// A changed byte that still parses fails the checksum; a damaged last line with its newline is
  /// damaged too, not torn.
  func testChecksumCatchesAChangedByteThatStillParses() throws {
    let journal = try openWriter()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("hello")])
    let original = try fileBytes()
    // "hello" is "aGVsbG8=" in base64; "aGVsbG9=" still decodes.
    let changed = text(original).replacingOccurrences(of: "aGVsbG8=", with: "aGVsbG9=")
    XCTAssertNotEqual(changed, text(original))
    try bytes(changed).write(to: streamFile)

    XCTAssertThrowsError(try reopen(journal).readNow(stream: stream, after: 0)) { error in
      XCTAssertEqual(error as? JournalError, .corrupt(stream: "lineage", line: 1, reason: "its checksum does not match"))
    }
  }

  func testLineFromANewerFormatIsRefused() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try bytes("{\"v\":2,\"anything\":true}\n").write(to: streamFile)
    XCTAssertThrowsError(try openWriter().readNow(stream: stream, after: 0)) { error in
      XCTAssertEqual(
        error as? JournalError,
        .corrupt(stream: "lineage", line: 1, reason: "it is in format 2, which this version of Corc can't read"))
    }
  }

  func testReadOnlyJournalKeepsUpWithTheWriterAndCannotAppend() throws {
    let writer = try openWriter()
    try writer.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    let reader = FileEventJournal.openReadOnly(folder: folder)
    XCTAssertEqual(reader.access, .readOnly(.requested))
    XCTAssertEqual(try payloads(reader), ["a"])

    try writer.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b"), bytes("c")])
    XCTAssertEqual(try reader.readNow(stream: stream, after: 1).map { text($0.payload) }, ["b", "c"])
    XCTAssertThrowsError(try reader.appendNow(stream: stream, expectedRevision: 3, commandID: UUID(), events: [bytes("x")])) {
      XCTAssertEqual($0 as? JournalError, .readOnly(.requested))
    }
  }

  /// ⟲ The stream file is 0600, the journal folder 0700, the lock file 0600; a file something widened
  /// is set back on the next append.
  func testFilesArePrivate() throws {
    let journal = try openWriter()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    XCTAssertEqual(permissions(of: streamFile), 0o600)
    XCTAssertEqual(permissions(of: folder), 0o700)
    XCTAssertEqual(permissions(of: lockFile), 0o600)

    chmod(streamFile.path, 0o644)
    try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b")])
    XCTAssertEqual(permissions(of: streamFile), 0o600)
  }

  func testALinkInPlaceOfTheStreamFileIsRefused() throws {
    let journal = try openWriter()
    let elsewhere = scratch.file("elsewhere.log")
    try Data().write(to: elsewhere)
    try FileManager.default.createSymbolicLink(at: streamFile, withDestinationURL: elsewhere)

    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])) {
      XCTAssertEqual($0 as? JournalError, .notARegularFile(path: self.streamFile.path))
    }
    XCTAssertEqual(try Data(contentsOf: elsewhere), Data())
  }

  /// A file replaced behind the writer's back is not the writer's to fix: it refuses, writes nothing.
  func testAFileReplacedBehindTheWritersBackIsRefused() throws {
    let journal = try openWriter()
    try journal.appendNow(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    let replacement = try fileBytes()
    try FileManager.default.removeItem(at: streamFile)
    try replacement.write(to: streamFile)

    XCTAssertThrowsError(try journal.appendNow(stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b")])) {
      XCTAssertEqual($0 as? JournalError, .changedOutside(path: self.streamFile.path))
    }
    XCTAssertEqual(try fileBytes(), replacement)
  }

  /// One writer per folder within a process too: a second open is read-only until the first closes.
  func testOneWriterPerProcess() throws {
    let first = try openWriter()
    let second = try FileEventJournal.open(folder: folder, lockFile: lockFile)
    opened.append(second)
    XCTAssertEqual(second.access, .readOnly(.anotherWriter))

    first.close()
    XCTAssertEqual(first.access, .readOnly(.closed))
    XCTAssertEqual(try openWriter().access, .writer)
  }
}
