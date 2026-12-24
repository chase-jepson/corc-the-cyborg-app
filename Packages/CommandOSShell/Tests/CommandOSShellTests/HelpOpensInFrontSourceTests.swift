import Foundation
import XCTest

/// #80: when Corc floats over another app, opening Help from a topic row must bring the app forward, or
/// Help opens behind that app. Source pin: the App has no test target. Comments are removed first.
final class HelpOpensInFrontSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  func testOpeningHelpActivatesTheApp() throws {
    let path = "App/Sources/Corc/Answers/CorcAnswersService.swift"
    let code = ToolbarSourcePin.withoutComments(try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8))
    let open = try XCTUnwrap(code.range(of: "openWindow(id: HelpView.windowID)"))
    let after = String(code[open.upperBound...].prefix(120))
    XCTAssertTrue(after.contains("NSApp.activate()"), "Help must activate the app right after it opens")
  }
}
