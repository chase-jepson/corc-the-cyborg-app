import Darwin
import Foundation
import XCTest

@testable import AgentStateCore

/// A folder of its own under /private/tmp (fixtures use /private/tmp only), short enough that a socket
/// path inside it binds. Removed by `remove()` in tearDown.
final class Scratch {
  let url: URL

  init() throws {
    let name = "agentstatecore-" + UUID().uuidString.prefix(8).lowercased()
    url = URL(fileURLWithPath: "/private/tmp/" + name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  func folder(_ path: String) -> URL { url.appendingPathComponent(path, isDirectory: true) }

  func file(_ path: String) -> URL { url.appendingPathComponent(path, isDirectory: false) }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }
}

/// The permission bits of `url`, not following a link.
func permissions(of url: URL) -> mode_t? {
  var info = stat()
  guard lstat(url.path, &info) == 0 else { return nil }
  return info.st_mode & 0o777
}

func bytes(_ text: String) -> Data { Data(text.utf8) }

func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

/// Appends raw bytes to a file, as a crash or a stray editor would leave them.
func appendRaw(_ data: Data, to url: URL) throws {
  let handle = try FileHandle(forWritingTo: url)
  defer { try? handle.close() }
  try handle.seekToEnd()
  try handle.write(contentsOf: data)
}

/// A string in a thread-safe box, for a reader thread to hand back.
final class LockedLines: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  func append(_ line: String) { lock.withLock { storage.append(line) } }

  var lines: [String] { lock.withLock { storage } }
}

/// The `journal-probe` helper as a second CommandOS sharing the data folder (Review Focus 5). Every
/// wait is bounded; `quit()` closes its stdin and kills it if it does not leave in time.
final class SecondProcess {
  static let answerTimeout: TimeInterval = 10

  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let received = LockedLines()
  private let arrived = DispatchSemaphore(value: 0)

  init(_ arguments: [String]) throws {
    process.executableURL = Self.probeURL
    process.arguments = arguments
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let reader = output.fileHandleForReading
    let received = received
    let arrived = arrived
    Thread.detachNewThread {
      var pending = Data()
      while true {
        let chunk = reader.availableData
        if chunk.isEmpty { break }
        pending.append(chunk)
        while let newline = pending.firstIndex(of: 0x0A) {
          received.append(text(pending[pending.startIndex..<newline]))
          pending = Data(pending[pending.index(after: newline)...])
          arrived.signal()
        }
      }
    }
  }

  /// The built helper beside the test bundle (`swift test` builds it: the test target depends on it).
  static var probeURL: URL {
    Bundle(for: SecondProcess.self).bundleURL.deletingLastPathComponent().appendingPathComponent("journal-probe")
  }

  /// The first `count` lines it printed, or nil when they did not come within the timeout.
  func lines(_ count: Int) -> [String]? {
    let deadline = DispatchTime.now() + Self.answerTimeout
    while received.lines.count < count {
      guard arrived.wait(timeout: deadline) == .success else { return nil }
    }
    return Array(received.lines.prefix(count))
  }

  /// Waits for it to exit by itself, at most the timeout.
  func waitForExit() -> Int32? {
    let deadline = Date().addingTimeInterval(Self.answerTimeout)
    while process.isRunning, Date() < deadline { usleep(10_000) }
    return process.isRunning ? nil : process.terminationStatus
  }

  /// Closes its stdin (it lets go and exits), then kills it if it is still there after the timeout.
  func quit() {
    try? input.fileHandleForWriting.close()
    if waitForExit() == nil { kill9() }
  }

  /// Ends it at once, as a crash would; the kernel drops its locks.
  func kill9() {
    guard process.isRunning else { return }
    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
  }

  var isRunning: Bool { process.isRunning }
}
