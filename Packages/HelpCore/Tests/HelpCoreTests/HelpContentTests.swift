import HelpCore
import XCTest

/// The shipped topics (plan A15): each parses with the strict parser, the outline lists each once,
/// tables are rectangular, links resolve, and every shortcut written with glyphs is one the
/// catalog has, in the catalog's spelling.
final class HelpContentTests: XCTestCase {
  func testTheBundledTopicsLoadParseAndLinkCleanly() {
    XCTAssertNoThrow(try HelpLibrary.bundled())
  }

  func testTheOutlineListsEveryBundledTopicExactlyOnce() throws {
    let files = try HelpCatalog.bundledTopics().map(\.id).sorted()
    let listed = HelpOutline.groups.flatMap(\.topicIDs)

    XCTAssertEqual(listed.sorted(), files)
    XCTAssertEqual(Set(listed).count, listed.count, "a topic is listed twice")
    XCTAssertEqual(files.count, 19)
  }

  /// ⟲ Step 6 U4: the Corc topic exists, the Basics group lists it once, and it has its own sidebar symbol.
  func testTheCorcTopicIsInTheBasicsGroupWithItsOwnSymbol() throws {
    let topic = try XCTUnwrap(HelpCatalog.bundledTopics().first { $0.id == "corc" })
    XCTAssertEqual(topic.title, "Corc the Cyborg")
    let basics = try XCTUnwrap(HelpOutline.groups.first { $0.title == "Basics" })
    XCTAssertEqual(basics.topicIDs.filter { $0 == "corc" }.count, 1)
    XCTAssertEqual(HelpOutline.symbol(for: "corc"), "bubble.left")
    XCTAssertNotNil(try HelpLibrary.bundled().topic("corc"))
  }

  func testEveryTableRowHasAsManyCellsAsItsHeader() throws {
    for topic in try HelpLibrary.bundled().topics {
      for case .table(let table) in topic.document.blocks {
        for row in table.rows {
          XCTAssertEqual(row.count, table.header.count, "\(topic.id): \(row.map(\.plainText))")
        }
      }
    }
  }

  func testEveryGlyphShortcutInTheTopicsIsACatalogShortcut() throws {
    let known = ShortcutText.catalogDisplays
    var checked = 0
    for topic in try HelpCatalog.bundledTopics() {
      let document = try HelpMarkdownParser.parse(topic.markdown)
      let text = document.blocks.flatMap(\.inlines).map(\.plainText)
      for run in text.flatMap(ShortcutText.glyphRuns(in:)) {
        checked += 1
        XCTAssertTrue(known.contains(run), "\(topic.id).md writes \(run), which is not a ShortcutCatalog display")
      }
    }
    XCTAssertGreaterThan(checked, 20, "the topics name shortcuts; finding almost none means the scan broke")
  }

  func testEveryInternalLinkOpensATopic() throws {
    let library = try HelpLibrary.bundled()
    for topic in library.topics {
      for link in topic.document.blocks.flatMap(\.inlines).flatMap(\.links) where !link.hasPrefix("https://") {
        let id = try XCTUnwrap(HelpLibrary.topicID(forLink: link), "\(topic.id): \(link)")
        XCTAssertNotNil(library.topic(id), "\(topic.id): \(link)")
      }
    }
  }

  /// ⟲ QA pass 3 H1: every topic in the sidebar has its own symbol, not the fallback page.
  func testEveryOutlineTopicHasItsOwnSidebarSymbol() {
    for id in HelpOutline.groups.flatMap(\.topicIDs) {
      XCTAssertNotNil(HelpOutline.symbols[id], "\(id) has no Help sidebar symbol")
    }
    XCTAssertEqual(HelpOutline.symbol(for: "playbooks"), "checklist")
    XCTAssertEqual(HelpOutline.symbol(for: "no-such-topic"), "doc.text")
  }

  /// ⟲ QA pass 3 H2: a percent reads "52%", as macOS writes it in English and as the app shows it,
  /// never "52 %".
  func testTopicsWritePercentsWithoutASpace() throws {
    var checked = 0
    for topic in try HelpCatalog.bundledTopics() {
      checked += topic.markdown.filter { $0 == "%" }.count
      XCTAssertNil(
        topic.markdown.range(of: #"[0-9][ \x{00A0}\x{202F}]+%"#, options: .regularExpression),
        "\(topic.id).md writes a space before %")
    }
    XCTAssertGreaterThan(checked, 10, "the topics name percents; finding almost none means the scan broke")
  }
}
