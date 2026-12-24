import Foundation
import XCTest

/// The app has no test target, so pin in its source that a pane terminal's input — keystrokes AND the
/// focus reports SwiftTerm sends — goes through `SessionPane.write`. A direct PTY write would skip
/// `PaneActivity.recordInput`, and a focused waiting pane would flicker green again.
final class TerminalInputRoutingSourceTests: XCTestCase {
  private let storeSource = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SessionPaneCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SessionPaneCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Sessions/TerminalViewStore.swift")

  func testTheTerminalDelegateSendsThroughThePane() throws {
    let source = try String(contentsOf: storeSource, encoding: .utf8)
    let signature = try XCTUnwrap(
      source.range(of: "func send(source: TerminalView, data: ArraySlice<UInt8>) {"),
      "PaneTerminalCoordinator's input callback moved; re-pin it")
    let body = source[signature.upperBound...].prefix { $0 != "}" }
    XCTAssertTrue(body.contains("pane.write("), "input must go through SessionPane.write")
    XCTAssertFalse(source.contains(".session.write("), "a direct PTY write skips PaneActivity.recordInput")
  }
}
