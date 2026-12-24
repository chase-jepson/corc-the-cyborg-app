import Foundation
import SessionRotation
import XCTest
@testable import CorcAsksCore
@testable import OrchestrationCore

/// Step 6 A1 #6 (SHOULD-2): the map keeps what was LAST posted under each id; the sweep names only the ids whose last
/// post was an ask that left the feed.
final class NoticeMapTests: XCTestCase {
  private let rotationID = "rotation-agent-1"
  private let pendingAsk = CorcAskID.banner(pane: Ask.api, source: .rotation, occurrence: 1)
  private let limitAsk = CorcAskID.banner(pane: Ask.api, source: .limit, occurrence: 1)

  func testEachPostRecordsItsKindAndAsk() {
    let map = CorcNoticeMap().posting(id: rotationID, .init(kind: .rotationPending, ask: pendingAsk))
    XCTAssertEqual(map.posts, [rotationID: .init(kind: .rotationPending, ask: pendingAsk)])
  }

  func testTheSweepNamesOnlyTheIDsOfAsksThatLeft() {
    let map = CorcNoticeMap()
      .posting(id: rotationID, .init(kind: .rotationPending, ask: pendingAsk))
      .posting(id: "commandos.limit.limit-hit.x.1", .init(kind: .limitHit, ask: limitAsk))
      .posting(id: "failover-1", .init(kind: .failover, ask: nil))
    let sweep = map.sweep(liveAsks: [limitAsk])
    XCTAssertEqual(sweep.remove, [rotationID])
    XCTAssertEqual(Set(sweep.map.posts.keys), ["commandos.limit.limit-hit.x.1", "failover-1"])
    XCTAssertEqual(sweep.map.sweep(liveAsks: [limitAsk]).remove, [], "a swept id is gone from the map")
  }

  /// "Rotated" reuses the pending notice's id: the id moved to the Rotated post, so the pending ask leaving never
  /// removes it.
  func testAReusedIDMovesToItsNewOwnerAndIsNeverSweptForTheOld() {
    let map = CorcNoticeMap()
      .posting(id: rotationID, .init(kind: .rotationPending, ask: pendingAsk))
      .posting(id: rotationID, .init(kind: .rotated, ask: nil))
    XCTAssertEqual(map.posts[rotationID], .init(kind: .rotated, ask: nil))
    XCTAssertEqual(map.sweep(liveAsks: []).remove, [])
  }

  func testAReusedIDOfANewAskIsSweptOnlyWhenTheNewAskLeaves() {
    let next = CorcAskID.banner(pane: Ask.api, source: .rotation, occurrence: 2)
    let map = CorcNoticeMap()
      .posting(id: rotationID, .init(kind: .rotationPending, ask: pendingAsk))
      .posting(id: rotationID, .init(kind: .rotationPending, ask: next))
    XCTAssertEqual(map.sweep(liveAsks: [next]).remove, [], "the old ask left; the id is the new one's")
    XCTAssertEqual(map.sweep(liveAsks: []).remove, [rotationID])
  }

  /// The sweep reads the feed: an ask put off with Later is still in it, so its notification stays.
  func testAnAskPutOffInTheBubbleKeepsItsNotification() {
    let live = Ask.showing(Ask.rotation(Ask.pending(.context)))
    let book = AskAnswer.perform(.bubble(pendingAsk, .later), live: live, book: CorcAskBook()).book
    XCTAssertEqual(book.visible(CorcAskFeed.asks(from: live)), [])
    let map = CorcNoticeMap().posting(id: rotationID, .init(kind: .rotationPending, ask: pendingAsk))
    XCTAssertEqual(map.sweep(liveAsks: Set(CorcAskFeed.asks(from: live).map(\.id))).remove, [])
  }

  // MARK: A banner's notice belongs to its slot (A1 fix R2)

  private func feedIDs(_ board: PaneAutomationBoardState) -> Set<CorcAskID> {
    Set(CorcAskFeed.asks(from: Ask.sources([Ask.pane(board: board)])).map(\.id))
  }

  /// "Rotation pending" is posted once per episode and reason (`RotationPendingNotices`): due → forced is a new
  /// occurrence of the same news, with no new post.
  func testADueRotationTurningForcedKeepsItsNotice() throws {
    var board = Ask.board([try XCTUnwrap(Ask.rotation(Ask.pending(.context)))])
    let map = CorcNoticeMap().posting(id: rotationID, .init(kind: .rotationPending, ask: try XCTUnwrap(feedIDs(board).first)))
    board.publish(try XCTUnwrap(Ask.rotation(Ask.pending(.context, isForced: true))), pane: Ask.api)
    XCTAssertEqual(feedIDs(board), [.banner(pane: Ask.api, source: .rotation, occurrence: 2)])
    XCTAssertEqual(map.sweep(liveAsks: feedIDs(board)).remove, [])
  }

  func testTheNoticeGoesWhenItsSlotHoldsNoAsk() throws {
    var board = Ask.board([try XCTUnwrap(Ask.rotation(Ask.pending(.context)))])
    let map = CorcNoticeMap().posting(id: rotationID, .init(kind: .rotationPending, ask: try XCTUnwrap(feedIDs(board).first)))
    board.publish(try XCTUnwrap(Ask.rotation(RotationStatus(phase: .requestingHandoff, reason: .context))), pane: Ask.api)
    XCTAssertEqual(map.sweep(liveAsks: feedIDs(board)).remove, [rotationID], "a status banner in the slot is no ask")
    board.clear(.rotation, pane: Ask.api)
    XCTAssertEqual(map.sweep(liveAsks: feedIDs(board)).remove, [rotationID], "an empty slot")
  }

  /// The limit-hit notice is posted once per hit (`LimitWatchText.limitHitNotice`); a typed "continue" that failed
  /// is a new occurrence of that hit.
  func testALimitHitWhoseTypedContinueFailedKeepsItsNotice() throws {
    var board = Ask.board([Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true)])
    let id = "commandos.limit.limit-hit.x.1"
    let map = CorcNoticeMap().posting(id: id, .init(kind: .limitHit, ask: try XCTUnwrap(feedIDs(board).first)))
    board.publish(
      Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .typedContinueFailed(.notWritten("busy"))), pane: Ask.api)
    XCTAssertEqual(feedIDs(board), [.banner(pane: Ask.api, source: .limit, occurrence: 2)])
    XCTAssertEqual(map.sweep(liveAsks: feedIDs(board)).remove, [])
  }

  func testABannerPostIsOwnedByItsSlotHoweverItIsRecorded() {
    let bySlot = CorcNoticeMap.Post(kind: .rotationPending, owner: .slot(pane: Ask.api, source: .rotation))
    XCTAssertEqual(CorcNoticeMap.Post(kind: .rotationPending, ask: pendingAsk), bySlot)
    XCTAssertEqual(CorcNoticeMap.Post(kind: .rotationPending, owner: .ask(pendingAsk)), bySlot)
    let other = CorcNoticeMap.Post(kind: .message, ask: .failedMessage(Ask.message))
    XCTAssertEqual(other.owner, .ask(.failedMessage(Ask.message)), "any other ask keeps its identity")
  }
}
