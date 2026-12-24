import XCTest

@testable import FileWorkspaceCore

/// `EditorDisplay` with highlights held until the test delivers them, so a result can be made to land
/// after the buffer has moved on.
@MainActor
final class EditorDisplayTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() async throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorDisplayTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func openTabs(_ text: String) throws -> (EditorTabs, URL) {
    let url = tempDir.appendingPathComponent("README.md")
    try Data(text.utf8).write(to: url)
    return (EditorTabs().opening(try EditorBuffer.open(url: url)), url)
  }

  private func makeDisplay(onRequest: @escaping @Sendable () -> Void = {}) -> (
    EditorDisplay, ManualHighlightScheduler
  ) {
    let scheduler = ManualHighlightScheduler(onRequest: onRequest)
    let display = EditorDisplay(
      highlights: EditorHighlightController(
        scheduler: scheduler, style: EditorStyle(appearance: .light)))
    return (display, scheduler)
  }

  /// At least `count` highlight requests (a moved generation refreshes, and so requests, on its own).
  private func requests(_ count: Int) -> XCTestExpectation {
    let requested = expectation(description: "\(count) highlight requests")
    requested.expectedFulfillmentCount = count
    requested.assertForOverFulfill = false
    return requested
  }

  private func styled(_ text: String) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.systemRed])
  }

  /// An agent writes v1, then v2 while the highlight of v1 is still on its way. The v1 result must
  /// not become the displayed text: the editor would adopt it, and the next keystroke would write v1
  /// back over v2.
  func testAHighlightOfAnOlderRevisionNeverBecomesTheDisplayedText() async throws {
    let requested = requests(2)
    let (display, scheduler) = makeDisplay { requested.fulfill() }
    var (tabs, url) = try openTabs("v0\n")
    display.tabsChanged(tabs)
    try Data("v1 agent edit\n".utf8).write(to: url)
    tabs = tabs.followingDisk(changedPaths: [url]) { try? Array(Data(contentsOf: $0)) }
    display.tabsChanged(tabs)
    try Data("v2 agent edit\n".utf8).write(to: url)
    tabs = tabs.followingDisk(changedPaths: [url]) { try? Array(Data(contentsOf: $0)) }
    display.tabsChanged(tabs)
    await fulfillment(of: [requested], timeout: 5)

    let v1 = try XCTUnwrap(scheduler.requests.first { $0.text == "v1 agent edit\n" })
    v1.deliver(styled("v1 agent edit\n"))

    XCTAssertEqual(display.attributedText?.string, "v2 agent edit\n")
  }

  func testAHighlightOfTheCurrentRevisionIsDisplayed() async throws {
    let requested = requests(1)
    let (display, scheduler) = makeDisplay { requested.fulfill() }
    let (tabs, _) = try openTabs("let x = 1\n")
    display.tabsChanged(tabs)

    display.refresh()
    await fulfillment(of: [requested], timeout: 5)
    try XCTUnwrap(scheduler.requests.first).deliver(styled("let x = 1\n"))

    XCTAssertEqual(
      display.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
      .systemRed)
  }

  /// The buffer moved on (a reload) but the editor hasn't adopted it yet: a keystroke typed into the
  /// old text is refused, and the screen isn't taken to hold it.
  func testAReportFromAnEditorOnAnOlderGenerationIsRefused() throws {
    let (display, _) = makeDisplay()
    var (tabs, url) = try openTabs("LOCAL\n")
    display.tabsChanged(tabs)
    try Data("EXTERNAL\n".utf8).write(to: url)
    tabs = tabs.followingDisk(changedPaths: [url]) { try? Array(Data(contentsOf: $0)) }
    display.tabsChanged(tabs)
    XCTAssertEqual(display.contentGeneration, 1, "precondition: the buffer was replaced")

    XCTAssertFalse(display.acceptsReport("xLOCAL\n", from: url, generation: 0))
    XCTAssertTrue(display.acceptsReport("xEXTERNAL\n", from: url, generation: 1))
  }

  func testAReportFromTheCurrentGenerationIsAccepted() throws {
    let (display, _) = makeDisplay()
    let (tabs, url) = try openTabs("a\n")
    display.tabsChanged(tabs)

    XCTAssertTrue(display.acceptsReport("ab\n", from: url, generation: 0))
    display.tabsChanged(tabs.applyingEdit(from: url, text: "ab\n"))
    XCTAssertEqual(display.contentGeneration, 0)
  }

  func testNoActiveTabDisplaysNothing() {
    let (display, _) = makeDisplay()
    display.tabsChanged(EditorTabs())

    display.refresh()

    XCTAssertNil(display.attributedText)
  }

  /// A reload, merge, or disk follow moves the generation; the displayed text must be the new text in
  /// that same step, or the editor would adopt the replaced text.
  func testAMovedGenerationShowsTheNewTextWithoutAnExplicitRefresh() throws {
    let (display, _) = makeDisplay()
    var (tabs, url) = try openTabs("LOCAL\n")
    display.tabsChanged(tabs)
    display.refresh()
    try Data("EXTERNAL\n".utf8).write(to: url)
    tabs = tabs.followingDisk(changedPaths: [url]) { try? Array(Data(contentsOf: $0)) }

    display.tabsChanged(tabs)

    XCTAssertEqual(display.contentGeneration, 1)
    XCTAssertEqual(display.attributedText?.string, "EXTERNAL\n")
  }

  /// The review's P1: a closed tab's dying view reports once (an input method committing as it goes).
  /// That report must not become the record of what the screen shows, or the active file's next
  /// replacement from disk would not move the generation — and the editor would keep the old text.
  func testAReportFromAnotherFilesEditorNeverHidesTheActiveFilesReplacement() throws {
    let (display, _) = makeDisplay()
    let a = tempDir.appendingPathComponent("a.md")
    let b = tempDir.appendingPathComponent("b.md")
    try Data("aaa\n".utf8).write(to: a)
    try Data("bbb\n".utf8).write(to: b)
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: a)).opening(try EditorBuffer.open(url: b))
    display.tabsChanged(tabs)
    tabs = tabs.closing(a)
    display.tabsChanged(tabs)
    XCTAssertTrue(display.acceptsReport("aaa\nに", from: a, generation: display.contentGeneration))

    try Data("bbb\nAGENT\n".utf8).write(to: b)
    tabs = tabs.followingDisk(changedPaths: [b]) { try? Array(Data(contentsOf: $0)) }
    display.tabsChanged(tabs)

    XCTAssertEqual(display.contentGeneration, 1)
    XCTAssertEqual(display.expectedScreenText, "bbb\nAGENT\n")
  }
}
