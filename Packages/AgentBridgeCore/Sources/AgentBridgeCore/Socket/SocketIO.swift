import Darwin
import Foundation

/// Unix-domain stream sockets with hard deadlines: every connect, read and write here gives up when its
/// deadline passes, so neither side of the bridge can hang on the other.
enum SocketIO {
  enum Failure: Error, Equatable {
    /// Nobody serves the path (no file, nothing listening), or the path can't be bound.
    case notReachable
    case timedOut
    /// The line passed its cap before its newline.
    case tooLarge
    /// The other side closed before a full line.
    case closed
    case failed(Int32)
  }

  /// A new non-blocking, close-on-exec stream socket that raises no SIGPIPE.
  static func makeSocket() throws(Failure) -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw .failed(errno) }
    var on: Int32 = 1
    let isReady = fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
      && fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0
      && setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
    guard isReady else {
      let code = errno
      close(descriptor)
      throw .failed(code)
    }
    return descriptor
  }

  /// Runs `body` with `path` as a `sockaddr_un`; nil when the path does not fit.
  static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
    var address = sockaddr_un()
    let bytes = Array(path.utf8)
    guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    return withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
  }

  /// A connected socket to `path`. A Unix connect usually completes at once or fails; one still in
  /// progress is waited for until the deadline.
  static func connect(to path: String, deadline: Date) throws(Failure) -> Int32 {
    let descriptor = try makeSocket()
    do throws(Failure) {
      guard let result = withAddress(path, { Darwin.connect(descriptor, $0, $1) }) else { throw Failure.notReachable }
      if result != 0 {
        let code = errno
        guard code == EINPROGRESS || code == EINTR else { throw Self.connectFailure(code) }
        try wait(descriptor, for: Int16(POLLOUT), until: deadline)
        var pending: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &pending, &size) == 0 else { throw Failure.failed(errno) }
        if pending != 0 { throw Self.connectFailure(pending) }
      }
      return descriptor
    } catch {
      close(descriptor)
      throw error
    }
  }

  private static func connectFailure(_ code: Int32) -> Failure {
    [ENOENT, ECONNREFUSED, ENOTDIR, ENOTSOCK, EACCES, EPERM].contains(code) ? .notReachable : .failed(code)
  }

  /// Writes all of `data` before `deadline`.
  static func write(_ data: Data, to descriptor: Int32, deadline: Date) throws(Failure) {
    var done = 0
    while done < data.count {
      let written = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress! + done, $0.count - done) }
      if written > 0 {
        done += written
        continue
      }
      let code = errno
      guard written < 0, code == EAGAIN || code == EINTR else { throw code == EPIPE ? .closed : .failed(code) }
      try wait(descriptor, for: Int16(POLLOUT), until: deadline)
    }
  }

  /// One line, newline excluded, of at most `cap` bytes, before `deadline`. Bytes after the newline
  /// are not expected: one call, one line.
  static func readLine(from descriptor: Int32, cap: Int, deadline: Date) throws(Failure) -> Data {
    var line = Data()
    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    while true {
      let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
      if count > 0 {
        let chunk = buffer[0..<count]
        if let newline = chunk.firstIndex(of: 0x0A) {
          line.append(contentsOf: chunk[..<newline])
          guard line.count <= cap else { throw .tooLarge }
          return line
        }
        line.append(contentsOf: chunk)
        guard line.count <= cap else { throw .tooLarge }
        continue
      }
      if count == 0 { throw .closed }
      let code = errno
      guard code == EAGAIN || code == EINTR else { throw .failed(code) }
      try wait(descriptor, for: Int16(POLLIN), until: deadline)
    }
  }

  /// Waits until `descriptor` is ready for `events`, or throws `timedOut` at the deadline.
  private static func wait(_ descriptor: Int32, for events: Int16, until deadline: Date) throws(Failure) {
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { throw .timedOut }
    var entry = pollfd(fd: descriptor, events: events, revents: 0)
    let milliseconds = Int32(min(remaining * 1000, Double(Int32.max)).rounded(.up))
    let ready = poll(&entry, 1, max(1, milliseconds))
    if ready < 0, errno != EINTR { throw .failed(errno) }
    if ready == 0, deadline.timeIntervalSinceNow <= 0 { throw .timedOut }
  }
}
