import Foundation
import OrchestrationCore
import SessionAllocation
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Step 6 A1 #4: `AskAnswer.perform` re-reads the live state at the click, and the answered latch refuses a second
/// answer while the state has not caught up (SHOULD-3, R7) — from the bubble and from the banner alike.
final class AskAnswerTests: XCTestCase {
  private let rotateNow = Ask.onBanner(.rotateNow)

  private func due(_ percent: Int = 72) -> AskSources {
    Ask.showing(Ask.rotation(Ask.pending(.context), percent: percent))
  }

  private let dueID = CorcAskID.banner(pane: Ask.api, source: .rotation, occurrence: 1)

  func testAnAnswerRunsTheRouteAndLatchesTheAsk() {
    let result = AskAnswer.perform(.bubble(dueID, rotateNow), live: due(), book: CorcAskBook())
    XCTAssertEqual(result.outcome, .run(rotateNow))
    XCTAssertEqual(result.book.answered, [dueID])
    XCTAssertNil(result.message)
  }

  func testAGoneAskRunsNothingAndSaysItChanged() {
    let result = AskAnswer.perform(.bubble(dueID, rotateNow), live: Ask.sources([Ask.pane()]), book: CorcAskBook())
    XCTAssertEqual(result.outcome, .changed)
    XCTAssertEqual(result.message, "That ask changed.")
    XCTAssertEqual(result.book, CorcAskBook(), "nothing latched")
    let banner = AskAnswer.perform(
      .banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .rotateNow), live: Ask.sources([Ask.pane()]),
      book: CorcAskBook())
    XCTAssertEqual(banner.outcome, .changed)
  }

  func testAClickOnAnOldOccurrenceRunsNothing() throws {
    var board = Ask.board([try XCTUnwrap(Ask.rotation(Ask.pending(.context)))])
    board.clear(.rotation, pane: Ask.api)
    board.publish(try XCTUnwrap(Ask.rotation(Ask.pending(.context))), pane: Ask.api)
    let live = Ask.sources([Ask.pane(board: board)])
    XCTAssertEqual(AskAnswer.perform(.bubble(dueID, rotateNow), live: live, book: CorcAskBook()).outcome, .changed)
    XCTAssertEqual(
      AskAnswer.perform(
        .banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .rotateNow), live: live, book: CorcAskBook()
      ).outcome, .changed)
    XCTAssertEqual(
      AskAnswer.perform(
        .banner(pane: Ask.api, source: .rotation, occurrence: 2, action: .rotateNow), live: live, book: CorcAskBook()
      ).outcome, .run(rotateNow))
  }

  /// Turn On Usage and Do Nothing vary inside one limit occurrence on purpose (A0 fix, corc's ruling): the click
  /// checks the live banner still offers the button.
  func testAButtonTheLiveBannerNoLongerOffersRunsNothing() throws {
    var board = Ask.board([Ask.limit(hasTarget: false, isUsageOn: false)])
    board.publish(Ask.limit(hasTarget: false), pane: Ask.api)
    let live = Ask.sources([Ask.pane(board: board)])
    let id = CorcAskID.banner(pane: Ask.api, source: .limit, occurrence: 1)
    XCTAssertEqual(try XCTUnwrap(CorcAskFeed.asks(from: live).first).id, id, "the same occurrence")
    let turnOn = Ask.onBanner(.turnOnUsage, source: .limit)
    XCTAssertEqual(AskAnswer.perform(.bubble(id, turnOn), live: live, book: CorcAskBook()).outcome, .changed)
    XCTAssertEqual(
      AskAnswer.perform(.banner(pane: Ask.api, source: .limit, occurrence: 1, action: .turnOnUsage), live: live, book: CorcAskBook())
        .outcome, .changed)
    XCTAssertEqual(
      AskAnswer.perform(.bubble(id, Ask.onBanner(.dismiss, source: .limit)), live: live, book: CorcAskBook()).outcome,
      .run(Ask.onBanner(.dismiss, source: .limit)))
  }

  // MARK: Looks and setup never latch (A1 fix R1)

  private let limitID = CorcAskID.banner(pane: Ask.api, source: .limit, occurrence: 1)

  private func onLimit(_ action: AutomationBannerAction) -> AskClick {
    .banner(pane: Ask.api, source: .limit, occurrence: 1, action: action)
  }

  /// Show Pane only focuses (`LimitWatchPane.performing`, `.unchanged`): the stale path's Hand Off still answers.
  func testAfterShowPaneTheBannersOwnAnswersStillRun() {
    let live = Ask.showing(Ask.limit(path: .stale))
    let show = AskAnswer.perform(onLimit(.showPane), live: live, book: CorcAskBook())
    XCTAssertEqual(show.outcome, .run(Ask.onBanner(.showPane, source: .limit)))
    XCTAssertEqual(show.book.answered, [], "a look latches nothing")
    XCTAssertEqual(AskAnswer.perform(onLimit(.handOffNow), live: live, book: show.book).outcome, .run(Ask.onBanner(.handOffNow, source: .limit)))
    let bubble = AskAnswer.perform(.bubble(limitID, Ask.onBanner(.showPane, source: .limit)), live: live, book: CorcAskBook())
    XCTAssertEqual(bubble.outcome, .run(Ask.onBanner(.showPane, source: .limit)))
    XCTAssertEqual(bubble.book.hidden, [limitID: .later], "from the bubble it hides the ask there, as Later does")
    XCTAssertEqual(bubble.book.answered, [])
    XCTAssertEqual(AskAnswer.perform(onLimit(.handOffNow), live: live, book: bubble.book).outcome, .run(Ask.onBanner(.handOffNow, source: .limit)))
  }

  /// Turn On Usage is a setup step; it drops inside the same occurrence, and the banner's Do Nothing still answers.
  func testAfterTurnOnUsageAndARepublishWithoutItDoNothingStillRuns() throws {
    var board = Ask.board([Ask.limit(hasTarget: false, isUsageOn: false)])
    var book = CorcAskBook().updated(with: Ask.sources([Ask.pane(board: board)]))
    let turnOn = AskAnswer.perform(onLimit(.turnOnUsage), live: Ask.sources([Ask.pane(board: board)]), book: book)
    XCTAssertEqual(turnOn.outcome, .run(Ask.onBanner(.turnOnUsage, source: .limit)))
    board.publish(Ask.limit(hasTarget: false), pane: Ask.api)
    let after = Ask.sources([Ask.pane(board: board)], at: Ask.t0 + 1)
    XCTAssertEqual(try XCTUnwrap(CorcAskFeed.asks(from: after).first).id, limitID, "the same occurrence")
    book = turnOn.book.updated(with: after)
    XCTAssertEqual(AskAnswer.perform(onLimit(.dismiss), live: after, book: book).outcome, .run(Ask.onBanner(.dismiss, source: .limit)))
  }

  /// A limit with only Do Nothing gets the fallback ✓ Show (focus): it hides the ask in the bubble, and the cell's Do
  /// Nothing still runs.
  func testTheFallbackShowLeavesTheBannersDoNothingOpen() {
    let live = Ask.showing(Ask.limit(hasTarget: false))
    let show = AskAnswer.perform(.bubble(limitID, .focusPane(Ask.api)), live: live, book: CorcAskBook())
    XCTAssertEqual(show.outcome, .run(.focusPane(Ask.api)))
    XCTAssertEqual(show.book.answered, [])
    XCTAssertEqual(show.book.visible(CorcAskFeed.asks(from: live)), [])
    XCTAssertEqual(AskAnswer.perform(onLimit(.dismiss), live: live, book: show.book).outcome, .run(Ask.onBanner(.dismiss, source: .limit)))
  }

  /// Every place route looks: it never latches; from the bubble it hides the ask.
  func testAPlaceRouteNeverLatches() {
    let live = Ask.sources([Ask.pane(waiting: true)])
    let show = AskAnswer.perform(.bubble(.waiting(pane: Ask.api), .focusPane(Ask.api)), live: live, book: CorcAskBook())
    XCTAssertEqual(show.outcome, .run(.focusPane(Ask.api)))
    XCTAssertEqual(show.book.answered, [])
    XCTAssertEqual(show.book.hidden, [.waiting(pane: Ask.api): .later])
  }

  /// Retry on a message that is not confirmed is a real answer: it latches until the message leaves, and a Retry
  /// that ran nothing (not retried until a search) is released.
  func testRetryOnAMessageThatIsNotConfirmedLatches() {
    var live = Ask.sources()
    live.uncertainMessages = [AskUncertainMessage(id: Ask.message, recipientName: "api")]
    let id = CorcAskID.uncertainMessage(Ask.message)
    let retry = AskAnswer.perform(.bubble(id, .retryMessage(message: Ask.message)), live: live, book: CorcAskBook())
    XCTAssertEqual(retry.outcome, .run(.retryMessage(message: Ask.message)))
    XCTAssertEqual(retry.book.answered, [id])
    XCTAssertEqual(
      AskAnswer.perform(.bubble(id, .retryMessage(message: Ask.message)), live: live, book: retry.book).outcome,
      .alreadyAnswered)
    XCTAssertEqual(
      AskAnswer.perform(.bubble(id, .retryMessage(message: Ask.message)), live: live, book: retry.book.released(id)).outcome,
      .run(.retryMessage(message: Ask.message)))
    XCTAssertEqual(retry.book.updated(with: Ask.sources()).answered, [], "delivered or requeued: the latch drops")
  }

  /// ⟲ Send Again is a real answer: it latches, so a double click sends once; one that stored nothing (a refusal)
  /// is released; and a click on a snapshot where it can no longer go runs nothing.
  func testSendAgainLatchesAndASnapshotThatRefusesItChangesTheAsk() {
    let id = CorcAskID.failedMessage(Ask.message)
    let route = CorcAskRoute.resendMessage(message: Ask.message)
    let live = failed(.offered)
    let first = AskAnswer.perform(.bubble(id, route), live: live, book: CorcAskBook())
    XCTAssertEqual(first.outcome, .run(route))
    XCTAssertEqual(first.book.answered, [id])
    XCTAssertEqual(AskAnswer.perform(.bubble(id, route), live: live, book: first.book).outcome, .alreadyAnswered)
    XCTAssertEqual(AskAnswer.perform(.bubble(id, route), live: live, book: first.book.released(id)).outcome, .run(route))
    XCTAssertEqual(first.book.updated(with: failed(.sent)).answered, [], "sent again: the ask left, its latch with it")
    let refused = AskAnswer.perform(.bubble(id, route), live: failed(.unavailable), book: CorcAskBook())
    XCTAssertEqual(refused.outcome, .changed)
    XCTAssertEqual(refused.message, "That ask changed.")
  }

  /// ⟲ Show on the Send Again ask opens the Messages list and leaves the ask in the bubble, unlatched, until Send
  /// again or Dismiss (review-msg1 SHOULD-2). Show on the not-confirmed ask, and the Show-only failed ask, still hide.
  func testShowOnTheSendAgainAskKeepsItInTheBubble() {
    let id = CorcAskID.failedMessage(Ask.message)
    let show = CorcAskRoute.openMessages(message: Ask.message)
    let live = failed(.offered)
    let shown = AskAnswer.perform(.bubble(id, show), live: live, book: CorcAskBook().updated(with: live))
    XCTAssertEqual(shown.outcome, .run(show))
    XCTAssertEqual(shown.book.hidden, [:])
    XCTAssertEqual(shown.book.answered, [])
    XCTAssertEqual(shown.book.updated(with: live).visible(CorcAskFeed.asks(from: live)).map(\.id), [id])
    let send = AskAnswer.perform(.bubble(id, .resendMessage(message: Ask.message)), live: live, book: shown.book)
    XCTAssertEqual(send.outcome, .run(.resendMessage(message: Ask.message)), "Send again still answers after Show")

    let showOnly = AskAnswer.perform(.bubble(id, show), live: failed(.unavailable), book: CorcAskBook())
    XCTAssertEqual(showOnly.book.hidden, [id: .later], "the Show-only ask is a look, as before")
    var notConfirmed = Ask.sources()
    notConfirmed.uncertainMessages = [AskUncertainMessage(id: Ask.message, recipientName: "api")]
    let uncertainID = CorcAskID.uncertainMessage(Ask.message)
    let lookedAt = AskAnswer.perform(.bubble(uncertainID, show), live: notConfirmed, book: CorcAskBook())
    XCTAssertEqual(lookedAt.book.hidden, [uncertainID: .later], "the not-confirmed ask keeps today's Show")
  }

  private func failed(_ sendAgain: AskFailedMessage.SendAgain) -> AskSources {
    var sources = Ask.sources()
    sources.failedMessages = [
      AskFailedMessage(id: Ask.message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: sendAgain)
    ]
    return sources
  }

  /// A real answer still latches, Do Nothing included.
  func testARealAnswerStillLatches() {
    let live = Ask.showing(Ask.limit())
    let first = AskAnswer.perform(onLimit(.dismiss), live: live, book: CorcAskBook())
    XCTAssertEqual(first.book.answered, [limitID])
    XCTAssertEqual(AskAnswer.perform(onLimit(.handOffNow), live: live, book: first.book).outcome, .alreadyAnswered)
  }

  /// Later and Dismiss change the bubble only, so they work on any live ask, also one whose ✗ is the banner's own.
  func testLaterWorksOnAnyLiveAskAndNeverOnAGoneOne() {
    let later = AskAnswer.perform(.bubble(dueID, .later), live: due(), book: CorcAskBook())
    XCTAssertEqual(later.outcome, .hidden)
    XCTAssertEqual(later.book.hidden, [dueID: .later])
    XCTAssertEqual(AskAnswer.perform(.bubble(dueID, .later), live: Ask.sources([Ask.pane()]), book: CorcAskBook()).outcome, .changed)
  }

  /// The real handlers are async (`RotationService.perform` → command → coordinator): the banner stays until its
  /// next publish. A fake whose state changes only after three ticks still shows the ask meanwhile.
  func testTheLatchRefusesASecondAnswerUntilTheStateCatchesUp() throws {
    let fake = SlowRotation(ticksToCatchUp: 3)
    var book = CorcAskBook().updated(with: fake.sources)
    let first = AskAnswer.perform(.bubble(dueID, rotateNow), live: fake.sources, book: book)
    XCTAssertEqual(first.outcome, .run(rotateNow))
    fake.answer()
    book = first.book
    for tick in 1...3 {
      book = book.updated(with: fake.sources)
      XCTAssertNotNil(CorcAskFeed.asks(from: fake.sources).first { $0.id == dueID }, "tick \(tick): still showing")
      XCTAssertEqual(AskAnswer.perform(.bubble(dueID, rotateNow), live: fake.sources, book: book).outcome, .alreadyAnswered)
      XCTAssertEqual(
        AskAnswer.perform(.bubble(dueID, Ask.onBanner(.notNow)), live: fake.sources, book: book).outcome, .alreadyAnswered,
        "tick \(tick): no other answer either")
      XCTAssertEqual(
        AskAnswer.perform(
          .banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .notNow), live: fake.sources, book: book
        ).outcome, .alreadyAnswered, "tick \(tick): the banner path shares the latch")
      XCTAssertEqual(book.visible(CorcAskFeed.asks(from: fake.sources)), [], "tick \(tick): the bubble hides it")
      fake.tick()
    }
    book = book.updated(with: fake.sources)
    XCTAssertEqual(book.answered, [], "the state caught up: the latch drops")
  }

  /// A banner answer latches too, so a second `FailoverConfirm` never opens from either surface.
  func testABannerAnswerLatchesTheBubbleToo() {
    let live = Ask.showing(Ask.nearLimit())
    let id = CorcAskID.banner(pane: Ask.api, source: .limit, occurrence: 1)
    let handOff = Ask.onBanner(.handOffNow, source: .limit)
    let banner = AskAnswer.perform(.banner(pane: Ask.api, source: .limit, occurrence: 1, action: .handOffNow), live: live, book: CorcAskBook())
    XCTAssertEqual(banner.outcome, .run(handOff))
    XCTAssertEqual(AskAnswer.perform(.bubble(id, handOff), live: live, book: banner.book).outcome, .alreadyAnswered)
    XCTAssertEqual(
      AskAnswer.perform(.banner(pane: Ask.api, source: .limit, occurrence: 1, action: .handOffNow), live: live, book: banner.book)
        .outcome, .alreadyAnswered)
  }

  /// The confirm was cancelled: the handler ran nothing, so the ask can be answered again.
  func testAReleasedAskCanBeAnsweredAgain() {
    let live = Ask.showing(Ask.nearLimit())
    let id = CorcAskID.banner(pane: Ask.api, source: .limit, occurrence: 1)
    let handOff = Ask.onBanner(.handOffNow, source: .limit)
    let first = AskAnswer.perform(.bubble(id, handOff), live: live, book: CorcAskBook())
    XCTAssertEqual(AskAnswer.perform(.bubble(id, handOff), live: live, book: first.book.released(id)).outcome, .run(handOff))
  }

  /// Show Handoff opens a sheet beside the banner: Start Fresh Session must still answer the ask.
  func testShowHandoffAnswersNothingAndRunsWhileTheAskIsLatched() throws {
    let live = Ask.showing(Ask.rotation(Ask.pending(.contextFull, isContextFull: true), hasHandoff: true))
    let show = AskAnswer.perform(.bubble(dueID, Ask.onBanner(.showHandoff)), live: live, book: CorcAskBook())
    XCTAssertEqual(show.outcome, .run(Ask.onBanner(.showHandoff)))
    XCTAssertEqual(show.book.answered, [])
    let fresh = AskAnswer.perform(.bubble(dueID, Ask.onBanner(.startFreshSession)), live: live, book: show.book)
    XCTAssertEqual(fresh.outcome, .run(Ask.onBanner(.startFreshSession)))
    let again = AskAnswer.perform(
      .banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .showHandoff), live: live, book: fresh.book)
    XCTAssertEqual(again.outcome, .run(Ask.onBanner(.showHandoff)))
  }

  /// A status banner's Cancel gets the same checks on the banner path (today Cancel has none, §3.1 A3). It is a
  /// coordinator command, so it is never latched (review-u2 R2-MUST-1): a second Cancel reaches the coordinator too.
  func testAStatusBannersCancelIsCheckedAndNeverLatched() throws {
    let writing = Ask.showing(Ask.rotation(RotationStatus(phase: .requestingHandoff, reason: .context)))
    let cancel = AskClick.banner(pane: Ask.api, source: .rotation, occurrence: 1, action: .cancelRotation)
    let first = AskAnswer.perform(cancel, live: writing, book: CorcAskBook().updated(with: writing))
    XCTAssertEqual(first.outcome, .run(Ask.onBanner(.cancelRotation)))
    let book = first.book.updated(with: writing)
    XCTAssertEqual(AskAnswer.perform(cancel, live: writing, book: book).outcome, .run(Ask.onBanner(.cancelRotation)))
    let gone = AskClick.banner(pane: Ask.api, source: .rotation, occurrence: 2, action: .cancelRotation)
    XCTAssertEqual(AskAnswer.perform(gone, live: writing, book: book).outcome, .changed, "still checked")
  }

  func testABubbleButtonTheAskDoesNotOfferRunsNothing() {
    XCTAssertEqual(
      AskAnswer.perform(.bubble(dueID, Ask.onBanner(.rotateAnyway)), live: due(), book: CorcAskBook()).outcome, .changed)
  }
}

/// A rotation whose banner keeps showing for a few ticks after Rotate Now, as the real coordinator's does until its
/// next publish; then the run starts and the banner says so.
private final class SlowRotation {
  private var board = Ask.board([Ask.rotation(Ask.pending(.context))!])
  private var ticksLeft: Int?
  private let ticksToCatchUp: Int

  init(ticksToCatchUp: Int) {
    self.ticksToCatchUp = ticksToCatchUp
  }

  var sources: AskSources { Ask.sources([Ask.pane(board: board)]) }

  func answer() { ticksLeft = ticksToCatchUp }

  func tick() {
    guard let left = ticksLeft else { return }
    ticksLeft = left - 1
    guard left - 1 == 0 else { return }
    board.publish(Ask.rotation(RotationStatus(phase: .requestingHandoff, reason: .context))!, pane: Ask.api)
  }
}
