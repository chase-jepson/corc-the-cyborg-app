import Foundation
import HelpCore
import XCTest

/// "Delete moves to Trash" (2026-11-01): Help says the file tree moves a file to the Trash, and offers a
/// separate permanent delete when the Trash cannot take it.
final class HelpTrashLinesTests: XCTestCase {
  private func topic() throws -> String {
    try XCTUnwrap(HelpCatalog.bundledTopics().first { $0.id == "files-and-editor" }).markdown
  }

  func testHelpSaysDeleteGoesToTheTrash() throws {
    let text = try topic()
    XCTAssertTrue(text.contains("**Move to Trash**"))
    XCTAssertTrue(text.contains("Put Back"))
    XCTAssertTrue(text.contains("**Delete Permanently**"))
    XCTAssertFalse(text.contains("removes a file or folder for good"), "the old claim is gone")
    XCTAssertFalse(text.contains("**Delete**"), "the old menu word is gone")
  }
}
