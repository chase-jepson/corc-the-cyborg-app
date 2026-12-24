import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// The progress counter of `writeWhole` (the Debug tap's part of a failed write) counts the bytes of EVERY write call, not only the last. Pipe only, time-bounded.
final class PTYWriteProgressTests: XCTestCase {
  func testProgressCountsEveryWriteCallOfOneWrite() throws {
    var fds: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&fds), 0)
    let readEnd = fds[0]
    let writeEnd = fds[1]
    defer {
      close(readEnd)
      close(writeEnd)
    }
    let flags = fcntl(writeEnd, F_GETFL)
    _ = fcntl(writeEnd, F_SETFL, flags | O_NONBLOCK)
    let drained = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      var total = 0
      while total < 300_000 {
        let count = read(readEnd, &buffer, buffer.count)
        if count <= 0 { break }
        total += count
      }
      drained.signal()
    }
    let data = Data(repeating: 0x61, count: 1_000_000)
    var progress = 0
    XCTAssertThrowsError(
      try PTYSession.writeWhole(data, to: writeEnd, deadline: Date().addingTimeInterval(1), progress: &progress)
    ) { error in
      guard case PTYSessionError.writeTimedOut(let written) = error else { return XCTFail("\(error)") }
      XCTAssertGreaterThan(written, 300_000)
      XCTAssertEqual(progress, written, "progress is not the bytes written so far")
    }
    _ = drained.wait(timeout: .now() + 2)
  }
}
