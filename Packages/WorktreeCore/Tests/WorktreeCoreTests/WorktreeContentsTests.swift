import XCTest
@testable import WorktreeCore

/// `git status --porcelain=v2 -z --ignored=matching --untracked-files=all` records → the files a
/// removal would lose. Unknown records fail closed.
final class WorktreeContentsTests: XCTestCase {
  private func parse(_ tokens: [String]) -> WorktreeContents {
    WorktreeContents.parse(Data(tokens.joined(separator: "\0").appending("\0").utf8))
  }

  func testEmptyOutputIsEmpty() {
    XCTAssertTrue(WorktreeContents.parse(Data()).isEmpty)
  }

  func testHeadersAreNotFiles() {
    XCTAssertTrue(parse(["# stash 2"]).isEmpty)
  }

  func testSortsRecordsIntoChangedUntrackedAndIgnored() {
    let contents = parse([
      "1 .M N... 100644 100644 100644 aaa bbb src/a file.swift",
      "? notes.md",
      "! .env",
      "u UU N... 100644 100644 100644 100644 aaa bbb ccc conflict.txt",
    ])
    XCTAssertEqual(contents.changed, ["conflict.txt", "src/a file.swift"])
    XCTAssertEqual(contents.untracked, ["notes.md"])
    XCTAssertEqual(contents.ignored, [".env"])
  }

  /// A rename's source path is a token of its own; it must not be read as another record.
  func testRenameSourcePathIsSkipped() {
    let contents = parse(["2 R. N... 100644 100644 100644 aaa bbb R100 new.txt", "? old-looking.txt", "? real.txt"])
    XCTAssertEqual(contents.changed, ["new.txt"])
    XCTAssertEqual(contents.untracked, ["real.txt"])
  }

  func testUnknownRecordCountsAsAChange() {
    XCTAssertEqual(parse(["z something new"]).changed, ["z something new"])
  }
}
