import AppKit
import Darwin
import SwiftTerm
import TerminalCore
import XCTest

@MainActor
final class TerminalFilenameLinkTests: XCTestCase {
  private func canonical(_ url: URL) -> URL {
    guard let path = realpath(url.path, nil) else { return url }
    defer { free(path) }
    return URL(fileURLWithPath: String(cString: path))
  }

  private func link(in line: String, at column: Int, columns: Int = 120) -> String? {
    let pane = HeadlessClaudeTerminal(columns: columns, rows: 3)
    pane.terminal.feed(text: line)
    return pane.terminal.link(at: .screen(Position(col: column, row: 0)), mode: .explicitAndImplicit)
  }

  func testClosedQuotesDoNotCaptureTheNextFilename() {
    XCTAssertEqual(link(in: "'release notes.md' README.md", at: 23), "README.md")
    XCTAssertEqual(link(in: #""old name.txt" main.swift 'new name.md'"#, at: 19), "main.swift")
    XCTAssertEqual(link(in: "'' build.log", at: 7), "build.log")
  }

  func testFilenameAndPositionOnTheRealTerminal() {
    XCTAssertEqual(link(in: "see inside-72.txt:3:2", at: 10), "inside-72.txt:3:2")
    XCTAssertEqual(link(in: "see (notes.md).", at: 8), "notes.md")
    XCTAssertEqual(link(in: ".gitignore", at: 4), ".gitignore")
    XCTAssertEqual(link(in: "-draft.txt", at: 4), "-draft.txt")
    XCTAssertEqual(link(in: "`README.md:12`", at: 4), "README.md:12")
    XCTAssertEqual(link(in: "LICENSE:12", at: 3), "LICENSE:12")
    XCTAssertEqual(link(in: "1.2.3", at: 2), "1.2.3")
  }

  func testWholeFilenameSurvivesQuotesSpacesAndApostrophes() throws {
    let folder = URL(fileURLWithPath: "/private/tmp/corc-filename-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["O'Brien.txt", "Brien.txt", "release notes.md", "notes.md", "LICENSE", "README.md"] {
      try Data("fixture".utf8).write(to: folder.appendingPathComponent(name))
    }
    let context = TerminalPathContext(paneFolder: folder, projectRoot: folder, home: folder)
    let cases: [(String, Int, String, Int?)] = [
      ("O'Brien.txt", 4, "O'Brien.txt", nil),
      ("\"release notes.md\"", 10, "release notes.md", nil),
      ("'release notes.md'", 10, "release notes.md", nil),
      ("`README.md:12`", 4, "README.md", 12),
      ("LICENSE:12", 3, "LICENSE", 12),
    ]
    for (shown, column, filename, line) in cases {
      let detected = try XCTUnwrap(link(in: shown, at: column), shown)
      let expected = canonical(folder.appendingPathComponent(filename))
      XCTAssertEqual(TerminalPathPolicy.action(for: detected, in: context),
        .openInEditor(expected, line: line, column: nil), shown)
    }
  }

  func testHardRowsDoNotJoinFilenames() {
    let pane = HeadlessClaudeTerminal(columns: 20, rows: 4)
    pane.terminal.feed(text: "first-artifact.txt\r\nsecond.txt")
    XCTAssertEqual(pane.terminal.link(at: .screen(Position(col: 5, row: 0)), mode: .explicitAndImplicit),
      "first-artifact.txt")
    XCTAssertEqual(pane.terminal.link(at: .screen(Position(col: 4, row: 1)), mode: .explicitAndImplicit),
      "second.txt")
  }

  func testWrappedFilenameRemainsOneLogicalLine() {
    let pane = HeadlessClaudeTerminal(columns: 12, rows: 4)
    pane.terminal.feed(text: "long-filename.txt")
    XCTAssertEqual(pane.terminal.link(at: .screen(Position(col: 2, row: 1)), mode: .explicitAndImplicit),
      "long-filename.txt")
  }

  func testOutsideAbsolutePathFromTerminalRoutesToFinder() throws {
    let base = URL(fileURLWithPath: "/private/tmp/corc-filename-outside-\(UUID().uuidString)")
    let project = base.appendingPathComponent("project")
    let outside = base.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let file = outside.appendingPathComponent("found.txt")
    try Data("fixture".utf8).write(to: file)
    let detected = try XCTUnwrap(link(in: file.path, at: 5))
    let context = TerminalPathContext(paneFolder: project, projectRoot: project, home: project)
    XCTAssertEqual(TerminalPathPolicy.action(for: detected, in: context),
      .revealInFinder(canonical(file)))
  }

  func testOldURLAndSlashPathRulesRemain() {
    XCTAssertEqual(link(in: "https://example.org/file.txt", at: 23), "https://example.org/file.txt")
    XCTAssertEqual(link(in: "src/main.swift:12:4", at: 8), "src/main.swift:12:4")
    XCTAssertEqual(link(in: "./src/main.swift:12", at: 9), "./src/main.swift:12")
    XCTAssertNil(link(in: "user@local.txt", at: 8))
    XCTAssertNil(link(in: "$config.txt", at: 6))
    XCTAssertNil(link(in: "foo\"notes.md\"", at: 7))
    XCTAssertNil(link(in: "${foo}.txt", at: 7))
    XCTAssertNil(link(in: "ordinary prose", at: 3))
    XCTAssertNil(link(in: "unclosed 'release notes.md", at: 18))
  }

  private final class MouseDelegate: NSObject, TerminalViewDelegate {
    var sent: [String] = []
    var opened: [String] = []
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(String(decoding: data, as: UTF8.self)) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) { opened.append(link) }
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private func mouseGesture(_ text: String, mode: String = "", flags: NSEvent.ModifierFlags = .command,
    dragged: Bool = false) -> MouseDelegate
  {
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    let delegate = MouseDelegate()
    view.terminalDelegate = delegate
    view.resize(cols: 20, rows: 3)
    view.feed(byteArray: Array((text + mode).utf8)[...])
    let point = NSPoint(x: 20, y: view.frame.height - 5)
    func event(_ type: NSEvent.EventType) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown))
    if dragged { view.mouseDragged(with: event(.leftMouseDragged)) }
    view.mouseUp(with: event(.leftMouseUp))
    return delegate
  }

  func testCommandClickOnViewSendsWholeFilenameToDelegate() {
    let delegate = mouseGesture("O'Brien.txt")
    XCTAssertEqual(delegate.opened, ["O'Brien.txt"])
    XCTAssertTrue(delegate.sent.isEmpty)
  }

  func testCommandClickOnMouseReportingViewOpensURLAndFilenameAfterPairedRelease() {
    for text in ["https://example.org/file.txt", "1.2.3", "O'Brien.txt"] {
      let delegate = mouseGesture(text, mode: "\u{1B}[?1000h\u{1B}[?1006h")
      XCTAssertEqual(delegate.opened, [text], text)
      XCTAssertEqual(delegate.sent.count, 2, "\(text): \(delegate.sent)")
      XCTAssertTrue(delegate.sent.first?.hasSuffix("M") == true, text)
      XCTAssertTrue(delegate.sent.last?.hasSuffix("m") == true, text)
    }
  }

  func testX10ReportsOnlyPressWhileCommandClickStillOpensLink() {
    let delegate = mouseGesture("1.2.3", mode: "\u{1B}[?9h\u{1B}[?1006h")
    XCTAssertEqual(delegate.opened, ["1.2.3"])
    XCTAssertEqual(delegate.sent.count, 1, delegate.sent.description)
    XCTAssertTrue(delegate.sent.first?.hasSuffix("M") == true)
  }

  func testOrdinaryMouseReportingClicksStayWithTerminalApp() {
    let vt200 = mouseGesture("1.2.3", mode: "\u{1B}[?1000h\u{1B}[?1006h", flags: [])
    XCTAssertTrue(vt200.opened.isEmpty)
    XCTAssertEqual(vt200.sent.count, 2)
    let x10 = mouseGesture("1.2.3", mode: "\u{1B}[?9h\u{1B}[?1006h", flags: [])
    XCTAssertTrue(x10.opened.isEmpty)
    XCTAssertEqual(x10.sent.count, 1)
  }

  func testCommandDragDoesNotActivateLink() {
    let delegate = mouseGesture("1.2.3", mode: "\u{1B}[?1000h\u{1B}[?1006h", dragged: true)
    XCTAssertTrue(delegate.opened.isEmpty)
    XCTAssertEqual(delegate.sent.count, 2)
  }
}
