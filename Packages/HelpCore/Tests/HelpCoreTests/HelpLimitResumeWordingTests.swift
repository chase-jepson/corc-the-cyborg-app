import HelpCore
import XCTest

final class HelpLimitResumeWordingTests: XCTestCase {
  func testBothHelpTopicsExplainTheThreeCodexResumeOutcomes() throws {
    let topics = try HelpCatalog.bundledTopics()
    let usage = try XCTUnwrap(topics.first { $0.id == "usage-limits" })
    let trouble = try XCTUnwrap(topics.first { $0.id == "troubleshooting" })
    _ = try HelpMarkdownParser.parse(usage.markdown)
    _ = try HelpMarkdownParser.parse(trouble.markdown)
    for line in ["continue", "/goal resume"] {
      XCTAssertTrue(usage.markdown.contains(line), usage.markdown)
      XCTAssertTrue(trouble.markdown.contains(line), trouble.markdown)
    }
    for phrase in ["did not type the line", "For a goal, type `/goal resume`", "before sending Return", "cannot confirm a turn", "does not automatically retry"] {
      XCTAssertTrue(usage.markdown.contains(phrase), usage.markdown)
    }
    XCTAssertTrue(trouble.markdown.contains("partial text"))
    XCTAssertTrue(trouble.markdown.contains("before trying again"))
  }
}
