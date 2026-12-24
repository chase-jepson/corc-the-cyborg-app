import Foundation
import XCTest

@testable import AgentBridgeCore

/// The nesting pre-scan that keeps every decoder off deep input (review-s5 F1).
final class JSONDepthTests: XCTestCase {
  private func nested(_ depth: Int) -> Data {
    Data((String(repeating: "[", count: depth) + String(repeating: "]", count: depth)).utf8)
  }

  /// ⟲ The cap is exact, and brackets inside strings (escaped quotes included) don't count.
  func testCountsOnlyContainersOutsideStrings() {
    XCTAssertFalse(JSONDepth.exceeds(nested(JSONDepth.maximum)))
    XCTAssertTrue(JSONDepth.exceeds(nested(JSONDepth.maximum + 1)))
    XCTAssertTrue(JSONDepth.exceeds(Data((String(repeating: #"{"a":"#, count: 65) + "1" + String(repeating: "}", count: 65)).utf8)))
    let inString = #"{"text":"\#(String(repeating: "[{", count: 500))\" still a string [[["}"#
    XCTAssertFalse(JSONDepth.exceeds(Data(inString.utf8)))
    XCTAssertFalse(JSONDepth.exceeds(Data()))
    XCTAssertFalse(JSONDepth.exceeds(Data(String(repeating: "]", count: 500).utf8)), "closers alone never count")
  }

  func testEveryC0HookStdinIsWellUnderTheCap() throws {
    for (hook, stdin) in try hookStdinFixtures() {
      XCTAssertFalse(JSONDepth.exceeds(stdin, limit: 8), hook)
    }
  }
}
