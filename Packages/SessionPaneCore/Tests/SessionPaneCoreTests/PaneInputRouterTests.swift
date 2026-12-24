import Foundation
import XCTest

@testable import SessionPaneCore

/// The input lock (I7) and replay at adopt (delta #10, I28) as `PaneTerminalCoordinator` applies them.
/// `SwiftTermContract` runs the same router under a real SwiftTerm view.
final class PaneInputRouterTests: XCTestCase {
  private let cursorReport = Data("\u{1B}[3;1R".utf8)

  /// ⟲ A locked pane drops the user's keys, pastes, Enters and mouse; a focus report and a query
  /// answer still reach the CLI; unlocking lets input through again.
  func testALockedPaneDropsOnlyTheUsersInput() {
    var router = PaneInputRouter()
    router.setLocked(true)
    XCTAssertEqual(router.route(Data("a".utf8)), .dropLocked(.textKey))
    XCTAssertEqual(router.route(Data("\u{1B}[D".utf8)), .dropLocked(.key))
    XCTAssertEqual(router.route(Data("\r".utf8)), .dropLocked(.enter))
    XCTAssertEqual(router.route(Data("\u{1B}[200~".utf8)), .dropLocked(.pasteEdge))
    XCTAssertEqual(router.route(Data("text".utf8)), .dropLocked(.paste))
    XCTAssertEqual(router.route(Data("\u{1B}[201~".utf8)), .dropLocked(.pasteEdge))
    XCTAssertEqual(router.route(Data("\u{1B}[<0;3;4M".utf8)), .dropLocked(.mouse))
    XCTAssertEqual(router.route(Data("\u{1B}[I".utf8)), .forward(.focus))
    XCTAssertEqual(router.route(cursorReport), .forward(.terminalReply))
    router.setLocked(false)
    XCTAssertEqual(router.route(Data("a".utf8)), .forward(.textKey))
  }

  /// ⟲ (review-i1b B6) SwiftTerm answers a query from inside `feed`, so a write made while a frame is fed is
  /// the terminal's answer: never paste text — even right after a paste's bare start, before its text —
  /// and a locked pane forwards it. The paste's own text may still come after.
  func testAnAnswerMadeWhileAFrameIsFedIsNeverPasteText() {
    var router = PaneInputRouter()
    router.setLocked(true)
    XCTAssertEqual(router.route(Data("\u{1B}[200~".utf8)), .dropLocked(.pasteEdge))
    router.willFeed(isAnswered: false)
    XCTAssertEqual(router.route(cursorReport), .forward(.terminalReply))
    router.didFeed()
    XCTAssertTrue(router.isInPaste)
    XCTAssertEqual(router.route(Data("text".utf8)), .dropLocked(.paste))
    XCTAssertEqual(router.route(Data("\u{1B}[201~".utf8)), .dropLocked(.pasteEdge))
    XCTAssertFalse(router.isInPaste)
  }

  /// ⟲ While the view is fed a frame whose queries were answered when the pane was staged, nothing it
  /// sends reaches the PTY; a live frame's query gets the view's answer.
  func testNoQueryAnswerReachesThePTYDuringTheReplay() {
    var router = PaneInputRouter()
    var forwarded = 0
    for isAnswered in [true, true, true, false, false] {
      router.willFeed(isAnswered: isAnswered)
      if router.route(cursorReport).isForwarded { forwarded += 1 }
      router.didFeed()
    }
    XCTAssertEqual(forwarded, 2, "the two live frames are answered; the three replayed ones were answered already")
  }

  /// Between feeds — the user's own keys — nothing is dropped, even during a replay.
  func testInputBetweenReplayedFramesIsForwarded() {
    var router = PaneInputRouter()
    router.willFeed(isAnswered: true)
    XCTAssertEqual(router.route(cursorReport), .dropReplayAnswer)
    router.didFeed()
    XCTAssertEqual(router.route(Data("a".utf8)), .forward(.textKey))
  }

  func testALiveFrameIsAnswered() {
    var router = PaneInputRouter()
    router.willFeed(isAnswered: false)
    XCTAssertEqual(router.route(cursorReport), .forward(.terminalReply))
  }
}
