import HelpCore
import XCTest

/// `HelpLibrary` turns the topic files into what the Help window shows: parsed topics in outline
/// order, checked links, the generated Keyboard Shortcuts page and a search index.
final class HelpLibraryTests: XCTestCase {
  private func topic(_ id: String, _ markdown: String) -> HelpTopic {
    HelpTopic(id: id, markdown: markdown)
  }

  private let outline = [
    HelpTopicGroup(title: "Basics", topicIDs: ["b", "a"]),
    HelpTopicGroup(title: "Reference", topicIDs: [HelpLibrary.keyboardShortcutsTopicID]),
  ]

  private var shortcutsTopic: HelpTopic {
    topic(HelpLibrary.keyboardShortcutsTopicID, "# Keyboard Shortcuts\n\nEvery key.\n")
  }

  func testListsTopicsInOutlineOrderUnderTheirGroups() throws {
    let library = try HelpLibrary(
      topics: [topic("a", "# A\n\nText.\n"), topic("b", "# B\n\nSee [A](a.md).\n"), shortcutsTopic],
      outline: outline)

    XCTAssertEqual(library.groups.map(\.title), ["Basics", "Reference"])
    XCTAssertEqual(library.groups.map { $0.topics.map(\.id) }, [["b", "a"], ["keyboard-shortcuts"]])
    XCTAssertEqual(library.topic("a")?.document.title, "A")
  }

  func testALinkToATopicThatDoesNotExistIsAnError() {
    XCTAssertThrowsError(
      try HelpLibrary(
        topics: [topic("a", "# A\n\nText.\n"), topic("b", "# B\n\nSee [C](c.md).\n"), shortcutsTopic],
        outline: outline)
    ) { error in
      XCTAssertEqual(error as? HelpLibraryError, .brokenLink(topic: "b", link: "c.md"))
    }
  }

  func testOnlyTopicFilesAndHTTPSLinksAreAllowed() throws {
    for link in ["a.md#part", "./a.md", "http://example.com", "mailto:x@example.com", "a"] {
      XCTAssertThrowsError(
        try HelpLibrary(
          topics: [topic("a", "# A\n\nText.\n"), topic("b", "# B\n\n[x](\(link))\n"), shortcutsTopic],
          outline: outline),
        link)
    }
    XCTAssertNoThrow(
      try HelpLibrary(
        topics: [topic("a", "# A\n\nText.\n"), topic("b", "# B\n\n[x](https://example.com)\n"), shortcutsTopic],
        outline: outline))
  }

  func testATopicFileMissingFromTheOutlineIsAnError() {
    XCTAssertThrowsError(
      try HelpLibrary(
        topics: [topic("a", "# A\n\nT.\n"), topic("b", "# B\n\nT.\n"), topic("z", "# Z\n\nT.\n"), shortcutsTopic],
        outline: outline)
    ) { error in
      XCTAssertEqual(error as? HelpLibraryError, .notInOutline("z"))
    }
  }

  func testAnOutlineEntryWithoutATopicFileIsAnError() {
    XCTAssertThrowsError(try HelpLibrary(topics: [topic("a", "# A\n\nT.\n"), shortcutsTopic], outline: outline)) {
      XCTAssertEqual($0 as? HelpLibraryError, .missingTopic("b"))
    }
  }

  func testTwoSectionsWithOneHeadingAreAnError() {
    XCTAssertThrowsError(
      try HelpLibrary(
        topics: [topic("a", "# A\n\n## Fix\n\nOne.\n\n## Fix\n\nTwo.\n"), topic("b", "# B\n\nT.\n"), shortcutsTopic],
        outline: outline)
    ) { error in
      XCTAssertEqual(error as? HelpLibraryError, .duplicateSection(topic: "a", section: "fix"))
    }
  }

  func testAParseErrorNamesTheTopic() {
    XCTAssertThrowsError(
      try HelpLibrary(
        topics: [topic("a", "# A\n\n* star\n"), topic("b", "# B\n\nT.\n"), shortcutsTopic], outline: outline)
    ) { error in
      guard case .parse(let id, let parseError)? = error as? HelpLibraryError else {
        return XCTFail("expected a parse error, got \(error)")
      }
      XCTAssertEqual(id, "a")
      XCTAssertEqual(parseError.line, 3)
    }
  }

  func testTheKeyboardShortcutsTopicEndsWithTheCatalogTables() throws {
    let library = try HelpLibrary(
      topics: [topic("a", "# A\n\nT.\n"), topic("b", "# B\n\nT.\n"), shortcutsTopic], outline: outline)

    let blocks = try XCTUnwrap(library.topic(HelpLibrary.keyboardShortcutsTopicID)?.document.blocks)

    XCTAssertEqual(blocks.first?.plainText, "Every key.")
    XCTAssertEqual(Array(blocks.dropFirst()), ShortcutCatalog.helpBlocks())
    XCTAssertEqual(library.search.search("maximize").first?.topicID, HelpLibrary.keyboardShortcutsTopicID)
  }

  func testMapsATopicLinkToItsID() {
    XCTAssertEqual(HelpLibrary.topicID(forLink: "git.md"), "git")
    XCTAssertNil(HelpLibrary.topicID(forLink: "https://example.com/git.md"))
    XCTAssertNil(HelpLibrary.topicID(forLink: "git.md#history"))
  }
}
