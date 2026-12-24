import XCTest
@testable import GitPanelCore

/// Fixtures below are byte-for-byte real `git diff` / `git diff --cached` output, captured from a
/// scratch repo (not hand-written) — see the session transcript for the exact repro commands.
final class GitDiffParserTests: XCTestCase {

  private let modifiedFixture = """
    diff --git a/modified.txt b/modified.txt
    index a29bdeb..4523a6f 100644
    --- a/modified.txt
    +++ b/modified.txt
    @@ -1 +1,2 @@
     line1
    +unstaged edit

    """

  private let newFileFixture = """
    diff --git a/added.txt b/added.txt
    new file mode 100644
    index 0000000..fa49b07
    --- /dev/null
    +++ b/added.txt
    @@ -0,0 +1 @@
    +new file

    """

  private let deletedFileFixture = """
    diff --git a/deleted.txt b/deleted.txt
    deleted file mode 100644
    index c4cfc9a..0000000
    --- a/deleted.txt
    +++ /dev/null
    @@ -1,2 +0,0 @@
    -line1
    -local change

    """

  private let renameFixture = """
    diff --git a/old.txt b/renamed.txt
    similarity index 100%
    rename from old.txt
    rename to renamed.txt

    """

  private let binaryFixture = """
    diff --git a/image.bin b/image.bin
    index 6f9328c..2130983 100644
    Binary files a/image.bin and b/image.bin differ

    """

  private let noNewlineFixture = """
    diff --git a/nonewline.txt b/nonewline.txt
    index 69db55d..4c0d259 100644
    --- a/nonewline.txt
    +++ b/nonewline.txt
    @@ -1 +1 @@
    -no trailing newline
    \\ No newline at end of file
    +no trailing newline edited
    \\ No newline at end of file

    """

  private let multiHunkFixture = """
    diff --git a/multi.txt b/multi.txt
    index ac9837c..76ef4d3 100644
    --- a/multi.txt
    +++ b/multi.txt
    @@ -1,5 +1,5 @@
     line 1
    -line 2
    +line 2 CHANGED
     line 3
     line 4
     line 5
    @@ -25,6 +25,6 @@ line 24
     line 25
     line 26
     line 27
    -line 28
    +line 28 CHANGED
     line 29
     line 30

    """

  func testParsesSimpleModifiedFile() throws {
    let diffs = GitDiffParser.parse(modifiedFixture)
    XCTAssertEqual(diffs.count, 1)
    let diff = try XCTUnwrap(diffs.first)
    XCTAssertEqual(diff.oldPath, "modified.txt")
    XCTAssertEqual(diff.newPath, "modified.txt")
    XCTAssertEqual(diff.changeType, .modified)
    XCTAssertFalse(diff.isBinary)
    XCTAssertEqual(diff.hunks.count, 1)
    let hunk = diff.hunks[0]
    XCTAssertEqual(hunk.oldStart, 1)
    XCTAssertEqual(hunk.oldCount, 1)
    XCTAssertEqual(hunk.newStart, 1)
    XCTAssertEqual(hunk.newCount, 2)
    XCTAssertEqual(hunk.lines, [
      DiffLine(kind: .context, text: "line1", oldLineNumber: 1, newLineNumber: 1),
      DiffLine(kind: .addition, text: "unstaged edit", oldLineNumber: nil, newLineNumber: 2),
    ])
  }

  func testParsesNewFile() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(newFileFixture).first)
    XCTAssertNil(diff.oldPath)
    XCTAssertEqual(diff.newPath, "added.txt")
    XCTAssertEqual(diff.changeType, .added)
    let hunk = try XCTUnwrap(diff.hunks.first)
    XCTAssertEqual(hunk.oldStart, 0)
    XCTAssertEqual(hunk.oldCount, 0)
    XCTAssertEqual(hunk.newStart, 1)
    XCTAssertEqual(hunk.newCount, 1)
    XCTAssertEqual(hunk.lines, [
      DiffLine(kind: .addition, text: "new file", oldLineNumber: nil, newLineNumber: 1),
    ])
  }

  func testParsesDeletedFile() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(deletedFileFixture).first)
    XCTAssertEqual(diff.oldPath, "deleted.txt")
    XCTAssertNil(diff.newPath)
    XCTAssertEqual(diff.changeType, .deleted)
    let hunk = try XCTUnwrap(diff.hunks.first)
    XCTAssertEqual(hunk.newStart, 0)
    XCTAssertEqual(hunk.newCount, 0)
    XCTAssertEqual(hunk.lines, [
      DiffLine(kind: .deletion, text: "line1", oldLineNumber: 1, newLineNumber: nil),
      DiffLine(kind: .deletion, text: "local change", oldLineNumber: 2, newLineNumber: nil),
    ])
  }

  func testParsesRenameWithNoContentHunks() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(renameFixture).first)
    XCTAssertEqual(diff.oldPath, "old.txt")
    XCTAssertEqual(diff.newPath, "renamed.txt")
    XCTAssertEqual(diff.changeType, .renamed)
    XCTAssertEqual(diff.similarityIndex, 100)
    XCTAssertTrue(diff.hunks.isEmpty)
  }

  func testParsesBinaryFileAsNoHunks() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(binaryFixture).first)
    XCTAssertTrue(diff.isBinary)
    XCTAssertEqual(diff.oldPath, "image.bin")
    XCTAssertEqual(diff.newPath, "image.bin")
    XCTAssertTrue(diff.hunks.isEmpty)
  }

  func testParsesNoNewlineAtEOFMarker() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(noNewlineFixture).first)
    let hunk = try XCTUnwrap(diff.hunks.first)
    XCTAssertEqual(hunk.lines.count, 2)
    XCTAssertTrue(hunk.lines[0].hasNoNewlineAtEOF)
    XCTAssertTrue(hunk.lines[1].hasNoNewlineAtEOF)
    XCTAssertEqual(hunk.lines[0].text, "no trailing newline")
    XCTAssertEqual(hunk.lines[1].text, "no trailing newline edited")
  }

  func testParsesMultipleHunksWithSectionHeading() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(multiHunkFixture).first)
    XCTAssertEqual(diff.hunks.count, 2)
    XCTAssertEqual(diff.hunks[0].sectionHeading, "")
    XCTAssertEqual(diff.hunks[0].oldStart, 1)
    XCTAssertEqual(diff.hunks[0].oldCount, 5)
    XCTAssertEqual(diff.hunks[1].sectionHeading, "line 24")
    XCTAssertEqual(diff.hunks[1].oldStart, 25)
    XCTAssertEqual(diff.hunks[1].newStart, 25)
    // second hunk: context, context, context, deletion, addition, context, context
    XCTAssertEqual(diff.hunks[1].lines.map(\.kind), [
      .context, .context, .context, .deletion, .addition, .context, .context,
    ])
  }

  private let consecutiveAdditionsFixture = """
    diff --git a/seq.txt b/seq.txt
    index de98044..9405325 100644
    --- a/seq.txt
    +++ b/seq.txt
    @@ -1,3 +1,5 @@
     a
     b
     c
    +d
    +e

    """

  private let consecutiveDeletionsFixture = """
    diff --git a/seq2.txt b/seq2.txt
    index de98044..7898192 100644
    --- a/seq2.txt
    +++ b/seq2.txt
    @@ -1,3 +1 @@
     a
    -b
    -c

    """

  func testConsecutiveAdditionsGetIncrementingNewLineNumbers() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(consecutiveAdditionsFixture).first)
    let hunk = try XCTUnwrap(diff.hunks.first)
    XCTAssertEqual(hunk.lines, [
      DiffLine(kind: .context, text: "a", oldLineNumber: 1, newLineNumber: 1),
      DiffLine(kind: .context, text: "b", oldLineNumber: 2, newLineNumber: 2),
      DiffLine(kind: .context, text: "c", oldLineNumber: 3, newLineNumber: 3),
      DiffLine(kind: .addition, text: "d", oldLineNumber: nil, newLineNumber: 4),
      DiffLine(kind: .addition, text: "e", oldLineNumber: nil, newLineNumber: 5),
    ])
  }

  func testConsecutiveDeletionsGetIncrementingOldLineNumbers() throws {
    let diff = try XCTUnwrap(GitDiffParser.parse(consecutiveDeletionsFixture).first)
    let hunk = try XCTUnwrap(diff.hunks.first)
    XCTAssertEqual(hunk.lines, [
      DiffLine(kind: .context, text: "a", oldLineNumber: 1, newLineNumber: 1),
      DiffLine(kind: .deletion, text: "b", oldLineNumber: 2, newLineNumber: nil),
      DiffLine(kind: .deletion, text: "c", oldLineNumber: 3, newLineNumber: nil),
    ])
  }

  func testParsesMultipleFilesInOneStream() {
    let diffs = GitDiffParser.parse(modifiedFixture + newFileFixture)
    XCTAssertEqual(diffs.count, 2)
    XCTAssertEqual(diffs[0].newPath, "modified.txt")
    XCTAssertEqual(diffs[1].newPath, "added.txt")
  }

  func testEmptyDiffProducesNoFiles() {
    XCTAssertTrue(GitDiffParser.parse("").isEmpty)
  }
}
