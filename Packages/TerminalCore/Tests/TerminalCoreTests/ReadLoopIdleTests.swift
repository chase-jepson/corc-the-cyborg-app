import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// review-i1b's mutant r1d: on the non-blocking master, the read loop must WAIT for output (`poll`)
/// when a read finds nothing, never retry at once — that busy spin burns a whole core for every idle
/// pane while every other test stays green. Measured as the read loop's own thread CPU time.
final class ReadLoopIdleTests: XCTestCase {
  private var sessions: [PTYSession] = []

  override func tearDown() {
    for session in sessions { _ = try? session.terminate(gracePeriod: 0.1) }
    sessions = []
    super.tearDown()
  }

  /// The CPU time (user + system) the thread behind `port` has used, in seconds.
  private static func cpuSeconds(of port: thread_act_t) -> Double? {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    let user = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
    let system = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
    return user + system
  }

  /// The reader thread's mach port, handed over once it runs.
  private final class ReaderThread: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: thread_act_t?

    func set(_ port: thread_act_t) { lock.withLock { stored = port } }
    var port: thread_act_t? { lock.withLock { stored } }
  }

  /// ⟲ A pane whose child prints nothing for a second costs its read loop almost no CPU: the loop
  /// waits on `poll`. A spin would use about the whole second; the bound is a fifth of it.
  func testAnIdlePanesReadLoopDoesNotSpin() throws {
    let session = PTYSession(configuration: .init(harnessPath: "/bin/sleep", arguments: ["5"]))
    try session.start()
    sessions.append(session)
    let reader = ReaderThread()
    let ended = expectation(description: "the read loop ended")
    Thread.detachNewThread {
      reader.set(mach_thread_self())
      _ = try? session.readAll(sink: { _ in })
      ended.fulfill()
    }
    let deadline = Date().addingTimeInterval(5)
    while reader.port == nil, Date() < deadline { usleep(1_000) }
    let port = try XCTUnwrap(reader.port, "the reader thread never started")
    usleep(200_000)  // the loop has read whatever the child printed at start, and waits
    let before = try XCTUnwrap(Self.cpuSeconds(of: port))
    let started = Date()
    Thread.sleep(forTimeInterval: 1)
    let after = try XCTUnwrap(Self.cpuSeconds(of: port))
    let elapsed = Date().timeIntervalSince(started)
    XCTAssertLessThan(
      after - before, 0.2 * elapsed,
      "the idle read loop used \(after - before) s of CPU in \(elapsed) s: it spins instead of waiting")
    _ = try? session.terminate(gracePeriod: 0.1)
    wait(for: [ended], timeout: 5)
    mach_port_deallocate(mach_task_self_, port)
  }
}
