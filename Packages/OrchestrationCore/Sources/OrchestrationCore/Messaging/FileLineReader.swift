import Darwin
import Foundation

/// A file read a line at a time through one bounded buffer (review-f2 N3): a Claude transcript of up to
/// 512 MB is never held whole. Memory stays at one chunk plus the longest line. A line that two reads
/// split is joined before it is handed on; empty lines are skipped.
enum FileLineReader {
  /// How a read ended.
  enum Outcome: Sendable, Equatable {
    /// Every line was handed on.
    case finished
    /// `eachLine` asked to stop.
    case stopped
    /// Missing, not a regular file, over `maximumBytes` (also when it grew past that while read), a line
    /// over `maximumLineBytes`, or a read error.
    case unreadable
  }

  /// One read's size.
  static let chunkBytes = 1 << 20

  /// Hands each line of the file at `path` (a link is followed) to `eachLine`, in order, until it returns
  /// false. Non-blocking, so a FIFO put in the file's place never stalls the read.
  static func forEachLine(
    inFileAt path: String, maximumBytes: Int, maximumLineBytes: Int, chunkBytes: Int = chunkBytes,
    _ eachLine: (Data) -> Bool
  ) -> Outcome {
    let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return .unreadable }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maximumBytes else {
      return .unreadable
    }
    var buffer = [UInt8](repeating: 0, count: max(chunkBytes, 1))
    var line = Data()
    var total = 0
    while true {
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { return .unreadable }
      guard count > 0 else { break }
      total += count
      guard total <= maximumBytes else { return .unreadable }
      var start = 0
      while let newline = buffer[start..<count].firstIndex(of: 0x0A) {
        line.append(contentsOf: buffer[start..<newline])
        guard line.count <= maximumLineBytes else { return .unreadable }
        if !line.isEmpty, !eachLine(line) { return .stopped }
        line.removeAll(keepingCapacity: true)
        start = newline + 1
      }
      line.append(contentsOf: buffer[start..<count])
      guard line.count <= maximumLineBytes else { return .unreadable }
    }
    if !line.isEmpty, !eachLine(line) { return .stopped }
    return .finished
  }
}
