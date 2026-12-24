import XCTest
@testable import DocumentCore

final class MergeRegionTests: XCTestCase {
  private func merge(_ base: String, _ local: String, _ external: String) throws -> (bytes: [UInt8], report: MergeReport) {
    let conflict = Conflict(base: RevisionedBytes(Array(base.utf8)), local: RevisionedBytes(Array(local.utf8)),
      external: RevisionedBytes(Array(external.utf8)))
    guard case let .merged(result, report) = DocumentReconciler().resolve(conflict, choosing: .merge) else {
      XCTFail("The fixture has valid UTF-8 and must reach Merge")
      throw CocoaError(.fileReadCorruptFile)
    }
    return (result.bytes, report)
  }

  private func assertClean(_ base: String, _ local: String, _ external: String, _ expected: String,
    file: StaticString = #filePath, line: UInt = #line) throws {
    let result = try merge(base, local, external)
    XCTAssertEqual(result.bytes, Array(expected.utf8), file: file, line: line)
    XCTAssertFalse(result.report.hasConflicts, file: file, line: line)
  }

  func testSharedInsertionReplacementAndDeletionAppearOnceBesideAnIndependentEdit() throws {
    try assertClean("a\nb\n", "shared\na\nb\n", "shared\na\nb\nextra\n", "shared\na\nb\nextra\n")
    try assertClean("a\nb\n", "same\nb\n", "same\nb\nextra\n", "same\nb\nextra\n")
    try assertClean("r\ndrop\nr\nend", "r\nr\nend", "r\nr\nEND", "r\nr\nEND")
  }

  func testWholeRevisionsRetainBOMMixedTerminatorsAndMissingFinalNewline() throws {
    let a = "\u{feff}first\rsecond\r\nlast"
    let b = "\u{feff}first\rchanged\r\nlast"
    try assertClean(a, a, b, b)
    try assertClean(a, b, a, b)
    try assertClean(a, b, b, b)
    try assertClean(a, "\u{feff}LOCAL\rsecond\r\nlast", "\u{feff}first\rsecond\r\nEXTERNAL",
      "\u{feff}LOCAL\rsecond\r\nEXTERNAL")
  }

  func testAdjacentReplacementsAndInsertionsAtBothBoundariesFollowFileOrder() throws {
    try assertClean("a\nb\nc", "A\nb\nc", "a\nB\nc", "A\nB\nc")
    for (edit, insert, expected) in [
      ("a\nB\nc", "a\nnew\nb\nc", "a\nnew\nB\nc"),
      ("a\nB\nc", "a\nb\nnew\nc", "a\nB\nnew\nc"),
    ] {
      try assertClean("a\nb\nc", edit, insert, expected)
      try assertClean("a\nb\nc", insert, edit, expected)
    }
  }

  func testSharedInsertionFoldedIntoTheOtherWritersReplacementAppearsOnce() throws {
    for (left, right) in [
      ("a\nX\nb\n", "a\nX\nB\n"),
      ("a\nb\nX\n", "a\nB\nX\n"),
      ("X\na\nY\nb\n", "X\nA\nY\nb\n"),
      ("a\nx\ny\nb\n", "a\nx\ny\nB\n"),
    ] {
      try assertClean("a\nb\n", left, right, right)
      try assertClean("a\nb\n", right, left, right)
    }
  }

  func testUnequalSamePointInsertionsKeepBothByteDistinctAlternatives() throws {
    let result = try merge("anchor\r\n", "é\r\nanchor\r\n", "e\u{301}\r\nanchor\r\n")
    let conflict = try XCTUnwrap(result.report.conflictRegions.first)
    XCTAssertEqual(conflict.localBytes, Array("é\r\n".utf8))
    XCTAssertEqual(conflict.externalBytes, Array("e\u{301}\r\n".utf8))
    XCTAssertEqual(result.bytes, Array("<<<<<<< local\r\né\r\n=======\r\ne\u{301}\r\n>>>>>>> external\r\nanchor\r\n".utf8))
  }

  func testOverlapReplaysAllUnchangedLinesInsideEachAlternative() throws {
    let base = "a\nb\nc\nd\ne\nf\n"
    let local = "AB\nc\nDE\nf\n"
    let external = "a\nBCD\ne\nf\n"
    let result = try merge(base, local, external)
    XCTAssertEqual(result.report.conflictRegions.count, 1)
    let region = try XCTUnwrap(result.report.conflictRegions.first)
    XCTAssertEqual(region.localLines, ["AB", "c", "DE"])
    XCTAssertEqual(region.externalLines, ["a", "BCD", "e"])
    XCTAssertEqual(result.bytes, Array("<<<<<<< local\nAB\nc\nDE\n=======\na\nBCD\ne\n>>>>>>> external\nf\n".utf8))
    let nested = try merge("a\nb\nc\nd", "ALL", "a\nB\nc\nd")
    XCTAssertEqual(nested.report.conflictRegions.first?.externalBytes, Array("a\nB\nc\nd".utf8))
    XCTAssertEqual(nested.report.conflictRegions.first?.localBytes, Array("ALL".utf8))
  }

  func testRemovingTheFinalNewlineCannotJoinAnIndependentAppendToThePreviousWord() throws {
    for (a, b) in [("a", "a\nb\n"), ("a\nb\n", "a")] {
      let result = try merge("a\n", a, b)
      let region = try XCTUnwrap(result.report.conflictRegions.first)
      XCTAssertEqual(region.localBytes, Array(a.utf8))
      XCTAssertEqual(region.externalBytes, Array(b.utf8))
    }
  }

  func testAdjacentSharedReplacementDoesNotConflictWithAnIndependentNeighbor() throws {
    for (a, b) in [("A\nb\nc\n", "A\nB\nc\n"), ("A\nB\nc\n", "A\nb\nc\n")] {
      try assertClean("a\nb\nc\n", a, b, "A\nB\nc\n")
    }
    try assertClean("a\nb\nc", "A\nB\nc", "a\nB\nC", "A\nB\nC")
    let partial = try merge("a\nb\n", "A\nB\n", "A\nX\n")
    XCTAssertEqual(partial.bytes, Array("A\n<<<<<<< local\nB\n=======\nX\n>>>>>>> external\n".utf8))
    XCTAssertEqual(partial.report.conflictRegions.first?.localLines, ["B"])
  }

  func testNestedDeletionsAndAnExtensionOfTheEntireReplacementMergeCleanly() throws {
    try assertClean("a\nb\nc\n", "b\nc\n", "c\n", "c\n")
    try assertClean("a\nb\nc\nd\n", "a\nd\n", "a\nb\n", "a\n")
    try assertClean("a\n", "A\n", "A\nextra\n", "A\nextra\n")
    try assertClean("a\n", "extra\nA\n", "A\n", "extra\nA\n")
    let deletionAgainstEdit = try merge("a\nb\n", "A\n", "A\nB\n")
    XCTAssertTrue(deletionAgainstEdit.report.hasConflicts)
    let samePoint = try merge("anchor\n", "A\nanchor\n", "A\nextra\nanchor\n")
    XCTAssertTrue(samePoint.report.hasConflicts)
  }

  func testGeneratedMarkerWidthIsUnusedAcrossTheWholeFile() throws {
    let result = try merge("x\r\n<<<<<<<< local\r\n", "=======\r\n<<<<<<<< local\r\n", "z\r\n<<<<<<<< local\r\n")
    XCTAssertEqual(result.bytes, Array("<<<<<<<<< local\r\n=======\r\n=========\r\nz\r\n>>>>>>>>> external\r\n<<<<<<<< local\r\n".utf8))
    XCTAssertEqual(result.report.conflictRegions.first?.localBytes, Array("=======\r\n".utf8))
    XCTAssertEqual(result.report.conflictRegions.first?.externalBytes, Array("z\r\n".utf8))
  }

  func testDistantEditsInALongCarriageReturnFileKeepTheLinesBetweenThem() throws {
    let base = (0..<1_600).map { "entry-\($0)\r" }
    var local = base
    var external = base
    var expected = base
    local[400] = "local\r"
    external[1_200] = "external\r"
    expected[400] = local[400]
    expected[1_200] = external[1_200]
    try assertClean(base.joined(), local.joined(), external.joined(), expected.joined())
  }

  func testSharedBOMPrecedesMarkersAndUnterminatedAlternativesAreRecoverable() throws {
    let result = try merge("\u{feff}before", "\u{feff}left", "\u{feff}right")
    XCTAssertEqual(result.bytes, Array("\u{feff}<<<<<<< local\nleft\n=======\nright\n>>>>>>> external".utf8))
    XCTAssertEqual(result.report.conflictRegions.first?.localBytes, Array("left".utf8))
    XCTAssertEqual(result.report.conflictRegions.first?.externalBytes, Array("right".utf8))
  }
}
