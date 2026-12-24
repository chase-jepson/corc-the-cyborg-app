import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Step 6 U2 #6 and the binding note: one snapshot per fold. The new asks are counted with `unseen` BEFORE the book
/// is updated, so a sound and a cue play once per new ask — once per snapshot, never per ask, never for an ask shown
/// before.
final class AskFoldTests: XCTestCase {
  private func fold(
    _ sources: AskSources, book: CorcAskBook = CorcAskBook(), rotations: Set<CorcAskID> = [], showsAsks: Bool = true
  ) -> CorcAskFoldResult {
    CorcAskFold.fold(sources, book: book, cuedRotations: rotations, showsAsks: showsAsks)
  }

  private var waitingWeb: AskSources { Ask.sources([Ask.pane(Ask.web, "web", waiting: true)]) }

  /// ⟲ A new ask counts once and cues `newAsk`; the same snapshot folded again counts nothing.
  func testANewAskCountsOnceThenNeverAgain() throws {
    let first = fold(waitingWeb)
    XCTAssertEqual(first.newCount, 1)
    XCTAssertEqual(first.cue, .newAsk)
    XCTAssertEqual(first.visible.map(\.id), [.waiting(pane: Ask.web)])
    let second = fold(waitingWeb, book: first.book)
    XCTAssertEqual(second.newCount, 0)
    XCTAssertEqual(second.cue, nil)
    XCTAssertEqual(second.visible, first.visible)
  }

  /// ⟲ Several new asks in one snapshot: ONE cue, and the count goes to the one sound call (one chirp).
  func testSeveralNewAsksGiveOneCue() throws {
    var sources = Ask.sources([Ask.pane(Ask.web, "web", waiting: true), Ask.pane(Ask.api, "api", waiting: true)])
    sources.isNotificationsOffNoticeVisible = true
    let result = fold(sources)
    XCTAssertEqual(result.newCount, 3)
    XCTAssertEqual(result.cue, .newAsk)
  }

  /// A usage limit, the breaker or a changed contract cues `paneHeld`, never also `newAsk` in the same snapshot.
  func testAHeldPaneCuesPaneHeldOnly() throws {
    var board = Ask.board([Ask.limit()])
    board.publish(Ask.breaker, pane: Ask.api)
    let sources = Ask.sources([Ask.pane(board: board), Ask.pane(Ask.web, "web", waiting: true)])
    let result = fold(sources)
    XCTAssertEqual(result.newCount, 3)
    XCTAssertEqual(result.cue, .paneHeld)
  }

  /// An ask answered or put off before its first fold (a click can come first) never cues.
  func testAnAskAnsweredBeforeItsFirstFoldNeverCues() throws {
    let sources = waitingWeb
    let ask = try XCTUnwrap(Ask.only(sources))
    let later = AskAnswer.perform(.bubble(ask.id, .later), live: sources, book: CorcAskBook()).book
    let result = fold(sources, book: later)
    XCTAssertEqual(result.newCount, 0)
    XCTAssertEqual(result.cue, nil)
    XCTAssertEqual(result.visible, [])
  }

  /// ⟲ Show asks in Corc's bubble off: nothing shows and nothing cues, but the book still folds — the asks are seen,
  /// so turning the setting on later does not cue them.
  func testAsksOffShowsNothingButTheBookFolds() throws {
    let off = fold(waitingWeb, showsAsks: false)
    XCTAssertEqual(off.visible, [])
    XCTAssertEqual(off.newCount, 0)
    XCTAssertEqual(off.cue, nil)
    XCTAssertEqual(off.asks.map(\.id), [.waiting(pane: Ask.web)], "the sweep still reads every ask")
    XCTAssertNotNil(off.book.firstSeen[.waiting(pane: Ask.web)])
    let on = fold(waitingWeb, book: off.book)
    XCTAssertEqual(on.cue, nil)
    XCTAssertEqual(on.visible.map(\.id), [.waiting(pane: Ask.web)])
  }

  /// ⟲ A finished rotation ("Rotated", a status, never an ask) cues `rotationFinished` once per showing.
  func testAFinishedRotationCuesOncePerShowing() throws {
    let rotated = try XCTUnwrap(Ask.rotation(RotationStatus(phase: .rotated, reason: .context)))
    let sources = Ask.showing(rotated)
    let first = fold(sources)
    XCTAssertEqual(first.cue, .rotationFinished)
    XCTAssertEqual(first.asks, [], "no ask")
    XCTAssertEqual(fold(sources, book: first.book, rotations: first.cuedRotations).cue, nil)
    let gone = fold(Ask.sources([Ask.pane()]), book: first.book, rotations: first.cuedRotations)
    XCTAssertEqual(gone.cuedRotations, [])
    var board = Ask.board([rotated])
    board.clear(.rotation, pane: Ask.api)
    board.publish(rotated, pane: Ask.api)
    let again = fold(Ask.sources([Ask.pane(board: board)]), book: gone.book, rotations: gone.cuedRotations)
    XCTAssertEqual(again.cue, .rotationFinished, "the next rotation hops again")
  }

  /// The next expiry still ahead, so an expiring ask clears on time.
  func testNextExpiryIsTheEarliestStillAhead() throws {
    let rotated = try XCTUnwrap(Ask.rotation(RotationStatus(phase: .rotated, reason: .context)))
    let expiry = try XCTUnwrap(rotated.expiresAt)
    XCTAssertEqual(Ask.showing(rotated).nextExpiry, expiry)
    XCTAssertNil(Ask.showing(Ask.limit()).nextExpiry)
    XCTAssertNil(Ask.sources([Ask.pane(board: Ask.board([rotated]))], at: expiry).nextExpiry, "past: nothing to wait for")
  }

  /// ⟲ VoiceOver: an ask already waiting at launch is announced on the first fold, once; a later new ask is announced
  /// with its own words; nothing with Show asks off.
  func testANewAskIsAnnouncedOnceIncludingOneWaitingAtLaunch() {
    let launch = fold(waitingWeb)
    XCTAssertEqual(launch.announcement, "New ask: Pane \"web\" is waiting for you. Show it?")
    XCTAssertNil(fold(waitingWeb, book: launch.book).announcement, "once")
    var more = waitingWeb
    more.isNotificationsOffNoticeVisible = true
    XCTAssertEqual(
      fold(more, book: launch.book).announcement, "New ask: macOS notifications are off for Corc the Cyborg. Open Settings?")
    XCTAssertNil(fold(waitingWeb, showsAsks: false).announcement)
  }

  /// ⟲ Strictly ONE cue per snapshot (review-u2 LOW-5): a held pane over a new ask over a finished rotation.
  func testOneCuePerSnapshotInItsOrder() throws {
    let rotated = try XCTUnwrap(Ask.rotation(RotationStatus(phase: .rotated, reason: .context)))
    let web = Ask.pane(Ask.web, "web", waiting: true)
    XCTAssertEqual(fold(Ask.sources([Ask.pane(board: Ask.board([rotated])), web])).cue, .newAsk)
    var board = Ask.board([rotated])
    board.publish(Ask.limit(), pane: Ask.api)
    XCTAssertEqual(fold(Ask.sources([Ask.pane(board: board), web])).cue, .paneHeld)
  }
}
