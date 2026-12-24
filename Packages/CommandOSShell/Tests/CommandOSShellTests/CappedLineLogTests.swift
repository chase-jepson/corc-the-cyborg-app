import XCTest
@testable import CommandOSShell

/// PB2a issue 1: the capped agent log never loses the final event.
final class CappedLineLogTests: XCTestCase {
  private func line(_ text: String) -> Data { Data(text.utf8) }

  func testUnderTheCapEveryLineIsKeptInOrder() {
    var log = CappedLineLog(limit: 100)
    log.append(line("one"))
    log.append(line("two"))
    XCTAssertEqual(String(decoding: log.contents, as: UTF8.self), "one\ntwo\n")
    XCTAssertFalse(log.isCapped)
  }

  /// ⟲ Past the cap the head stops growing, and the LAST line — the final `result` event — is always
  /// in the log, even when it is bigger than the whole cap.
  func testPastTheCapTheFinalLineIsAlwaysKept() {
    var log = CappedLineLog(limit: 20)
    for index in 0..<50 { log.append(line("event-\(index)")) }
    let result = line(#"{"type":"result","result":"\#(String(repeating: "r", count: 500))"}"#)
    log.append(result)

    let text = String(decoding: log.contents, as: UTF8.self)
    XCTAssertTrue(text.hasPrefix("event-0\nevent-1\n"))
    XCTAssertTrue(text.hasSuffix(String(decoding: result, as: UTF8.self) + "\n"), "the final event was dropped")
    XCTAssertLessThanOrEqual(log.head.count, 20)
    XCTAssertEqual(log.droppedLines, 48)
    XCTAssertTrue(text.contains("48 lines"))
  }

  /// Once capped, a later small line never slips into the head out of order.
  func testASmallLineAfterTheCapDoesNotJoinTheHead() {
    var log = CappedLineLog(limit: 10)
    log.append(line("12345678"))
    log.append(line("too long for the rest"))
    log.append(line("x"))
    XCTAssertEqual(log.head, line("12345678\n"))
    XCTAssertEqual(log.lastLine, line("x"))
    XCTAssertEqual(log.droppedLines, 1)
  }
}
