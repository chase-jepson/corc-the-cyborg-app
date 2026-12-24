import XCTest
@testable import GitPanelCore

final class UntrackedFileDiffTests: XCTestCase {
  func testEmptyFileProducesNoHunks() {
    let diff = UntrackedFileDiff.build(path: "empty.txt", content: "")
    XCTAssertEqual(diff.newPath, "empty.txt")
    XCTAssertNil(diff.oldPath)
    XCTAssertEqual(diff.changeType, .added)
    XCTAssertTrue(diff.hunks.isEmpty)
  }

  func testMultiLineContentWithTrailingNewline() {
    let diff = UntrackedFileDiff.build(path: "new.txt", content: "a\nb\nc\n")
    let hunk = diff.hunks.first
    XCTAssertEqual(hunk?.lines, [
      DiffLine(kind: .addition, text: "a", oldLineNumber: nil, newLineNumber: 1),
      DiffLine(kind: .addition, text: "b", oldLineNumber: nil, newLineNumber: 2),
      DiffLine(kind: .addition, text: "c", oldLineNumber: nil, newLineNumber: 3),
    ])
  }

  func testContentWithNoTrailingNewlineKeepsLastLine() {
    let diff = UntrackedFileDiff.build(path: "new.txt", content: "a\nb")
    XCTAssertEqual(diff.hunks.first?.lines.map(\.text), ["a", "b"])
  }
}
