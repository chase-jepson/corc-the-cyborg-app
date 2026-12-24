import Foundation
import XCTest
@testable import AgentSignalsCore

/// V1r, review-graph LOW-1: the agent list's last row starts as a list row (`  ⏺`, `  ◯`, `❯ ⏺`, `❯ ◯`) but does not
/// read as one. SwiftTerm merges a combining scalar into the cell before it, so a teammate named "🏽x" has no blank
/// after its dot. Read as no list, that teammate's view held no write; it is unclear, and holds before the first byte.
final class ClaudeViewListRowTests: XCTestCase {
  /// ⟲ A shown teammate's row with its name's skin tone merged into the blank after the dot (or into the dot), unfocused
  /// or focused: unclear, with an agent or none. A last row that is no list row still reads no list.
  func testALastListRowThatDoesNotReadIsUnclear() throws {
    let main = try V1oScreenFixture.screen("A120 a05")
    XCTAssertEqual(main.rows[38], "  ⏺ main")
    let shown = main.replacing([38: "  ◯ main", 39: "  ⏺ \u{1F3FD}x  v1o mate"])
    XCTAssertEqual(ClaudeViewReader.read(shown), .unclear)
    XCTAssertEqual(ClaudeViewReader.read(shown, hasAgents: false, isProvenLayout: true), .unclear, "with no agent")
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([39: "❯ ◯ \u{1F3FD}x"])), .unclear, "the list focused")
    // A tone merged into the dot's own cell (no blank between them): its scalars still start as a list row's do.
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([38: "  ◯ main", 39: "  ⏺\u{1F3FD}x"])), .unclear, "merged into the dot")
    XCTAssertEqual(ClaudeViewReader.hold(for: ClaudeViewReader.read(shown), checkpoint: .beforePaste), .claudeScreenUnclear)
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([38: "", 39: ""])), .noList, "no list row under the box")
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([39: "  ◯ v1o-mate  v1o mate"])), .main, "a row that reads")
  }
}
