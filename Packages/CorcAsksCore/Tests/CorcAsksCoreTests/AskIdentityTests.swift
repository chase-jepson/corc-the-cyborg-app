import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Step 6 A1 #3: a banner ask is (pane, source, occurrence). A re-publish with new numbers keeps it; a clear and a
/// publish, or a new kind, makes a new ask, and a Later on the old one does not hide it.
final class AskIdentityTests: XCTestCase {
  private func dueAt(_ percent: Int) -> PaneAutomationBanner {
    Ask.rotation(Ask.pending(.context), percent: percent)!
  }

  private func feed(_ board: PaneAutomationBoardState, at now: Date = Ask.t0) -> [CorcAsk] {
    CorcAskFeed.asks(from: Ask.sources([Ask.pane(board: board)], at: now))
  }

  func testAChangedPercentKeepsTheAsk() throws {
    var board = Ask.board([dueAt(72)])
    let first = try XCTUnwrap(feed(board).first)
    board.publish(dueAt(80), pane: Ask.api)
    let second = try XCTUnwrap(feed(board).first)
    XCTAssertNotEqual(first.words, second.words, "the words follow the numbers")
    XCTAssertEqual(second.id, first.id)
    XCTAssertEqual(first.id, .banner(pane: Ask.api, source: .rotation, occurrence: 1))
  }

  func testALaterOnAnAskStillHidesItAfterItsNumbersMove() throws {
    var board = Ask.board([dueAt(72)])
    var book = CorcAskBook().updated(with: Ask.sources([Ask.pane(board: board)]))
    let ask = try XCTUnwrap(feed(board).first)
    book = AskAnswer.perform(.bubble(ask.id, .later), live: Ask.sources([Ask.pane(board: board)]), book: book).book
    board.publish(dueAt(80), pane: Ask.api)
    let moved = Ask.sources([Ask.pane(board: board)], at: Ask.t0 + 1)
    book = book.updated(with: moved)
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: moved)), [], "same ask, still put off")
  }

  func testAClearAndAPublishMakeANewAskThatALaterOnTheOldOneDoesNotHide() throws {
    var board = Ask.board([dueAt(72)])
    let old = Ask.sources([Ask.pane(board: board)])
    var book = CorcAskBook().updated(with: old)
    let oldAsk = try XCTUnwrap(feed(board).first)
    book = AskAnswer.perform(.bubble(oldAsk.id, .later), live: old, book: book).book
    board.clear(.rotation, pane: Ask.api)
    board.publish(dueAt(72), pane: Ask.api)
    let again = Ask.sources([Ask.pane(board: board)], at: Ask.t0 + 1)
    let newAsk = try XCTUnwrap(CorcAskFeed.asks(from: again).first)
    XCTAssertEqual(newAsk.id, .banner(pane: Ask.api, source: .rotation, occurrence: 2))
    XCTAssertEqual(newAsk.words, oldAsk.words, "the same words: only the occurrence tells them apart")
    XCTAssertEqual(book.updated(with: again).visible([newAsk]), [newAsk])
    XCTAssertEqual(book.visible([newAsk]), [newAsk], "even before the book drops the old entry")
  }

  func testANewKindMakesANewAsk() throws {
    var board = Ask.board([dueAt(72)])
    let due = try XCTUnwrap(feed(board).first)
    board.publish(try XCTUnwrap(Ask.rotation(Ask.pending(.context, isForced: true))), pane: Ask.api)
    let forced = try XCTUnwrap(feed(board).first)
    XCTAssertNotEqual(forced.id, due.id)
  }

  func testEveryOtherAskIsKeptByItsOwnFact() throws {
    var sources = Ask.sources([Ask.pane(Ask.web, "web", waiting: true)])
    sources.failedMessages = [AskFailedMessage(id: Ask.message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: .offered)]
    sources.uncertainMessages = [AskUncertainMessage(id: Ask.message, recipientName: "api")]
    sources.playbooksNeedingReview = [AskPlaybook(key: Ask.securitySweep, displayName: "Security sweep")]
    sources.fileConflicts = [AskFileConflict(tab: Ask.mainSwift)]
    sources.playbookUnreadableState = "damaged"
    sources.isNotificationsOffNoticeVisible = true
    XCTAssertEqual(
      Set(CorcAskFeed.asks(from: sources).map(\.id)),
      [
        .waiting(pane: Ask.web), .failedMessage(Ask.message), .uncertainMessage(Ask.message),
        .playbookReview(Ask.securitySweep),
        .fileConflict(Ask.mainSwift), .playbookState, .notificationsOff,
      ])
    var renamed = sources
    renamed.panes[0].label = "web 2"
    renamed.failedMessages[0].recipientName = "api 2"
    renamed.uncertainMessages[0].recipientName = "api 2"
    renamed.playbooksNeedingReview[0].displayName = "Sweep"
    renamed.playbookUnreadableState = "another reason"
    XCTAssertEqual(CorcAskFeed.asks(from: renamed).map(\.id), CorcAskFeed.asks(from: sources).map(\.id))
  }
}
