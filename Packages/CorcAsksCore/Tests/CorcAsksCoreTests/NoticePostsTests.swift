import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Step 6 U2 #5: what each `AgentNotice.post` call site records, and the sweep it leads to; and where
/// `FailoverConfirm` shows (U2 #4).
final class NoticePostsTests: XCTestCase {
  /// ⟲ A banner's notice is owned by its board slot; a notice about no ask by nothing.
  func testEachCallSiteRecordsItsOwner() throws {
    let due = try XCTUnwrap(Ask.rotation(Ask.pending(.context)))
    let failed = try XCTUnwrap(Ask.rotation(RotationStatus(phase: .rolledBack, lastRollback: .noHandoff)))
    XCTAssertEqual(CorcNoticeMap.Post.rotationPending(pane: Ask.api, banner: due).owner, .slot(pane: Ask.api, source: .rotation))
    XCTAssertEqual(CorcNoticeMap.Post.rotationFailed(pane: Ask.api, banner: failed).owner, .slot(pane: Ask.api, source: .rotation))
    XCTAssertNil(CorcNoticeMap.Post.rotationPending(pane: nil, banner: due).owner)
    XCTAssertNil(CorcNoticeMap.Post.rotated.owner)
    XCTAssertNil(CorcNoticeMap.Post.failover.owner)
    XCTAssertNil(CorcNoticeMap.Post.codexConversation.owner)
    let message = UUID()
    XCTAssertEqual(CorcNoticeMap.Post.message(message).owner, .ask(.failedMessage(message)))
    XCTAssertEqual(CorcNoticeMap.Post.message(message).kind, .message)
  }

  /// ⟲ A limit hit is owned by the slot only while its banner is an ask; a handoff under way (no button) and
  /// "continued" are about nothing, so the sweep never takes them.
  func testALimitNoticeIsOwnedOnlyWhileItsBannerAsks() {
    let hit = CorcNoticeMap.Post.limit(.limitHit, pane: Ask.api, banner: Ask.limit())
    XCTAssertEqual(hit.owner, .slot(pane: Ask.api, source: .limit))
    XCTAssertEqual(hit.kind, .limitHit)
    let handingOff = Ask.limit(.keepWorking)
    XCTAssertFalse(CorcAskFeed.isAsk(handingOff), "a handoff under way asks nothing")
    XCTAssertNil(CorcNoticeMap.Post.limit(.limitHit, pane: Ask.api, banner: handingOff).owner)
    XCTAssertNil(CorcNoticeMap.Post.limit(.limitHit, pane: Ask.api, banner: nil).owner)
    XCTAssertNil(CorcNoticeMap.Post.limit(.continued, pane: Ask.api, banner: Ask.limit()).owner)
  }

  /// `isAsk` agrees with the feed on every banner that asks, and on the status banners that do not.
  func testIsAskAgreesWithTheFeed() throws {
    for fixture in PaneAutomationBannerFixture.all {
      XCTAssertTrue(CorcAskFeed.isAsk(fixture.banner), fixture.name)
    }
    let rotated = try XCTUnwrap(Ask.rotation(RotationStatus(phase: .rotated, reason: .context)))
    for banner in [Ask.inputLock, Ask.limitContinued(), rotated] {
      XCTAssertFalse(CorcAskFeed.isAsk(banner), banner.text)
    }
  }

  /// ⟲ The sweep after the posts: a pending notice goes when its slot holds no ask; Rotated reusing the id is never
  /// swept; a failed message's notice stays while its ask is only hidden (Dismiss) and goes when it leaves.
  func testTheSweepFollowsTheFeed() throws {
    let message = UUID()
    var map = CorcNoticeMap()
      .posting(id: "rotation-a", .rotationPending(pane: Ask.api, banner: Ask.rotation(Ask.pending(.context))))
      .posting(id: "message-m", .message(message))
    var sources = Ask.showing(Ask.rotation(Ask.pending(.context)))
    sources.failedMessages = [
      AskFailedMessage(id: message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: .offered)
    ]
    let asks = Set(CorcAskFeed.asks(from: sources).map(\.id))
    XCTAssertEqual(map.sweep(liveAsks: asks).remove, [], "both asks live")
    sources.panes = [Ask.pane()]
    let afterRotation = map.sweep(liveAsks: Set(CorcAskFeed.asks(from: sources).map(\.id)))
    XCTAssertEqual(afterRotation.remove, ["rotation-a"])
    map = afterRotation.map.posting(id: "rotation-a", .rotated)
    sources.failedMessages = []
    XCTAssertEqual(map.sweep(liveAsks: []).remove, ["message-m"], "Rotated stays; the message's ask left")
  }

  /// ⟲ The confirm is a sheet on the workspace window only while it shows and holds no sheet; else app-modal —
  /// never on Corc's panel.
  func testTheConfirmTargetsTheWorkspaceWindowOrRunsAppModal() {
    typealias Window = CorcConfirmPlacement.Window
    XCTAssertEqual(
      CorcConfirmPlacement.of(workspace: Window(isVisible: true, isMiniaturized: false, hasSheet: false)), .sheetOnWorkspaceWindow)
    XCTAssertEqual(CorcConfirmPlacement.of(workspace: Window(isVisible: true, isMiniaturized: true, hasSheet: false)), .appModal)
    XCTAssertEqual(CorcConfirmPlacement.of(workspace: Window(isVisible: false, isMiniaturized: false, hasSheet: false)), .appModal)
    XCTAssertEqual(CorcConfirmPlacement.of(workspace: Window(isVisible: true, isMiniaturized: false, hasSheet: true)), .appModal)
    XCTAssertEqual(CorcConfirmPlacement.of(workspace: nil), .appModal)
  }

  /// ⟲ A pending or failed notice posted while the slot's banner is no ask (a status) is about nothing, so the sweep
  /// never takes it (review-u2 LOW-1).
  func testARotationNoticeOnANonAskBannerIsNeverSwept() throws {
    let status = try XCTUnwrap(Ask.rotation(RotationStatus(phase: .requestingHandoff, reason: .context)))
    XCTAssertFalse(CorcAskFeed.isAsk(status))
    XCTAssertNil(CorcNoticeMap.Post.rotationPending(pane: Ask.api, banner: status).owner)
    XCTAssertNil(CorcNoticeMap.Post.rotationFailed(pane: Ask.api, banner: nil).owner)
    let map = CorcNoticeMap().posting(id: "rotation-a", .rotationPending(pane: Ask.api, banner: status))
    XCTAssertEqual(map.sweep(liveAsks: []).remove, [])
  }
}
