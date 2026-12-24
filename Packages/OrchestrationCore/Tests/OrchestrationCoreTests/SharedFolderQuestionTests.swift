import OrchestrationCore
import XCTest

/// review-hres SH2: P7's question is a new presentation at every ask, so one SwiftUI dropped never blocks the
/// next — New Session's own question included.
final class SharedFolderQuestionTests: XCTestCase {
  /// ⟲ With none up, an ask puts the question up at once.
  func testAnAskWithNoneUpGoesUpAtOnce() {
    var question = SharedFolderQuestion<String>()
    XCTAssertTrue(question.ask("form"))
    XCTAssertEqual(question.start, "form")
  }

  /// ⟲ A question still marked up (dropped, never closed) is taken down first: `isPresented` turns false, and
  /// the next turn's ask turns it true again — the change SwiftUI presents on.
  func testAStaleQuestionIsTakenDownBeforeTheNextGoesUp() {
    var question = SharedFolderQuestion<String>()
    _ = question.ask("use other")

    XCTAssertFalse(question.ask("form"))
    XCTAssertNil(question.start)
    XCTAssertTrue(question.ask("form"))
    XCTAssertEqual(question.start, "form")
  }

  /// ⟲ An answer, Cancel or a dismissal takes it down; the next ask goes up at once.
  func testClosedTakesItDown() {
    var question = SharedFolderQuestion<String>()
    _ = question.ask("form")
    question.closed()
    XCTAssertNil(question.start)
    XCTAssertTrue(question.ask("use other"))
    XCTAssertEqual(question.start, "use other")
  }
}
