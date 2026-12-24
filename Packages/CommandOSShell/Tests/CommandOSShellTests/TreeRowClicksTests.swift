import AppKit
import SwiftUI
import XCTest

@testable import CommandOSShell

/// Owner ruling R31 + corc2 ruling: every click on a file in the Files tree hands typing to it once —
/// on the file already shown, a second click, or one that changes the selection — and a folder, a
/// ⌃-click or a key never does. A real SwiftUI tree in an off-screen window that is never shown. Clicks
/// are built and handed to the watch, never sent: a sent click could make a window key. Only a key is
/// sent through the app.
@MainActor
final class TreeRowClicksTests: XCTestCase {
  fileprivate struct Row: Identifiable, Hashable {
    let name: String
    var children: [Row]?
    var id: String { name }
  }

  /// A window that can say a sheet is on it, with no sheet shown.
  fileprivate final class SheetWindow: QuietWindow {
    var shownSheet: NSWindow?
    override var attachedSheet: NSWindow? { shownSheet }
  }

  fileprivate struct Tree: View {
    let rows: [Row]
    let clicks: TreeRowClicks?
    @State private var selection: String?

    var body: some View {
      List(rows, children: \.children, selection: $selection) { row in
        if let clicks {
          Text(row.name).treeRowMark(row.children == nil ? TreeRowClicksTests.file(row.name) : nil, clicks: clicks)
        } else {
          Text(row.name)
        }
      }
      .listStyle(.plain)
    }
  }

  /// a.swift, a folder, c.swift: rows 0, 1, 2.
  private static let rows = [
    Row(name: "a.swift"), Row(name: "dir", children: [Row(name: "dir/b.swift")]), Row(name: "c.swift"),
  ]

  fileprivate static func file(_ name: String) -> URL {
    URL(fileURLWithPath: "/private/tmp/tree").appendingPathComponent(name)
  }

  private var window: SheetWindow!
  private var table: NSTableView!
  private var clicks: TreeRowClicks!
  private var shown: URL?
  private var handOffs = 0

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    clicks = TreeRowClicks()
    (window, table) = try Self.tree(Tree(rows: Self.rows, clicks: clicks))
    shown = Self.file("a.swift")
    clicks.start(shown: { [unowned self] in shown }, handOff: { [unowned self] in handOffs += 1 })
  }

  override func tearDown() async throws {
    clicks.stop()
    window.close()
    window = nil
    try await super.tearDown()
  }

  private static func tree(_ tree: Tree) throws -> (SheetWindow, NSTableView) {
    let window = SheetWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: tree)
    host.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
    window.contentView = host
    settle()
    let table = try XCTUnwrap(descendants(of: host).lazy.compactMap { $0 as? NSTableView }.first, "no table")
    XCTAssertEqual(table.numberOfRows, 3)
    return (window, table)
  }

  private static func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants(of:))
  }

  /// Lets SwiftUI lay out, and a hand-off the watch put off run.
  private static func settle() {
    for _ in 0..<4 {
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
  }

  /// A press of the main button at `x` in `row` (its middle by default), in window coordinates.
  private func click(
    row: Int, x: CGFloat? = nil, modifiers: NSEvent.ModifierFlags = [], count: Int = 1
  ) throws -> NSEvent {
    let rect = table.rect(ofRow: row)
    return try press(at: NSPoint(x: x ?? rect.midX, y: rect.midY), modifiers: modifiers, count: count)
  }

  private func press(at point: NSPoint, modifiers: NSEvent.ModifierFlags = [], count: Int = 1) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: table.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1))
  }

  private func key() throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
        isARepeat: false, keyCode: 125))
  }

  // MARK: - The decision

  func testTheShownFileTakesTypingNowAnotherFileWhenItOpensAFolderNever() {
    let a = Self.file("a.swift")
    let c = Self.file("c.swift")
    XCTAssertEqual(TreeRowClicks.handoff(clicked: a, shown: a), .now)
    XCTAssertEqual(TreeRowClicks.handoff(clicked: c, shown: a), .whenOpened)
    XCTAssertEqual(TreeRowClicks.handoff(clicked: c, shown: nil), .whenOpened)
    XCTAssertEqual(TreeRowClicks.handoff(clicked: nil, shown: a), .none)
  }

  // MARK: - Clicks on rows

  /// The row of the file already shown: no selection change follows, so typing goes to it now — after
  /// the press has gone to the window, never during it — and only once.
  func testAClickOnTheShownFileHandsTypingToItOnce() throws {
    clicks.note(try click(row: 0))

    XCTAssertEqual(handOffs, 0, "handed on while the press was still on its way to the window")
    Self.settle()
    XCTAssertEqual(handOffs, 1)
    XCTAssertFalse(clicks.clickOpened(Self.file("a.swift")), "the selection would hand typing on a second time")
  }

  /// Another file: typing follows once the tree's selection change has opened it, once.
  func testAClickOnAnotherFileWaitsForItToOpen() throws {
    clicks.note(try click(row: 2))
    Self.settle()

    XCTAssertEqual(handOffs, 0)
    XCTAssertTrue(clicks.clickOpened(Self.file("c.swift")))
    XCTAssertFalse(clicks.clickOpened(Self.file("c.swift")), "a later selection change hands typing on again")
  }

  /// Anywhere in the row counts, its blank right end too.
  func testTheWholeRowIsTheFile() throws {
    clicks.note(try click(row: 2, x: table.rect(ofRow: 2).maxX - 4))

    XCTAssertTrue(clicks.clickOpened(Self.file("c.swift")))
  }

  /// A double-click on a file not open: the first click opens it; the second, on the file now shown,
  /// hands typing to it again.
  func testTheSecondClickOfADoubleClickHandsTypingOnToo() throws {
    clicks.note(try click(row: 2))
    XCTAssertTrue(clicks.clickOpened(Self.file("c.swift")))
    shown = Self.file("c.swift")

    clicks.note(try click(row: 2, count: 2))
    Self.settle()
    XCTAssertEqual(handOffs, 1)
  }

  /// A folder's name or its arrow: nothing opens and typing stays.
  func testAClickOnAFolderMovesNoTyping() throws {
    clicks.note(try click(row: 1))
    clicks.note(try click(row: 1, x: table.rect(ofRow: 1).minX + 6))
    Self.settle()

    XCTAssertEqual(handOffs, 0)
    XCTAssertFalse(clicks.clickOpened(Self.file("dir")))
    XCTAssertFalse(clicks.clickOpened(Self.file("a.swift")))
  }

  func testAClickOffTheRowsMovesNoTyping() throws {
    clicks.note(try press(at: NSPoint(x: 40, y: table.rect(ofRow: 2).maxY + 60)))
    Self.settle()

    XCTAssertEqual(handOffs, 0)
  }

  /// ⌃-click opens the row's menu: it chooses no file to type in.
  func testAControlClickIsNotAClickOnTheFile() throws {
    clicks.note(try click(row: 0, modifiers: .control))
    clicks.note(try click(row: 2, modifiers: .control))
    Self.settle()

    XCTAssertEqual(handOffs, 0)
    XCTAssertFalse(clicks.clickOpened(Self.file("c.swift")))
  }

  // MARK: - The keyboard

  /// ↓ onto a file opens it: typing stays in the tree, even after a click on that row that opened
  /// nothing.
  func testAKeyForgetsAWaitingClick() throws {
    clicks.note(try click(row: 2))
    clicks.note(try key())

    XCTAssertFalse(clicks.clickOpened(Self.file("c.swift")))
  }

  func testAnotherClickForgetsAWaitingClick() throws {
    clicks.note(try click(row: 2))
    clicks.note(try click(row: 1))

    XCTAssertFalse(clicks.clickOpened(Self.file("c.swift")))
  }

  /// The watch reads the app's key presses while started. Mouse presses can't be sent here, so their
  /// place in the watched events is pinned.
  func testTheWatchReadsPressesWhileStarted() throws {
    XCTAssertTrue(TreeRowClicks.presses.contains(.leftMouseDown))
    clicks.note(try click(row: 2))

    NSApp.sendEvent(try key())
    XCTAssertFalse(clicks.clickOpened(Self.file("c.swift")), "the watch does not see keys")

    clicks.note(try click(row: 2))
    clicks.stop()
    XCTAssertFalse(clicks.clickOpened(Self.file("c.swift")), "a stopped watch keeps a waiting click")
  }

  // MARK: - Review LOW-1, LOW-2: the watch itself

  /// The watch only reads: each press goes on to the window as the same event, also once the watch is
  /// gone. Tested on the handler itself: AppKit calls monitors in no fixed order (measured: a monitor
  /// added second of three ran first), so the monitors around it can't tell if it swallowed a press.
  func testTheWatchHandsEveryPressOnUnchanged() throws {
    var watch: TreeRowClicks? = TreeRowClicks()
    let reader = TreeRowClicks.reader(for: try XCTUnwrap(watch))
    let key = try key()
    let press = try click(row: 2)

    XCTAssertTrue(reader(key) === key, "the watch swallowed or replaced a key")
    XCTAssertTrue(reader(press) === press, "the watch swallowed or replaced a click")
    watch = nil
    XCTAssertTrue(reader(key) === key, "a gone watch swallows keys")
  }

  /// The handler tested above is the one the app gets: `start` installs it, and it is the watch's only
  /// monitor. A handler written in its place that swallowed every press would leave each other test
  /// here green, and eat every click and key in the app. Line comments are removed first.
  func testTheWatchInstallsItsTestedHandler() throws {
    let source = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // CommandOSShellTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // CommandOSShell
        .appendingPathComponent("Sources/CommandOSShell/TreeRowClicks.swift"),
      encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")

    XCTAssertTrue(
      source.contains(
        "monitor = NSEvent.addLocalMonitorForEvents(matching: Self.presses, handler: Self.reader(for: self))"),
      "start installs a handler other than the tested one")
    XCTAssertEqual(
      source.components(separatedBy: "addLocalMonitorForEvents").count - 1, 1, "the watch adds a second monitor")
  }

  /// Starting again and stopping leaves no watch behind: a key no longer forgets a waiting click.
  func testAStoppedWatchReadsNoPresses() throws {
    clicks.stop()
    clicks.start(shown: { nil }, handOff: {})
    clicks.stop()
    clicks.start(shown: { nil }, handOff: {})
    clicks.stop()
    clicks.note(try click(row: 2))

    NSApp.sendEvent(try key())
    XCTAssertTrue(clicks.clickOpened(Self.file("c.swift")), "a stopped watch still reads keys")
  }

  // MARK: - Review LOW-3: a sheet or a modal window

  /// With Quick Open, Go to Line, an alert or a save question on the window, AppKit gives the press to
  /// no row: no file is chosen, and typing stays in the sheet.
  func testAPressUnderASheetChoosesNoFile() throws {
    window.shownSheet = NSWindow()

    clicks.note(try click(row: 0))
    clicks.note(try click(row: 2))
    Self.settle()
    XCTAssertEqual(handOffs, 0)
    XCTAssertFalse(clicks.clickOpened(Self.file("c.swift")))
  }

  func testASheetOrAModalWindowRefusesPresses() {
    XCTAssertTrue(TreeRowClicks.takesPresses(window, modal: nil))
    XCTAssertFalse(TreeRowClicks.takesPresses(window, modal: NSWindow()))
    window.shownSheet = NSWindow()
    XCTAssertFalse(TreeRowClicks.takesPresses(window, modal: nil))
  }

  // MARK: - Whose rows

  /// Two trees in one window each hand typing on for their own rows only.
  func testAnotherTreesRowsAreNotItsOwn() throws {
    let other = TreeRowClicks()
    var otherHandOffs = 0
    other.start(shown: { Self.file("a.swift") }, handOff: { otherHandOffs += 1 })
    defer { other.stop() }

    other.note(try click(row: 0))
    other.note(try click(row: 2))
    Self.settle()
    XCTAssertEqual(otherHandOffs, 0)
    XCTAssertFalse(other.clickOpened(Self.file("c.swift")))
  }

  // MARK: - The mark

  /// Behind the label, the mark leaves every press where it went: at every point of every row, the
  /// window finds the same kind of view as in a tree without marks, so the tree selects as before. (The
  /// label covers the mark, so this holds without the mark's own guards; a mark on top of the label
  /// takes presses without them, measured.)
  func testAPressGoesWhereItWentWithoutMarks() throws {
    let (plainWindow, plainTable) = try Self.tree(Tree(rows: Self.rows, clicks: nil))
    defer { plainWindow.close() }
    for row in 0..<3 {
      let rect = table.rect(ofRow: row)
      for x in [rect.minX + 6, rect.minX + 40, rect.midX, rect.maxX - 4] {
        let point = NSPoint(x: x, y: rect.midY)
        let hit = try XCTUnwrap(window.contentView?.superview?.hitTest(table.convert(point, to: nil)))
        let plainHit = try XCTUnwrap(
          plainWindow.contentView?.superview?.hitTest(plainTable.convert(point, to: nil)))
        XCTAssertTrue(type(of: hit) == type(of: plainHit), "row \(row) at \(x): \(type(of: hit))")
        XCTAssertFalse(sequence(first: hit, next: \.superview).contains { $0 is TreeRowMark })
      }
    }
  }

  /// The mark's own guard: it never answers a hit test, wherever the point is.
  func testTheMarkItselfTakesNoPress() {
    let mark = TreeRowMark(frame: NSRect(x: 0, y: 0, width: 200, height: 24))

    XCTAssertNil(mark.hitTest(NSPoint(x: 100, y: 12)))
    XCTAssertNil(mark.hitTest(NSPoint(x: 1, y: 1)))
  }
}
