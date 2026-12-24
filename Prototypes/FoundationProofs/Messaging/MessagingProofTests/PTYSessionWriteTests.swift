import Darwin
import Foundation
import XCTest

@testable import MessagingPrototype

/// Gap A (executor-spare5): `PTYSession.write(_:)` — the INPUT direction the Task-5 prompt-boundary
/// transport needs to inject an envelope into a live session (O-3). Additive to the Task-4 PTY substrate,
/// compiled into the Messaging target via O-11, and proven HERE (in the messaging proof) OFFLINE — no
/// provider session, no live usage. The child is `/bin/cat`: on a raw PTY (ECHO/OPOST/ICRNL cleared) it
/// echoes stdin→stdout byte-for-byte, so the master read-side reconstruction must equal exactly what
/// `write` put on the master. The mutation seam in `write` (truncated span) is caught by the byte-exact
/// assertion below (RED run recorded in the messaging evidence report).
final class PTYSessionWriteTests: XCTestCase {

  /// A representative injection payload: herdr bracketed-paste wrappers around a COMMANDOS-MSG line,
  /// then the delayed-Enter carriage return — the exact byte shapes the live transport writes, plus an
  /// embedded newline to prove no CR/NL translation sneaks in through the write path.
  private static let payload = Data(
    ("\u{1b}[200~" + "COMMANDOS-MSG\n{\"body\":\"héllo — 世界\"}" + "\u{1b}[201~" + "\r").utf8)

  func testWriteDeliversBytesToChildByteExact() throws {
    let session = try startCatSession()
    let collector = ByteCollector()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      _ = try? session.readAll { frame in collector.append(frame.bytes) }
      done.signal()
    }

    try session.write(Self.payload)

    // cat echoes promptly; poll the master read-side reconstruction until it equals the sent bytes.
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline && collector.bytes.count < Self.payload.count {
      usleep(5_000)
    }
    let received = collector.bytes
    // Byte-exact: every byte written reached the child and came back unchanged (MUTATION POINT: a
    // truncated write drops a byte per write and this equality goes RED).
    XCTAssertEqual(received, Self.payload, "the child received exactly the bytes write() put on the master")

    // End the child (identity-validated SIGTERM) so the read loop reaches EOF and the reader joins.
    _ = try? session.terminate()
    XCTAssertNotEqual(done.wait(timeout: .now() + 10), .timedOut, "the read loop finished after terminate")
  }

  func testWorkingDirectoryRunsChildInThatDirectory() throws {
    // A launched provider session must run inside its seeded proof workspace (where CLAUDE.md +
    // .claude/settings.json hooks live). `/bin/pwd` prints its working directory; `/usr` is a real,
    // non-symlinked path so the comparison is unambiguous. MUTATION POINT (chdir): dropping the child
    // chdir runs pwd in the parent's directory and this equality goes RED.
    let session = PTYSession(
      configuration: PTYSession.Configuration(
        harnessPath: "/bin/pwd", arguments: [], environment: ["PATH": "/usr/bin:/bin"],
        lineDiscipline: .raw, workingDirectory: "/usr"))
    try session.start()
    let collector = ByteCollector()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      _ = try? session.readAll { frame in collector.append(frame.bytes) }
      done.signal()
    }
    XCTAssertNotEqual(done.wait(timeout: .now() + 10), .timedOut, "pwd finished")
    let output = String(decoding: collector.bytes, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertEqual(output, "/usr", "the child ran in the requested working directory")
  }

  func testWriteBeforeStartThrowsNotStarted() {
    let session = PTYSession(
      configuration: PTYSession.Configuration(harnessPath: "/bin/cat", arguments: []))
    XCTAssertThrowsError(try session.write(Data([0x41]))) { error in
      XCTAssertEqual(error as? PTYSessionError, .notStarted, "write before start refuses, never a blind fd write")
    }
  }

  // MARK: - Helpers

  private func startCatSession() throws -> PTYSession {
    // `/bin/cat` with no args copies stdin→stdout. Raw discipline (the default) means the slave does no
    // ECHO, no ONLCR, no ICRNL — so the master round-trip is byte-exact.
    let configuration = PTYSession.Configuration(
      harnessPath: "/bin/cat",
      arguments: [],
      environment: ["PATH": "/usr/bin:/bin"],
      lineDiscipline: .raw)
    let session = PTYSession(configuration: configuration)
    try session.start()
    return session
  }
}

/// Thread-safe byte accumulator for the background read loop (the Terminal proof's FrameCollector lives
/// in a different test target, so the messaging proof carries its own minimal one).
private final class ByteCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = Data()

  func append(_ bytes: Data) {
    lock.lock()
    storage.append(bytes)
    lock.unlock()
  }

  var bytes: Data {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}
