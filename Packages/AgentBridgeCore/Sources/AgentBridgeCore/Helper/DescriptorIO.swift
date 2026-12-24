import Darwin
import Foundation

/// Plain reads and writes on file descriptors, retried on `EINTR`.
enum DescriptorIO {
  static let chunkBytes = 64 * 1024

  /// Everything until end of file. With `keepAtMost`, the bytes past that are read and dropped (so the
  /// writer never blocks on a full pipe) and `isCut` says so. A read error ends the read.
  static func readToEnd(_ descriptor: Int32, keepAtMost limit: Int? = nil) -> (data: Data, isCut: Bool) {
    var data = Data()
    var isCut = false
    var buffer = [UInt8](repeating: 0, count: chunkBytes)
    while true {
      let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { break }
      let room = limit.map { max(0, $0 - data.count) } ?? count
      if room < count { isCut = true }
      if room > 0 { data.append(contentsOf: buffer[0..<min(room, count)]) }
    }
    return (data, isCut)
  }

  /// Writes all of `data`. False on an error, or — for a non-blocking descriptor — when it would block.
  static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
    data.withUnsafeBytes { buffer in
      var done = 0
      while done < buffer.count {
        let written = write(descriptor, buffer.baseAddress! + done, buffer.count - done)
        if written < 0, errno == EINTR { continue }
        guard written > 0 else { return false }
        done += written
      }
      return true
    }
  }

  /// Points `descriptor` at /dev/null for writing (stdout or stderr), so nothing the process writes
  /// there reaches its reader. False when /dev/null could not be opened.
  @discardableResult
  static func silence(_ descriptor: Int32) -> Bool {
    let null = open("/dev/null", O_WRONLY | O_CLOEXEC)
    guard null >= 0 else { return false }
    defer { if null != descriptor { close(null) } }
    return dup2(null, descriptor) >= 0
  }
}
