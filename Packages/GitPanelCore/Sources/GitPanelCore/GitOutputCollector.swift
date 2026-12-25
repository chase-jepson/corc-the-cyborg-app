import Darwin
import Foundation

/// Reads git's stdout and stderr — and feeds its stdin — together on the CALLING thread with
/// `poll(2)`. No reader threads from a shared pool, so a stray process holding git's pipes costs
/// nothing beyond this run; and input is written only as git reads it, so a large input can't
/// deadlock against output git is blocked writing.
///
/// Both output pipes are read as data arrives (a full, unread pipe would block git). After git
/// exits, they get `grace` more to reach end-of-file — a hook that backgrounds a child
/// (`sleep 60 &`) hands that child git's pipes, and it may never close them — and at most
/// `maxBytesAfterExit` more per pipe. Then a non-blocking sweep takes whatever git left in the pipe
/// buffers, and every pipe end is closed.
enum GitOutputCollector {
  struct Output {
    let stdout: Data
    let stderr: Data
    /// False when git exited (or closed its input) before reading all of it.
    let wroteAllInput: Bool
    /// False when reading a pipe failed: the output may be cut short.
    let readAllOutput: Bool
  }

  /// How long the pipes may stay open after git has exited.
  static let grace: TimeInterval = 1
  /// The most each output pipe may still deliver after git has exited (a stray child's output).
  static let maxBytesAfterExit = 1_024 * 1_024
  private static let pollIntervalMilliseconds: Int32 = 50
  private static let chunkBytes = 64 * 1_024

  static func collect(
    stdout: FileHandle, stderr: FileHandle, stdin: (FileHandle, Data)?, exit: GitProcessExit,
    cancellation: GitRunCancellation?
  ) throws -> Output {
    defer {
      try? stdout.close()
      try? stderr.close()
    }
    var pipes = [OutputPipe(stdout.fileDescriptor), OutputPipe(stderr.fileDescriptor)]
    var input = stdin.map { InputPipe($0.0, data: $0.1) }
    defer { input?.close() }
    var exitedAt: Date?
    while pipes.contains(where: \.isOpen) {
      if exitedAt == nil, exit.hasExited {
        exitedAt = Date()
        for index in pipes.indices { pipes[index].startCountingAfterExit() }
        input?.close()
      }
      if let exitedAt {
        if cancellation?.isCancelled == true || Date().timeIntervalSince(exitedAt) >= grace { break }
      }
      pollOnce(&pipes, &input)
    }
    for index in pipes.indices where pipes[index].isOpen {
      pipes[index].sweep()
    }
    return Output(stdout: pipes[0].data, stderr: pipes[1].data, wroteAllInput: input?.isComplete ?? true,
      readAllOutput: !pipes.contains(where: \.failed))
  }

  private static func pollOnce(_ pipes: inout [OutputPipe], _ input: inout InputPipe?) {
    let open = pipes.indices.filter { pipes[$0].isOpen }
    var descriptors = open.map { pollfd(fd: pipes[$0].descriptor, events: Int16(POLLIN), revents: 0) }
    let feedsInput = input?.isOpen == true
    if feedsInput, let input {
      descriptors.append(pollfd(fd: input.descriptor, events: Int16(POLLOUT), revents: 0))
    }
    let ready = poll(&descriptors, nfds_t(descriptors.count), pollIntervalMilliseconds)
    guard ready > 0 else { return }
    for (slot, index) in open.enumerated() where descriptors[slot].revents != 0 {
      pipes[index].readAvailable()
    }
    if feedsInput, descriptors[descriptors.count - 1].revents != 0 {
      input?.writeAvailable()
    }
  }

  /// One output pipe's read end and what has been read from it.
  private struct OutputPipe {
    let descriptor: Int32
    var data = Data()
    var isOpen = true
    private(set) var failed = false
    /// Bytes still accepted once git has exited; nil while it runs.
    private var remainingAfterExit: Int?

    init(_ descriptor: Int32) {
      self.descriptor = descriptor
    }

    mutating func startCountingAfterExit() {
      remainingAfterExit = GitOutputCollector.maxBytesAfterExit
    }

    /// One read after `poll` said the pipe is readable (data, or end-of-file).
    mutating func readAvailable() {
      var buffer = [UInt8](repeating: 0, count: GitOutputCollector.chunkBytes)
      let count = read(descriptor, &buffer, buffer.count)
      if count > 0 {
        append(buffer[0..<count])
      } else if count == 0 {
        isOpen = false
      } else if errno != EINTR, errno != EAGAIN {
        failed = true
        isOpen = false
      }
    }

    /// Reads without blocking until the pipe is empty (`EAGAIN`), closed, or at the cap.
    mutating func sweep() {
      _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
      var buffer = [UInt8](repeating: 0, count: GitOutputCollector.chunkBytes)
      while isOpen {
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
          append(buffer[0..<count])
        } else if count < 0, errno == EINTR {
          continue
        } else {
          if count < 0, errno != EAGAIN { failed = true }
          break
        }
      }
      isOpen = false
    }

    private mutating func append(_ bytes: ArraySlice<UInt8>) {
      guard let remaining = remainingAfterExit else {
        data.append(contentsOf: bytes)
        return
      }
      data.append(contentsOf: bytes.prefix(remaining))
      remainingAfterExit = remaining - min(remaining, bytes.count)
      if remainingAfterExit == 0 { isOpen = false }
    }
  }

  /// git's stdin write end: written without blocking as git reads, never raising SIGPIPE.
  private struct InputPipe {
    let handle: FileHandle
    let data: Data
    private var offset = 0
    private(set) var isOpen = true
    private var failed = false

    var descriptor: Int32 { handle.fileDescriptor }
    var isComplete: Bool { !failed && offset == data.count }

    init(_ handle: FileHandle, data: Data) {
      self.handle = handle
      self.data = data
      _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
      _ = fcntl(handle.fileDescriptor, F_SETFL, fcntl(handle.fileDescriptor, F_GETFL) | O_NONBLOCK)
      if data.isEmpty { close() }
    }

    mutating func writeAvailable() {
      let count = data.withUnsafeBytes { raw -> Int in
        let end = min(offset + GitOutputCollector.chunkBytes, data.count)
        return write(descriptor, raw.baseAddress! + offset, end - offset)
      }
      if count > 0 {
        offset += count
        if offset == data.count { close() }
      } else if count < 0, errno != EINTR, errno != EAGAIN {
        failed = true
        close()
      }
    }

    /// Closing tells git its input is done; closing early (git exited) leaves `isComplete` false.
    mutating func close() {
      guard isOpen else { return }
      isOpen = false
      try? handle.close()
    }
  }
}

/// Git's exit, signalled from `Process.terminationHandler`.
final class GitProcessExit: @unchecked Sendable {
  private let lock = NSLock()
  private let exited = DispatchSemaphore(value: 0)
  private var hasExitedValue = false

  var hasExited: Bool { lock.withLock { hasExitedValue } }

  func signal() {
    lock.withLock { hasExitedValue = true }
    exited.signal()
  }

  /// Blocks until git has exited (returns at once if it already has).
  func wait() {
    exited.wait()
    exited.signal()
  }
}
