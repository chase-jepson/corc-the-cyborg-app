import XCTest
@testable import GitPanelCore

/// `GitCommand.log()`'s wire format: `%H\u{1f}%an\u{1f}%aI\u{1f}%s\u{0}` per commit. Confirmed
/// against real `git log` output (see the session transcript) that git inserts a "\n" between the
/// NUL terminator of one record and the next commit's hash (but not after the last record) — the
/// fixture below reproduces that exact byte layout rather than a hand-simplified one.
final class GitLogParserTests: XCTestCase {

  private func fixture(_ records: [[String]]) -> Data {
    var data = Data()
    for (index, fields) in records.enumerated() {
      if index > 0 { data.append(0x0a) }
      data.append(fields.joined(separator: "\u{1f}").data(using: .utf8)!)
      data.append(0x00)
    }
    return data
  }

  private let twoCommitFixture = [
    ["8726ffbe4045c0adbf3f01e42201a49377c10b37", "Test", "2026-09-08T16:39:01-06:00", "first commit"],
    ["3582a69410d17dbb56f109e547b5e318bf16ac01", "Test", "2026-09-08T16:40:12-06:00", "second commit"],
  ]

  func testParsesHashAuthorAndSubject() {
    let entries = GitLogParser.parse(fixture(twoCommitFixture))
    XCTAssertEqual(entries.first?.hash, "8726ffbe4045c0adbf3f01e42201a49377c10b37")
    XCTAssertEqual(entries.first?.author, "Test")
    XCTAssertEqual(entries.first?.subject, "first commit")
  }

  func testParsesIsoAuthorDate() {
    let entries = GitLogParser.parse(fixture(twoCommitFixture))
    XCTAssertNotNil(entries.first?.date)
  }

  func testTwoCommitFixtureEntryCount() {
    XCTAssertEqual(GitLogParser.parse(fixture(twoCommitFixture)).count, 2)
  }

  func testSecondRecordSurvivesTheInterRecordNewlineArtifact() {
    let entries = GitLogParser.parse(fixture(twoCommitFixture))
    XCTAssertEqual(entries.last?.subject, "second commit")
    XCTAssertEqual(entries.last?.hash, "3582a69410d17dbb56f109e547b5e318bf16ac01")
  }

  /// Malformed edge case: a subject that itself contains the field delimiter. Fixed-leading-field
  /// splitting (hash/author/date are always exactly 3 delimiters in) means everything after the
  /// third delimiter is the subject verbatim, stray delimiter and all — never misparsed as a
  /// truncated or shifted field.
  func testSubjectContainingTheFieldDelimiterIsPreservedNotMisparsed() {
    let hostileSubject = "fix: use \u{1f} as a sentinel in the parser"
    var data = Data()
    data.append("deadbeef\u{1f}Test\u{1f}2026-01-01T00:00:00-06:00\u{1f}\(hostileSubject)".data(using: .utf8)!)
    data.append(0x00)

    let entries = GitLogParser.parse(data)
    XCTAssertEqual(entries.count, 1)
    XCTAssertEqual(entries.first?.subject, hostileSubject)
  }

  /// Malformed edge case: a truncated record (missing the date/subject fields) must be skipped,
  /// not crash the whole parse or corrupt the entries around it.
  func testTruncatedRecordIsSkippedWithoutLosingValidNeighbors() {
    var data = Data()
    data.append("8726ffbe4045c0adbf3f01e42201a49377c10b37\u{1f}Test\u{1f}2026-09-08T16:39:01-06:00\u{1f}first commit".data(using: .utf8)!)
    data.append(0x00)
    data.append(0x0a)
    data.append("truncated-no-delimiters-at-all".data(using: .utf8)!)
    data.append(0x00)
    data.append(0x0a)
    data.append("3582a69410d17dbb56f109e547b5e318bf16ac01\u{1f}Test\u{1f}2026-09-08T16:40:12-06:00\u{1f}second commit".data(using: .utf8)!)
    data.append(0x00)

    let entries = GitLogParser.parse(data)
    XCTAssertEqual(entries.map(\.subject), ["first commit", "second commit"])
  }

  func testEmptyOutputProducesNoEntries() {
    XCTAssertTrue(GitLogParser.parse(Data()).isEmpty)
  }
}
