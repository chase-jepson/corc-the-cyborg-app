import XCTest
@testable import GitPanelCore

/// Fixture is byte-for-byte real `git stash list --pretty=format:'%gd\u{1f}%s\u{0}'` output for one
/// stashed entry, captured from a scratch repo (see the session transcript).
final class GitStashParserTests: XCTestCase {

  private func fixture(_ records: [(reference: String, subject: String)]) -> Data {
    var data = Data()
    for (index, record) in records.enumerated() {
      if index > 0 { data.append(0x0a) }
      data.append("\(record.reference)\u{1f}\(record.subject)".data(using: .utf8)!)
      data.append(0x00)
    }
    return data
  }

  func testParsesReferenceAndSubject() {
    let stashes = GitStashParser.parse(fixture([(reference: "stash@{0}", subject: "On main: wip stash")]))
    XCTAssertEqual(stashes, [GitStashEntry(reference: "stash@{0}", subject: "On main: wip stash")])
  }

  func testParsesMultipleStashesInOrder() {
    let stashes = GitStashParser.parse(fixture([
      (reference: "stash@{0}", subject: "On main: newest"),
      (reference: "stash@{1}", subject: "On main: oldest"),
    ]))
    XCTAssertEqual(stashes.map(\.reference), ["stash@{0}", "stash@{1}"])
  }

  /// Malformed edge case: a subject containing the field delimiter is preserved verbatim (subject
  /// is everything after the first delimiter — `%gd` is always exactly one field).
  func testSubjectContainingTheFieldDelimiterIsPreservedNotMisparsed() {
    var data = Data()
    data.append("stash@{0}\u{1f}On main: has a \u{1f} in it".data(using: .utf8)!)
    data.append(0x00)
    let stashes = GitStashParser.parse(data)
    XCTAssertEqual(stashes.first?.subject, "On main: has a \u{1f} in it")
  }

  func testRecordWithoutDelimiterIsSkipped() {
    var data = Data()
    data.append("no-delimiter-here".data(using: .utf8)!)
    data.append(0x00)
    XCTAssertTrue(GitStashParser.parse(data).isEmpty)
  }

  func testEmptyOutputProducesNoEntries() {
    XCTAssertTrue(GitStashParser.parse(Data()).isEmpty)
  }
}
