import Foundation
import XCTest

@testable import CommandOSShell

/// review-cx LOW-b: the Mac's last wake, as the kernel records it, for a limit read across a sleep.
/// Checked against the `sysctl` tool's own decoding. A Mac that has not slept since boot has no wake
/// time, so `kern.boottime` (always set) checks the decoding of a real value.
final class BoundedProcessLastWakeTests: XCTestCase {
  /// `sysctl -n <name>` for a timeval: "{ sec = 1791497139, usec = 635437 } Thu Oct  8 …".
  private func toolsWallTime(_ name: String) throws -> Date? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
    process.arguments = ["-n", name]
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning, Date() < deadline { usleep(10_000) }
    if process.isRunning { process.terminate() }
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let numbers = text.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }.prefix(2)
    let parts = try numbers.map { try XCTUnwrap(TimeInterval($0), text) }
    XCTAssertEqual(parts.count, 2, text)
    guard parts.count == 2, parts[0] > 0 else { return nil }
    return Date(timeIntervalSince1970: parts[0] + parts[1] / 1_000_000)
  }

  /// ⟲ The last wake is `kern.waketime` to the microsecond, nil when the Mac has not slept since boot.
  func testTheLastWakeIsTheKernelsWakeTime() throws {
    let tool = try toolsWallTime("kern.waketime")
    let read = BoundedProcess.lastWake()
    XCTAssertEqual(read == nil, tool == nil, "kern.waketime: tool \(String(describing: tool)), read \(String(describing: read))")
    if let tool, let read { XCTAssertEqual(read.timeIntervalSince1970, tool.timeIntervalSince1970, accuracy: 0.000_01) }
  }

  /// ⟲ The decoding of a real value: `kern.boottime`, seconds and microseconds.
  func testATimevalSysctlReadsToTheMicrosecond() throws {
    let tool = try XCTUnwrap(try toolsWallTime("kern.boottime"))
    let read = try XCTUnwrap(BoundedProcess.wallTime(sysctl: "kern.boottime"))
    XCTAssertEqual(read.timeIntervalSince1970, tool.timeIntervalSince1970, accuracy: 0.000_01)
    XCTAssertNil(BoundedProcess.wallTime(sysctl: "kern.no_such_name"))
  }
}
