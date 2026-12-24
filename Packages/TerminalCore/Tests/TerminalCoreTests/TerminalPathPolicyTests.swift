import Darwin
import Foundation
import XCTest

@testable import TerminalCore

/// #72 slice 2: what a ⌘-click on a terminal path does. Detection is a table; the inside / outside
/// decision runs on real folders under /private/tmp (symlinks, `..`, a FIFO).
final class TerminalPathPolicyTests: XCTestCase {
  private typealias Candidate = TerminalPathPolicy.Candidate

  // MARK: - Detection

  func testDetectionTableReadsThePathAndPosition() {
    let table: [(raw: String, expected: Candidate)] = [
      ("/a/b.swift", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("~/a/b.swift", Candidate(path: "~/a/b.swift", line: nil, column: nil)),
      ("~", Candidate(path: "~", line: nil, column: nil)),
      ("src/a.swift", Candidate(path: "src/a.swift", line: nil, column: nil)),
      ("./a.swift", Candidate(path: "./a.swift", line: nil, column: nil)),
      ("../a.swift", Candidate(path: "../a.swift", line: nil, column: nil)),
      ("/a/b.swift:12", Candidate(path: "/a/b.swift", line: 12, column: nil)),
      ("/a/b.swift:12:5", Candidate(path: "/a/b.swift", line: 12, column: 5)),
      ("src/a.swift:7:1", Candidate(path: "src/a.swift", line: 7, column: 1)),
      ("/a/b.swift:0", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("/a/b.swift:3:0", Candidate(path: "/a/b.swift", line: 3, column: nil)),
    ]
    for (raw, expected) in table {
      XCTAssertEqual(TerminalPathPolicy.candidates(from: raw).first, expected, raw)
    }
  }

  func testTrailingAndWrappingPunctuationIsStripped() {
    let table: [(raw: String, expected: Candidate)] = [
      ("/a/b.swift.", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("/a/b.swift,", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("/a/b.swift;", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("/a/b.swift)", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("(/a/b.swift)", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("\"/a/b.swift\"", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("'/a/b.swift'", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("`/a/b.swift`", Candidate(path: "/a/b.swift", line: nil, column: nil)),
      ("/a/b.swift:12:", Candidate(path: "/a/b.swift", line: 12, column: nil)),
      ("/a/b.swift:12:5)", Candidate(path: "/a/b.swift", line: 12, column: 5)),
      ("(src/a.swift:12).", Candidate(path: "src/a.swift", line: 12, column: nil)),
    ]
    for (raw, expected) in table {
      XCTAssertEqual(TerminalPathPolicy.candidates(from: raw).first, expected, raw)
    }
  }

  func testTheTextAsGivenIsAlsoTriedForANameThatEndsInPunctuation() {
    let readings = TerminalPathPolicy.candidates(from: "/a/foo(1)")
    XCTAssertTrue(readings.contains(Candidate(path: "/a/foo(1)", line: nil, column: nil)))
  }

  func testASpaceIsKeptAndThePartBeforeItIsTriedToo() {
    let readings = TerminalPathPolicy.candidates(from: "/a/my file.txt")
    XCTAssertEqual(readings.first, Candidate(path: "/a/my file.txt", line: nil, column: nil))
    XCTAssertTrue(readings.contains(Candidate(path: "/a/my", line: nil, column: nil)))
  }

  func testBareFilenameWithSpacesNeverFallsBackToAPartialName() throws {
    let short = project.appendingPathComponent("release")
    try Data("short".utf8).write(to: short)
    XCTAssertNil(TerminalPathPolicy.action(for: "release notes.md", in: context()))
    let whole = project.appendingPathComponent("release notes.md")
    try Data("whole".utf8).write(to: whole)
    XCTAssertEqual(TerminalPathPolicy.action(for: "release notes.md", in: context()),
      .openInEditor(canonical(whole), line: nil, column: nil))
  }

  func testNonPathTextGivesNoReading() {
    let refused = [
      "", "   ", "https://example.com/a", "http://example.com", "mailto:a@example.com", "file:///a/b", "tel:123",
      "$HOME/a.txt", "~root/a.txt", "/a/b\u{1B}[0m", "/a/b\nc",
    ]
    for raw in refused {
      XCTAssertEqual(TerminalPathPolicy.candidates(from: raw), [], raw)
    }
    XCTAssertEqual(TerminalPathPolicy.candidates(from: "/" + String(repeating: "a", count: 2048)), [])
  }

  // MARK: - Inside / outside, on real folders

  private var base = URL(fileURLWithPath: "/private/tmp/corc-paths72-unset")
  private var project = URL(fileURLWithPath: "/private/tmp/corc-paths72-unset")
  private var outside = URL(fileURLWithPath: "/private/tmp/corc-paths72-unset")
  private var home = URL(fileURLWithPath: "/private/tmp/corc-paths72-unset")

  override func setUpWithError() throws {
    try super.setUpWithError()
    base = URL(fileURLWithPath: "/private/tmp/corc-paths72-\(UUID().uuidString)")
    project = base.appendingPathComponent("proj")
    outside = base.appendingPathComponent("elsewhere")
    home = base.appendingPathComponent("home")
    for folder in [project.appendingPathComponent("src"), outside, home] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    for file in [project.appendingPathComponent("src/a.swift"), project.appendingPathComponent("README.md"),
      outside.appendingPathComponent("o.txt"), home.appendingPathComponent("h.txt")]
    {
      try Data("x\n".utf8).write(to: file)
    }
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: base)
    try super.tearDownWithError()
  }

  private func context(paneFolder: URL? = nil, projectRoot: URL?? = nil) -> TerminalPathContext {
    TerminalPathContext(paneFolder: paneFolder ?? project, projectRoot: projectRoot ?? project, home: home)
  }

  /// The kernel's own resolved path (not Foundation's, which folds /private/tmp to /tmp).
  private func canonical(_ url: URL) -> URL {
    guard let resolved = realpath(url.path, nil) else { return url }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }

  func testAnAbsoluteFileInsideTheProjectOpensInTheEditor() {
    let file = project.appendingPathComponent("src/a.swift")
    XCTAssertEqual(
      TerminalPathPolicy.action(for: file.path, in: context()), .openInEditor(canonical(file), line: nil, column: nil))
  }

  func testARelativePathStartsAtThePaneFolder() {
    let file = project.appendingPathComponent("src/a.swift")
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "src/a.swift", in: context()), .openInEditor(canonical(file), line: nil, column: nil))
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "./README.md", in: context()),
      .openInEditor(canonical(project.appendingPathComponent("README.md")), line: nil, column: nil))
    let fromSrc = context(paneFolder: project.appendingPathComponent("src"))
    XCTAssertEqual(TerminalPathPolicy.action(for: "a.swift", in: fromSrc), .openInEditor(canonical(file), line: nil, column: nil))
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "../README.md", in: fromSrc),
      .openInEditor(canonical(project.appendingPathComponent("README.md")), line: nil, column: nil))
  }

  func testTheLineAndColumnReachTheEditorAction() {
    let file = project.appendingPathComponent("src/a.swift")
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "src/a.swift:12:5", in: context()), .openInEditor(canonical(file), line: 12, column: 5))
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "(src/a.swift:9).", in: context()), .openInEditor(canonical(file), line: 9, column: nil))
  }

  func testAFileOutsideTheProjectIsRevealedInFinder() {
    let file = outside.appendingPathComponent("o.txt")
    XCTAssertEqual(TerminalPathPolicy.action(for: file.path, in: context()), .revealInFinder(canonical(file)))
  }

  func testTildeMeansTheGivenHomeAndAHomeFileOutsideTheProjectIsRevealed() {
    let file = home.appendingPathComponent("h.txt")
    XCTAssertEqual(TerminalPathPolicy.action(for: "~/h.txt", in: context()), .revealInFinder(canonical(file)))
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "~/h.txt", in: context(paneFolder: home, projectRoot: .some(nil))),
      .openInEditor(canonical(file), line: nil, column: nil))
  }

  func testAFolderIsRevealedEvenInsideTheProject() {
    let folder = project.appendingPathComponent("src")
    XCTAssertEqual(TerminalPathPolicy.action(for: "src", in: context()), .revealInFinder(canonical(folder)))
    XCTAssertEqual(TerminalPathPolicy.action(for: outside.path, in: context()), .revealInFinder(canonical(outside)))
  }

  func testANonexistentPathDoesNothing() {
    XCTAssertNil(TerminalPathPolicy.action(for: "src/nope.swift", in: context()))
    XCTAssertNil(TerminalPathPolicy.action(for: "/private/tmp/corc-paths72-no-such-\(UUID().uuidString)/a.txt", in: context()))
    XCTAssertNil(TerminalPathPolicy.action(for: "https://example.com/a.txt", in: context()))
    XCTAssertNil(TerminalPathPolicy.action(for: "", in: context()))
  }

  func testASymlinkInsideThatPointsOutsideCountsAsOutside() throws {
    let link = project.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.appendingPathComponent("o.txt"))
    let linkedFolder = project.appendingPathComponent("linked-dir")
    try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: outside)
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "link.txt", in: context()), .revealInFinder(canonical(outside.appendingPathComponent("o.txt"))))
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "linked-dir/o.txt", in: context()),
      .revealInFinder(canonical(outside.appendingPathComponent("o.txt"))))
  }

  func testASymlinkOutsideThatPointsInsideCountsAsInside() throws {
    let link = outside.appendingPathComponent("into-project.swift")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project.appendingPathComponent("src/a.swift"))
    XCTAssertEqual(
      TerminalPathPolicy.action(for: link.path, in: context()),
      .openInEditor(canonical(project.appendingPathComponent("src/a.swift")), line: nil, column: nil))
  }

  func testDotDotCannotEscapeTheProject() {
    let escaped = TerminalPathPolicy.action(for: "src/../../elsewhere/o.txt", in: context())
    XCTAssertEqual(escaped, .revealInFinder(canonical(outside.appendingPathComponent("o.txt"))))
    let staysInside = TerminalPathPolicy.action(for: "src/../README.md", in: context())
    XCTAssertEqual(staysInside, .openInEditor(canonical(project.appendingPathComponent("README.md")), line: nil, column: nil))
  }

  func testASiblingFolderWithTheSamePrefixIsOutside() throws {
    let sibling = base.appendingPathComponent("proj-evil")
    try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
    let file = sibling.appendingPathComponent("x.txt")
    try Data("x".utf8).write(to: file)
    XCTAssertEqual(TerminalPathPolicy.action(for: file.path, in: context()), .revealInFinder(canonical(file)))
  }

  func testAWorktreePaneFolderCountsAsInside() {
    let file = outside.appendingPathComponent("o.txt")
    let worktreePane = context(paneFolder: outside)
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "o.txt", in: worktreePane), .openInEditor(canonical(file), line: nil, column: nil))
  }

  func testPunctuationAfterAnExistingPathStillFindsIt() {
    let file = project.appendingPathComponent("src/a.swift")
    XCTAssertEqual(
      TerminalPathPolicy.action(for: "\"\(file.path)\").", in: context()), .openInEditor(canonical(file), line: nil, column: nil))
  }

  func testAFifoIsNeverOpened() {
    let fifo = project.appendingPathComponent("pipe")
    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    XCTAssertNil(TerminalPathPolicy.action(for: fifo.path, in: context()))
  }
}
