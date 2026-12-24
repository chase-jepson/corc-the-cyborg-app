import Foundation
import HelpCore
import XCTest

/// The topic files reach HelpCore's resource bundle and each yields its heading as the title the
/// Help sidebar shows. A missing bundle is an error the Help window can show, never a crash.
final class HelpCatalogTests: XCTestCase {
  func testLoadsTheBundledTopicWithItsHeadingAsTitle() throws {
    let topic = try XCTUnwrap(HelpCatalog.bundledTopics().first { $0.id == "getting-started" })

    XCTAssertEqual(topic.title, "Getting Started")
    XCTAssertTrue(topic.markdown.hasPrefix("# Getting Started\n"))
  }

  func testAMissingResourceBundleIsAThrownErrorNotACrash() throws {
    let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: empty) }

    XCTAssertThrowsError(try HelpCatalog.bundledTopics(searching: [empty])) { error in
      XCTAssertEqual(error as? HelpCatalogError, .resourceBundleMissing)
    }
  }

  func testFindsTheResourceBundleInAFolderThatHoldsIt() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let topics = folder.appendingPathComponent("\(HelpCatalog.resourceBundleName)/Contents/Resources/Topics")
    try FileManager.default.createDirectory(at: topics, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try "# Only\n\nText.\n".write(to: topics.appendingPathComponent("only.md"), atomically: true, encoding: .utf8)

    let found = try HelpCatalog.bundledTopics(searching: [folder])

    XCTAssertEqual(found.map(\.id), ["only"])
  }

  func testATitleSurvivesWindowsLineEndingsAndAByteOrderMark() {
    XCTAssertEqual(HelpTopic(id: "t", markdown: "# Sessions\r\n\r\nText.\r\n").title, "Sessions")
    XCTAssertEqual(HelpTopic(id: "t", markdown: "\u{FEFF}# Sessions\n\nText.\n").title, "Sessions")
    XCTAssertEqual(HelpTopic(id: "t", markdown: "\n# Late\n").title, "")
  }
}
