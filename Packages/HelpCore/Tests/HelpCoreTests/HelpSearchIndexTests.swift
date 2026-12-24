import HelpCore
import XCTest

/// The Help sidebar's search: title and body, case- and diacritic-insensitive, title matches first,
/// each hit pointing at the sections that matched with a snippet.
final class HelpSearchIndexTests: XCTestCase {
  private func index(_ topics: [(String, String)]) throws -> HelpSearchIndex {
    HelpSearchIndex(
      topics: try topics.map { id, markdown in (id: id, document: try HelpMarkdownParser.parse(markdown)) })
  }

  func testMatchesIgnoringCaseAndDiacritics() throws {
    let index = try index([("cafe", "# Café Notes\n\nThe RÉSUMÉ of a session.\n")])

    XCTAssertEqual(index.search("cafe").map(\.topicID), ["cafe"])
    XCTAssertEqual(index.search("resume").map(\.topicID), ["cafe"])
    XCTAssertEqual(index.search("RÉSUMÉ").map(\.topicID), ["cafe"])
  }

  func testATitleMatchRanksAboveBodyMatches() throws {
    let index = try index([
      ("copies", "# Own Copies\n\nA copy is a git worktree. Git makes it. Git removes it with git.\n"),
      ("git", "# Git\n\nThe panel on the right.\n"),
    ])

    XCTAssertEqual(index.search("git").map(\.topicID), ["git", "copies"])
  }

  func testEveryWordMustMatchSomewhereInTheTopic() throws {
    let index = try index([
      ("a", "# Sessions\n\nA shell runs one program.\n"),
      ("b", "# Agents\n\nAn agent runs in its own copy.\n"),
    ])

    XCTAssertEqual(index.search("own copy").map(\.topicID), ["b"])
    XCTAssertEqual(index.search("sessions program").map(\.topicID), ["a"])
    XCTAssertEqual(index.search("sessions copy"), [])
  }

  func testAHitListsTheMatchingSectionsWithASnippetAroundTheMatch() throws {
    let index = try index([
      (
        "git",
        "# Git\n\nThe Git panel shows your folder.\n\n## Commit and Push\n\nType a message, then click Commit."
          + " The first push sets the upstream.\n\n## History\n\nThe last 50 commits.\n"
      )
    ])

    let hit = try XCTUnwrap(index.search("upstream").first)

    XCTAssertEqual(hit.sections.map(\.sectionID), ["commit-and-push"])
    XCTAssertEqual(hit.sections.first?.sectionTitle, "Commit and Push")
    let snippet = try XCTUnwrap(hit.sections.first?.snippet)
    XCTAssertTrue(String(snippet.characters).contains("sets the upstream"), String(snippet.characters))
    let bold = snippet.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
      .map { String(snippet[$0.range].characters) }
    XCTAssertEqual(bold, ["upstream"])
  }

  func testATitleOnlyMatchPointsAtTheTopOfTheTopic() throws {
    let index = try index([("git", "# Git\n\nThe panel on the right.\n\n## History\n\nThe last 50 commits.\n")])

    let hit = try XCTUnwrap(index.search("git").first)

    XCTAssertEqual(hit.sections.map(\.sectionID), [HelpSection.topID])
  }

  func testAnEmptyQueryFindsNothing() throws {
    let index = try index([("git", "# Git\n\nText.\n")])

    XCTAssertEqual(index.search("   "), [])
  }
}
