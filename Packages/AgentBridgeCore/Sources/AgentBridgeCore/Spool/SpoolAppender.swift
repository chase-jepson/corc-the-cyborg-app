import Darwin
import Foundation

/// Appends one projected line to an agent's `signals.jsonl` (plan §3.3 #1, A4 addendum, I24): one
/// `O_APPEND` write and no lock of any kind, so a hook never waits on the app or on another hook. A
/// line under 4 KB lands whole or not at all; concurrent hooks never interleave inside a line.
///
/// The file must already sit in its agent folder — the app makes `agents/<id>/` at launch — and must
/// be a plain file: a link is never followed, and anything else (a folder, a pipe) is left alone. The
/// open never waits on a pipe; a stuck volume can still stall it, and the caller's deadline covers that.
public enum SpoolAppender {
  /// A line and its newline stay under 4 KB, so one append is one atomic write.
  public static let maximumLineBytes = 4096

  public enum Outcome: Equatable, Sendable {
    case appended
    /// Not one line ending in its only newline, or over `maximumLineBytes`.
    case notOneLine
    case openFailed(Int32)
    /// A folder, pipe or other non-file sits at the path.
    case notAFile
    case writeFailed(Int32)
    /// The write stopped early; the reader drops a torn line.
    case shortWrite(Int)
  }

  /// One `open(O_APPEND | O_CREAT)` (0600, no link followed), one `write`, one `close`.
  public static func append(_ line: Data, to path: String) -> Outcome {
    guard isOneLine(line) else { return .notOneLine }
    // O_NONBLOCK: a pipe with no reader fails at once (ENXIO) instead of blocking the open.
    let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
    guard descriptor >= 0 else { return .openFailed(errno) }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .notAFile }
    let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written >= 0 else { return .writeFailed(errno) }
    return written == line.count ? .appended : .shortWrite(written)
  }

  static func isOneLine(_ line: Data) -> Bool {
    guard !line.isEmpty, line.count <= maximumLineBytes, line.last == 0x0A else { return false }
    return line.dropLast().firstIndex(of: 0x0A) == nil
  }
}
