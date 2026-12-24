import Darwin
import Foundation

/// Why a journal refused an append or a read. `description` is the plain reason a pane or log shows.
public enum JournalError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The caller's `expectedRevision` is not the stream head; `actual` is the real head.
  case revisionConflict(expected: UInt64, actual: UInt64)
  case emptyEvents
  case appendTooLarge(bytes: Int, limit: Int)
  /// This journal only reads (`JournalAccess.readOnly`).
  case readOnly(ReadOnlyReason)
  /// A committed line of the stream file can't be used: the stream is refused as a whole, and the
  /// file is never rewritten. `line` is 1-based.
  case corrupt(stream: String, line: Int, reason: String)
  /// The stream file was replaced, cut short, or given a line by something other than this writer.
  /// The writer stops for good (`ReadOnlyReason.changedOutside`) until the journal is opened again.
  case changedOutside(path: String)
  /// A `commandID` the stream already holds came back with other events: not a replay, and nothing is
  /// written. Two different writes must never share a command id.
  case commandReused
  case notARegularFile(path: String)
  case ioFailed(path: String, code: Int32)

  public var description: String {
    switch self {
    case .revisionConflict(let expected, let actual):
      "Someone else wrote first (expected revision \(expected), found \(actual))."
    case .emptyEvents: "There was nothing to write."
    case .appendTooLarge(let bytes, let limit): "One write of \(bytes) bytes is over the \(limit)-byte limit."
    case .readOnly(let reason): reason.description
    case .corrupt(let stream, let line, let reason): "Line \(line) of \(stream).log is damaged: \(reason)."
    case .changedOutside(let path): "\(path) was changed outside Corc."
    case .commandReused: "A write reused the id of an earlier, different write, so it was refused."
    case .notARegularFile(let path): "\(path) is not a regular file."
    case .ioFailed(let path, let code): "Could not use \(path): \(String(cString: strerror(code)))."
    }
  }
}

/// Whether this journal may write.
public enum JournalAccess: Sendable, Equatable {
  /// This process holds the folder's writer lock.
  case writer
  case readOnly(ReadOnlyReason)

  public var isWriter: Bool { self == .writer }
}

public enum ReadOnlyReason: Sendable, Equatable, CustomStringConvertible {
  /// Another process — another Corc sharing the data folder, or a second opener in this one —
  /// holds the writer lock (Review Focus 5).
  case anotherWriter
  /// Opened with `openReadOnly`.
  case requested
  /// `close()` gave the writer lock up.
  case closed
  /// The writer's lock file was removed or replaced, so another process may hold a lock on its new
  /// one: this one stopped writing.
  case lockLost
  /// The stream file was changed outside Corc (`JournalError.changedOutside`): this one stopped
  /// writing rather than build on a file it did not write. Opening the journal again reads the file
  /// as it is now.
  case changedOutside

  public var description: String {
    switch self {
    case .anotherWriter: "Another copy of Corc is writing these records, so this one only reads them."
    case .requested: "These records were opened read-only."
    case .closed: "These records were closed."
    case .lockLost: "The lock on these records was removed, so this copy of Corc stopped writing them."
    case .changedOutside: "These records were changed outside Corc, so this copy of Corc stopped writing them."
    }
  }
}
