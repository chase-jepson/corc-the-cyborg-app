import Foundation
import OrchestrationCore
import XCTest
@testable import CorcAsksCore

/// Step 6 A1 #2: the bubble's order — limit, context full, rotation, changed contract, messages, waiting, playbooks,
/// file conflicts, notifications off — then oldest first; asks first seen together keep the snapshot's order.
final class FeedOrderTests: XCTestCase {
  /// One ask of every kind, spread over two panes so that no source order matches the bubble's.
  private func everyKind() -> AskSources {
    let web = Ask.board([Ask.messageLoop(), Ask.rotation(Ask.pending(.contextFull, isContextFull: true))].compactMap { $0 }, pane: Ask.web)
    let api = Ask.board(
      [Ask.paused(Ask.changed, provider: .claude), Ask.rotation(Ask.pending(.budget)), Ask.nearLimit()].compactMap { $0 })
    var sources = Ask.sources([Ask.pane(Ask.web, "web", board: web, waiting: true), Ask.pane(board: api)])
    sources.isNotificationsOffNoticeVisible = true
    sources.fileConflicts = [AskFileConflict(tab: Ask.mainSwift)]
    sources.playbookUnreadableState = "damaged"
    return sources
  }

  func testTheFeedIsInTheBubblesOrderByKind() {
    XCTAssertEqual(
      CorcAskFeed.asks(from: everyKind()).map(\.kind),
      [.limit, .contextFull, .rotation, .changedContract, .messages, .waiting, .playbooks, .fileConflict, .notificationsOff])
  }

  func testAsksOfOneKindKeepTheSnapshotsOrder() {
    let sources = Ask.sources([Ask.pane(Ask.web, "web", waiting: true), Ask.pane(waiting: true)])
    XCTAssertEqual(CorcAskFeed.asks(from: sources).map(\.id), [.waiting(pane: Ask.web), .waiting(pane: Ask.api)])
  }

  func testTheBubbleShowsTheOldestAskOfAKindFirst() {
    let apiOnly = Ask.sources([Ask.pane(Ask.web, "web"), Ask.pane(waiting: true)], at: Ask.t0)
    let both = Ask.sources([Ask.pane(Ask.web, "web", waiting: true), Ask.pane(waiting: true)], at: Ask.t0 + 5)
    let book = CorcAskBook().updated(with: apiOnly).updated(with: both)
    XCTAssertEqual(
      book.visible(CorcAskFeed.asks(from: both)).map(\.id), [.waiting(pane: Ask.api), .waiting(pane: Ask.web)],
      "api waited first, though web comes first in the grid")
  }

  func testKindBeatsAgeInTheBubble() {
    let waitingFirst = Ask.sources([Ask.pane(waiting: true)], at: Ask.t0)
    let limitLater = Ask.sources(
      [Ask.pane(board: Ask.board([Ask.limit()]), waiting: true)], at: Ask.t0 + 5)
    let book = CorcAskBook().updated(with: waitingFirst).updated(with: limitLater)
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: limitLater)).map(\.kind), [.limit, .waiting])
  }

  func testAsksFirstSeenTogetherKeepTheFeedsOrder() {
    let sources = Ask.sources([Ask.pane(Ask.web, "web", waiting: true), Ask.pane(waiting: true)])
    let book = CorcAskBook().updated(with: sources)
    XCTAssertEqual(
      book.visible(CorcAskFeed.asks(from: sources)).map(\.id), [.waiting(pane: Ask.web), .waiting(pane: Ask.api)])
  }

  func testAPaneListedTwiceGivesEachAskOnce() {
    let sources = Ask.sources([Ask.pane(waiting: true), Ask.pane(waiting: true)])
    XCTAssertEqual(CorcAskFeed.asks(from: sources).map(\.id), [.waiting(pane: Ask.api)])
  }
}
