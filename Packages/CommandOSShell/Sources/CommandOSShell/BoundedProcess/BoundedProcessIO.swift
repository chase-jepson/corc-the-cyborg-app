import Darwin
import Foundation

/// Writes stdin without ever blocking: the write end is non-blocking and each write happens only
/// when poll(2) says the pipe has room, inside the deadline loop. A child that never reads cannot
/// hold the run past its deadline (a pipe takes 64 KB; PB0 V5).
struct InputWriter {
  private var descriptor: Int32?
  private let data: Data
  private let closesAtEnd: Bool
  private(set) var bytesWritten = 0

  init(descriptor: Int32, data: Data, closesAtEnd: Bool) {
    self.descriptor = descriptor
    self.data = data
    self.closesAtEnd = closesAtEnd
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    if data.isEmpty, closesAtEnd { close() }
  }

  /// The descriptor to poll for room, while bytes remain.
  var pendingDescriptor: Int32? {
    bytesWritten < data.count ? descriptor : nil
  }

  mutating func writeAvailable() {
    guard let descriptor, bytesWritten < data.count else { return }
    let offset = bytesWritten
    let count = data.withUnsafeBytes { raw in
      write(descriptor, raw.baseAddress! + offset, min(raw.count - offset, 64 * 1_024))
    }
    if count > 0 {
      bytesWritten += count
      if bytesWritten == data.count, closesAtEnd { close() }
    } else if count < 0, errno != EAGAIN, errno != EINTR {
      // EPIPE (no SIGPIPE: F_SETNOSIGPIPE): the child closed its stdin. The rest is dropped.
      close()
    }
  }

  /// EOF for the child. Idempotent.
  mutating func close() {
    guard let descriptor else { return }
    Darwin.close(descriptor)
    self.descriptor = nil
  }
}

/// Reads both output pipes with poll(2) and writes stdin when it has room. Keeps at most the caps of
/// each stream (the head) and hands every new stdout chunk to the caller; the pipes are always
/// drained, so a chatty child never blocks on a full pipe.
struct OutputReader {
  private(set) var stdout = Data()
  private(set) var stderr = Data()
  private let descriptors: [Int32]
  private let limits: [Int]
  private var open: [Bool] = [true, true]

  init(stdout: Int32, stderr: Int32, stdoutLimit: Int, stderrLimit: Int) {
    descriptors = [stdout, stderr]
    limits = [stdoutLimit, stderrLimit]
  }

  var isDrained: Bool { !open.contains(true) }

  /// One poll of at most 50 ms. Returns the stdout bytes read (all of them, kept or not).
  mutating func pollOnce(input: inout InputWriter) -> Data {
    let indices = open.indices.filter { open[$0] }
    var fds = indices.map { pollfd(fd: descriptors[$0], events: Int16(POLLIN), revents: 0) }
    if let pending = input.pendingDescriptor {
      fds.append(pollfd(fd: pending, events: Int16(POLLOUT), revents: 0))
    }
    guard !fds.isEmpty else {
      usleep(20_000)
      return Data()
    }
    guard poll(&fds, nfds_t(fds.count), 50) > 0 else { return Data() }
    var received = Data()
    for (slot, index) in indices.enumerated() where fds[slot].revents != 0 {
      received.append(readOnce(index).stdout)
    }
    if fds.count > indices.count, fds[indices.count].revents != 0 { input.writeAvailable() }
    return received
  }

  /// Non-blocking read of whatever is left, after the child has exited. Returns the stdout bytes.
  mutating func sweep() -> Data {
    var received = Data()
    for index in open.indices where open[index] {
      _ = fcntl(descriptors[index], F_SETFL, fcntl(descriptors[index], F_GETFL) | O_NONBLOCK)
      while open[index] {
        let (bytes, hasMore) = readOnce(index)
        received.append(bytes)
        if !hasMore { break }
      }
    }
    return received
  }

  /// One read(2): the stdout bytes read (empty for stderr), and whether another read may give more
  /// right now.
  private mutating func readOnce(_ index: Int) -> (stdout: Data, hasMore: Bool) {
    var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
    let count = read(descriptors[index], &buffer, buffer.count)
    guard count > 0 else {
      if count == 0 || (errno != EINTR && errno != EAGAIN) { open[index] = false }
      return (Data(), count < 0 && errno == EINTR)
    }
    let bytes = buffer[0..<count]
    if index == 0 {
      stdout.append(contentsOf: bytes.prefix(max(0, limits[0] - stdout.count)))
      return (Data(bytes), true)
    }
    stderr.append(contentsOf: bytes.prefix(max(0, limits[1] - stderr.count)))
    return (Data(), true)
  }
}

/// Splits stdout into lines across reads. A line longer than `maximumLength` is cut there.
struct LineSplitter {
  let maximumLength: Int
  private var pending = Data()

  init(maximumLength: Int) {
    self.maximumLength = maximumLength
  }

  /// The complete lines in `chunk` plus what was pending, without their newlines.
  mutating func take(_ chunk: Data) -> [Data] {
    var lines: [Data] = []
    var start = chunk.startIndex
    while let newline = chunk[start...].firstIndex(of: 0x0A) {
      appendBounded(chunk[start..<newline])
      lines.append(pending)
      pending = Data()
      start = chunk.index(after: newline)
    }
    appendBounded(chunk[start...])
    return lines
  }

  /// The last unterminated line, if any.
  mutating func flush() -> Data? {
    defer { pending = Data() }
    return pending.isEmpty ? nil : pending
  }

  private mutating func appendBounded(_ bytes: Data.SubSequence) {
    pending.append(contentsOf: bytes.prefix(max(0, maximumLength - pending.count)))
  }
}
