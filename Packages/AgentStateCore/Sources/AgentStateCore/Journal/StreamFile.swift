import Darwin
import Foundation

/// What a reader or the writer knows of one stream file: the records of its committed lines, the
/// revisions each command made, and how many bytes those lines take.
struct StreamFileState {
  var records: [EventRecord] = []
  var commands: [UUID: ClosedRange<UInt64>] = [:]
  /// Bytes through the newline of the last committed line.
  var committedLength: UInt64 = 0
  var lineCount = 0
  /// The file these lines came from; nil while there is no file.
  var fileID: FileID?

  var head: UInt64 { records.last?.revision ?? 0 }

  /// The payloads of `revisions`, which this state holds.
  func payloads(in revisions: ClosedRange<UInt64>) -> [Data] {
    records[Int(revisions.lowerBound - 1)...Int(revisions.upperBound - 1)].map(\.payload)
  }

  /// Adds one committed line of `bytes` bytes (its newline included). In place on purpose: a stream is
  /// folded line by line, and a fresh copy per line made loading a stream quadratic.
  mutating func add(_ line: JournalLine, payloads: [Data], stream: JournalStream, bytes: Int) {
    records += payloads.enumerated().map { offset, payload in
      EventRecord(stream: stream, revision: line.first + UInt64(offset), commandID: line.command, payload: payload)
    }
    commands[line.command] = line.revisions
    committedLength += UInt64(bytes)
    lineCount += 1
  }
}

/// A file for good while it stays in place: a replaced file has a new inode.
struct FileID: Hashable {
  let device: Int32
  let inode: UInt64
}

/// Reads and appends one stream file (`<journal folder>/<stream>.log`). Each call grows the caller's
/// state in place; after a throw the caller drops it and reads the file again.
enum StreamFile {
  /// Brings `state` up to date with the file's committed lines. A file that was replaced or cut shorter
  /// is read again from the start; no file reads as an empty stream. Throws `corrupt` for any committed
  /// line that can't be used — it is never skipped. `refusingWholeTail`: throw `changedOutside` when the
  /// bytes after the last newline decode as a whole line (only a caller holding the lock may ask: for a
  /// reader they may be a line still being written).
  static func refresh(_ state: inout StreamFileState, stream: JournalStream, url: URL, refusingWholeTail: Bool) throws {
    let path = url.path
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else {
      let failure = errno
      guard failure == ENOENT else {
        throw failure == ELOOP ? JournalError.notARegularFile(path: path) : JournalError.ioFailed(path: path, code: failure)
      }
      state = StreamFileState()
      return
    }
    defer { close(descriptor) }
    let (id, size) = try regularFile(descriptor, path: path)
    if state.fileID != id || size < state.committedLength {
      state = StreamFileState()
    }
    state.fileID = id
    guard size > state.committedLength else { return }
    let count = Int(size - state.committedLength)
    let bytes = try PrivateFiles.readBytes(descriptor, from: state.committedLength, count: count, path: path)
    let tail = try fold(bytes, into: &state, stream: stream)
    if refusingWholeTail, !tail.isEmpty, (try? JournalLine.decode(tail)) != nil {
      throw JournalError.changedOutside(path: path)
    }
  }

  /// Adds every complete line of `bytes` (read from `state.committedLength` on) to `state`, and returns
  /// the bytes after the last newline: a torn line — or one still being written — left out.
  @discardableResult
  static func fold(_ bytes: Data, into state: inout StreamFileState, stream: JournalStream) throws -> Data {
    var start = bytes.startIndex
    while let newline = bytes[start...].firstIndex(of: 0x0A) {
      let lineNumber = state.lineCount + 1
      let decoded: (line: JournalLine, payloads: [Data])
      do {
        decoded = try JournalLine.decode(bytes[start..<newline])
      } catch let problem as JournalLine.Problem {
        throw JournalError.corrupt(stream: stream.name, line: lineNumber, reason: problem.reason)
      }
      guard decoded.line.first == state.head + 1 else {
        let reason = "it starts at revision \(decoded.line.first), not \(state.head + 1)"
        throw JournalError.corrupt(stream: stream.name, line: lineNumber, reason: reason)
      }
      guard state.commands[decoded.line.command] == nil else {
        throw JournalError.corrupt(stream: stream.name, line: lineNumber, reason: "it repeats an earlier write")
      }
      state.add(decoded.line, payloads: decoded.payloads, stream: stream, bytes: newline - start + 1)
      start = bytes.index(after: newline)
    }
    return bytes[start...]
  }

  /// Writes `encoded` (one line) after `state`'s committed lines, flushes it to disk, and adds it to
  /// `state`. A torn line left by an earlier write that never finished is cut first, so the new line
  /// starts on its own; a failed write is cut back out. `flush` runs after the write and before the
  /// line counts as written (`PrivateFiles.flushToDisk`).
  static func append(
    _ line: JournalLine, encoded: Data, payloads: [Data], to state: inout StreamFileState, stream: JournalStream,
    url: URL, flush: (Int32) -> Bool
  ) throws {
    let path = url.path
    let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, PrivateFiles.fileMode)
    guard descriptor >= 0 else {
      let failure = errno
      throw failure == ELOOP ? JournalError.notARegularFile(path: path) : JournalError.ioFailed(path: path, code: failure)
    }
    defer { close(descriptor) }
    let (id, size) = try regularFile(descriptor, path: path)
    let isNewFile = state.fileID == nil
    // This process is the only writer; any other change came from outside and is not ours to undo.
    guard isNewFile ? size == 0 : (state.fileID == id && size >= state.committedLength) else {
      throw JournalError.changedOutside(path: path)
    }
    if size > state.committedLength {
      try cutTornLine(descriptor, from: state.committedLength, size: size, path: path)
    }
    try keepPrivate(descriptor, path: path)
    do {
      try PrivateFiles.writeAll(encoded, to: descriptor, at: state.committedLength, path: path)
      guard flush(descriptor) else { throw JournalError.ioFailed(path: path, code: errno) }
    } catch {
      // If even this fails, the caller drops its state and reads the file again.
      _ = ftruncate(descriptor, off_t(state.committedLength))
      throw error
    }
    if isNewFile { PrivateFiles.flushFolder(of: url) }
    state.add(line, payloads: payloads, stream: stream, bytes: encoded.count)
    state.fileID = id
  }

  /// Cuts the bytes past the last committed line, which only a write that never finished leaves. A torn
  /// line never holds a newline (only the last byte of a line is one), so a newline there is a whole line
  /// someone else wrote — another writer that got past the lock. And a torn line never decodes as a
  /// whole, checksummed line: one that does lost its newline to an outside edit, and a reader may already
  /// have folded it. Both are refused, never cut.
  private static func cutTornLine(_ descriptor: Int32, from committed: UInt64, size: UInt64, path: String) throws {
    let tail = try PrivateFiles.readBytes(descriptor, from: committed, count: Int(size - committed), path: path)
    guard !tail.contains(0x0A) else { throw JournalError.changedOutside(path: path) }
    guard (try? JournalLine.decode(tail)) == nil else { throw JournalError.changedOutside(path: path) }
    guard ftruncate(descriptor, off_t(committed)) == 0 else { throw JournalError.ioFailed(path: path, code: errno) }
  }

  private static func regularFile(_ descriptor: Int32, path: String) throws -> (FileID, UInt64) {
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { throw JournalError.ioFailed(path: path, code: errno) }
    guard info.st_mode & S_IFMT == S_IFREG else { throw JournalError.notARegularFile(path: path) }
    return (FileID(device: info.st_dev, inode: info.st_ino), UInt64(info.st_size))
  }

  /// Sets the file back to 0600 if something widened it.
  private static func keepPrivate(_ descriptor: Int32, path: String) throws {
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { throw JournalError.ioFailed(path: path, code: errno) }
    if info.st_mode & 0o777 != PrivateFiles.fileMode, fchmod(descriptor, PrivateFiles.fileMode) != 0 {
      throw JournalError.ioFailed(path: path, code: errno)
    }
  }
}
