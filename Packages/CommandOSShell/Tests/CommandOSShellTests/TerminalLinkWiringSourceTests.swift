import Foundation
import XCTest

/// #72: the terminal store's link hook asks `TerminalLinkPolicy` (slice 1, web links) and hands anything
/// else to `TerminalPathOpener` (slice 2, file paths), which asks `TerminalPathPolicy`. The policies are
/// tested in TerminalCore. Comments are removed first.
final class TerminalLinkWiringSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  func testStoreOpensLinksOnlyThroughThePolicy() throws {
    let path = "App/Sources/Sessions/TerminalViewStore.swift"
    let code = ToolbarSourcePin.withoutComments(try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8))
    let hook = try XCTUnwrap(code.range(of: "func requestOpenLink(source: TerminalView, link: String, params: [String: String])"))
    let body = String(code[hook.upperBound...].prefix(300))
    XCTAssertTrue(body.contains("TerminalLinkPolicy.webURL(for: link)"), "the link hook must ask the policy")
    XCTAssertTrue(body.contains("NSWorkspace.shared.open"), "the link hook must open the policy's URL")
  }

  func testStoreSendsEverythingElseToThePathOpenerWithItsOwnPane() throws {
    let path = "App/Sources/Sessions/TerminalViewStore.swift"
    let code = ToolbarSourcePin.withoutComments(try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8))
    let hook = try XCTUnwrap(code.range(of: "func requestOpenLink(source: TerminalView, link: String, params: [String: String])"))
    let body = String(code[hook.upperBound...].prefix(400))
    XCTAssertTrue(body.contains("TerminalPathOpener.open(link, in: pane)"), "a non-web link must go to the path opener, with this pane")
  }

  func testPathOpenerDecidesByThePolicyAndActsOnlyThroughEditorOrFinder() throws {
    let path = "App/Sources/Sessions/TerminalPathOpener.swift"
    let code = ToolbarSourcePin.withoutComments(try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8))
    XCTAssertTrue(code.contains("TerminalPathPolicy.action(for: text, in: context)"), "the opener must ask the policy")
    XCTAssertTrue(code.contains("pane.request.projectDirectory"), "relative paths start at the pane's own folder")
    XCTAssertTrue(code.contains("FileWorkspaceViewModel.existing(pane.metadata.projectID)"), "the pane's own project decides")
    XCTAssertTrue(code.contains("projectRoot: workspace?.project.url"), "inside means under that project's root")
    XCTAssertTrue(code.contains("workspace.open(url)"), "inside the project: the editor")
    XCTAssertTrue(code.contains("activateFileViewerSelecting"), "outside the project: Finder")
    XCTAssertFalse(code.contains("NSWorkspace.shared.open("), "a path never goes to the system's default opener")
    for banned in ["Logger", "print(", "NSLog", "os_log"] {
      XCTAssertFalse(code.contains(banned), "the opener must not log a path: \(banned)")
    }
  }
}
