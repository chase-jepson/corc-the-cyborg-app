import Darwin
import Foundation

/// Hands the status-line stdin on to the user's command (plan §3.3 #2): the same bytes on fd 0, staged
/// so that putting them there never blocks. Up to `pipeLimit` bytes go into a pipe written without
/// blocking; more — or a pipe that would block — go into a temp file that is unlinked at once.
enum StdinStaging {
  static let pipeLimit = 64 * 1024
  static let temporaryPrefix = ".commandos-statusline-"

  /// A descriptor that reads exactly `bytes` from its start, or nil when no stage worked. The caller
  /// moves it to fd 0 and closes it.
  static func stage(_ bytes: Data, temporaryFolders: [String]) -> Int32? {
    if bytes.count <= pipeLimit, let reader = pipe(holding: bytes) { return reader }
    for folder in temporaryFolders {
      if let file = unlinkedFile(holding: bytes, in: folder) { return file }
    }
    return nil
  }

  /// The read end of a pipe that holds `bytes` and has no writer left (its reader sees end of file).
  private static func pipe(holding bytes: Data) -> Int32? {
    var ends: [Int32] = [0, 0]
    guard Darwin.pipe(&ends) == 0 else { return nil }
    let (reader, writer) = (ends[0], ends[1])
    let flags = fcntl(writer, F_GETFL)
    let isStaged = flags >= 0 && fcntl(writer, F_SETFL, flags | O_NONBLOCK) == 0 && DescriptorIO.writeAll(bytes, to: writer)
    close(writer)
    guard isStaged else {
      close(reader)
      return nil
    }
    return reader
  }

  /// A 0600 file in `folder` with no name left, holding `bytes`, positioned at its start.
  private static func unlinkedFile(holding bytes: Data, in folder: String) -> Int32? {
    var template = Array((folder + "/" + temporaryPrefix + "XXXXXX").utf8CString)
    let descriptor = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
    guard descriptor >= 0 else { return nil }
    template.withUnsafeBufferPointer { _ = unlink($0.baseAddress!) }
    guard DescriptorIO.writeAll(bytes, to: descriptor), lseek(descriptor, 0, SEEK_SET) == 0 else {
      close(descriptor)
      return nil
    }
    return descriptor
  }
}
