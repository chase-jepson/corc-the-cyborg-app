import Foundation
import OrchestrationCore
import XCTest
@testable import CorcAsksCore

/// Step 6 A1 #5: Later and Dismiss hide an ask in the bubble only, keyed by its identity, and drop when the ask
/// leaves the feed, so the next time it comes it shows.
final class AskBookTests: XCTestCase {
  private let waitingAPI = CorcAskID.waiting(pane: Ask.api)

  private func waiting(_ isWaiting: Bool, at seconds: TimeInterval = 0) -> AskSources {
    Ask.sources([Ask.pane(waiting: isWaiting)], at: Ask.t0 + seconds)
  }

  func testLaterHidesTheAskInTheBubble() {
    let live = waiting(true)
    let result = AskAnswer.perform(.bubble(waitingAPI, .later), live: live, book: CorcAskBook().updated(with: live))
    XCTAssertEqual(result.outcome, .hidden)
    XCTAssertEqual(result.book.hidden, [waitingAPI: .later])
    XCTAssertEqual(result.book.visible(CorcAskFeed.asks(from: live)), [])
  }

  func testALaterDropsWhenItsAskLeavesSoItsNextComingShows() {
    var book = CorcAskBook().updated(with: waiting(true))
    book = AskAnswer.perform(.bubble(waitingAPI, .later), live: waiting(true), book: book).book
    book = book.updated(with: waiting(false, at: 1))
    XCTAssertEqual(book.hidden, [:], "the ask left: its Later went with it")
    book = book.updated(with: waiting(true, at: 2))
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: waiting(true, at: 2))).map(\.id), [waitingAPI])
    XCTAssertEqual(book.firstSeen[waitingAPI], Ask.t0 + 2, "a new coming is new")
  }

  func testADismissedFailedMessageStaysHiddenWhileItStays() {
    var live = Ask.sources()
    live.failedMessages = [AskFailedMessage(id: Ask.message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: .offered)]
    var book = CorcAskBook().updated(with: live)
    let result = AskAnswer.perform(.bubble(.failedMessage(Ask.message), .dismiss), live: live, book: book)
    XCTAssertEqual(result.outcome, .hidden)
    book = result.book.updated(with: live)
    XCTAssertEqual(book.hidden, [.failedMessage(Ask.message): .dismissed])
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: live)), [])
  }

  /// Later and Dismiss never touch the banner: an ask whose banner has no "no" of its own puts it off in the bubble
  /// only, never through the banner's Do Nothing (which takes the banner off the board).
  func testTheNoOfABannerWithoutItsOwnNoIsBubbleOnly() throws {
    let banners: [PaneAutomationBanner?] = [
      Ask.rotation(Ask.pending(.context, isForced: true)), Ask.rotation(Ask.pending(.context, wait: .askFirst)),
      Ask.rotation(Ask.pending(.contextFull, isContextFull: true)), Ask.messageLoop(), Ask.breaker, Ask.lastTurnFailed,
      Ask.paused(Ask.changed, provider: .claude),
      Ask.limit(.waitAndResume, hasTarget: false, autoContinue: .knownOff),
    ]
    for banner in banners {
      let ask = try XCTUnwrap(Ask.only(Ask.showing(banner)))
      let no = try XCTUnwrap(ask.no)
      XCTAssertEqual(no.route.handler, .bubbleOnly, ask.words)
      XCTAssertTrue(no.route == .later || no.route == .dismiss, ask.words)
      let live = Ask.showing(banner)
      XCTAssertEqual(AskAnswer.perform(.bubble(ask.id, no.route), live: live, book: CorcAskBook()).outcome, .hidden, ask.words)
    }
  }

  func testUnseenNamesOnlyTheAsksTheBookHasNotSeen() {
    let book = CorcAskBook().updated(with: waiting(true))
    let both = Ask.sources([Ask.pane(waiting: true), Ask.pane(Ask.web, "web", waiting: true)], at: Ask.t0 + 1)
    XCTAssertEqual(book.unseen(CorcAskFeed.asks(from: both)).map(\.id), [.waiting(pane: Ask.web)])
  }

  /// A click can come before the ask's first fold: an answered or put-off ask plays no new-ask sound (A1 fix R5).
  func testUnseenSkipsAnAskAnsweredOrPutOffBeforeItsFirstFold() throws {
    let live = Ask.sources([Ask.pane(board: Ask.board([try XCTUnwrap(Ask.rotation(Ask.pending(.context)))])), Ask.pane(Ask.web, "web", waiting: true)])
    let rotation = CorcAskID.banner(pane: Ask.api, source: .rotation, occurrence: 1)
    var book = AskAnswer.perform(.bubble(rotation, Ask.onBanner(.rotateNow)), live: live, book: CorcAskBook()).book
    book = AskAnswer.perform(.bubble(.waiting(pane: Ask.web), .later), live: live, book: book).book
    XCTAssertEqual(book.unseen(CorcAskFeed.asks(from: live)), [])
    XCTAssertEqual(CorcAskBook().unseen(CorcAskFeed.asks(from: live)).count, 2)
  }
}
