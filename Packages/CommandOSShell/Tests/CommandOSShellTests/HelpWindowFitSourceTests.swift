import Foundation
import XCTest

/// 11-07: the Help window drew clipped on both sides. The window's minimum width must cover the sum of the
/// columns' minimum widths, read from the source. Source pin: the App has no test target. The fit itself needs an on-screen check.
final class HelpWindowFitSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func source(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8))
  }

  /// The number after `name: CGFloat =` in the source text.
  private func constant(_ name: String, in code: String) throws -> Double {
    let range = try XCTUnwrap(code.range(of: "\(name): CGFloat = "), "missing \(name)")
    let digits = code[range.upperBound...].prefix { $0.isNumber || $0 == "." }
    return try XCTUnwrap(Double(digits), "\(name) is not a number literal")
  }

  func testWindowMinimumCoversTheColumnMinimums() throws {
    let code = try source("App/Sources/Help/HelpView.swift")
    let sidebar = try constant("sidebarMaxWidth", in: code)
    let detail = try constant("detailMinWidth", in: code)
    XCTAssertGreaterThan(sidebar, 0)
    XCTAssertGreaterThan(detail, 0)
    XCTAssertTrue(
      code.contains("windowMinWidth: CGFloat = sidebarMaxWidth + detailMinWidth"),
      "window minimum must be the sidebar MAX plus the detail minimum (the split view keeps the sidebar width)")
    XCTAssertTrue(code.contains("minWidth: Self.windowMinWidth"), "the root frame must use windowMinWidth")
    XCTAssertTrue(code.contains("max: Self.sidebarMaxWidth"), "the sidebar column max must use sidebarMaxWidth")
    XCTAssertTrue(code.contains("min: Self.sidebarMinWidth"), "the sidebar column must use sidebarMinWidth")
    XCTAssertTrue(code.contains(".frame(minWidth: Self.detailMinWidth)"), "the detail column must set its minimum")
  }

  func testDefaultWidthIsAtLeastTheMinimumAndWindowSizesToContent() throws {
    let help = try source("App/Sources/Help/HelpView.swift")
    let minimum = try constant("sidebarMaxWidth", in: help) + constant("detailMinWidth", in: help)
    XCTAssertGreaterThanOrEqual(try constant("windowDefaultWidth", in: help), minimum)
    let app = try source("App/Sources/CommandOSApp.swift")
    XCTAssertTrue(app.contains(".defaultSize(width: HelpView.windowDefaultWidth"), "Help needs a default size")
    XCTAssertTrue(app.contains(".windowResizability(.contentMinSize)"), "Help's minimum size must come from its content")
  }
}
