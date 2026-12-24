import Foundation
import OrchestrationCore
import XCTest
@testable import CorcAsksCore

/// Step 6 U2 #1: the bubble's stack — the top ask and "N more", the expanded stack, its size, and the note of the
/// last click.
final class BubbleModelTests: XCTestCase {
  /// `count` waiting asks, in the feed's order.
  private func asks(_ count: Int) -> [CorcAsk] {
    let panes = (0..<count).map { index in
      Ask.pane(UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!, "p\(index)", waiting: true)
    }
    return CorcAskFeed.asks(from: Ask.sources(panes))
  }

  /// ⟲ Collapsed: the top ask and "N more".
  func testCollapsedShowsTheTopAskAndHowManyMore() {
    let layout = CorcBubbleModel().layout(asks(3), now: Ask.t0)
    XCTAssertEqual(layout.asks.map(\.words), ["Pane \"p0\" is waiting for you. Show it?"])
    XCTAssertEqual(layout.moreCount, 2)
    XCTAssertEqual(layout.moreText, "2 more")
    XCTAssertEqual(layout.moreAccessibilityLabel, "Show 2 more")
    XCTAssertTrue(layout.canExpand)
    XCTAssertFalse(layout.canCollapse)
  }

  /// ⟲ Expanded: up to `expandedLimit` asks, the rest counted; "Show less" goes back.
  func testExpandedShowsTheStackUpToItsLimit() {
    let model = CorcBubbleModel().expanded()
    let layout = model.layout(asks(6), now: Ask.t0)
    XCTAssertEqual(layout.asks.count, CorcBubbleModel.expandedLimit)
    XCTAssertEqual(layout.moreCount, 2)
    XCTAssertFalse(layout.canExpand)
    XCTAssertTrue(layout.canCollapse)
    XCTAssertEqual(model.collapsed().layout(asks(6), now: Ask.t0).asks.count, 1)
  }

  func testOneAskHasNoStack() {
    let layout = CorcBubbleModel().expanded().layout(asks(1), now: Ask.t0)
    XCTAssertEqual(layout.asks.count, 1)
    XCTAssertEqual(layout.moreCount, 0)
    XCTAssertNil(layout.moreText)
    XCTAssertFalse(layout.canExpand || layout.canCollapse)
  }

  /// A stack down to one ask collapses, so the next new ask starts as the top ask alone.
  func testAFoldDownToOneAskCollapses() {
    XCTAssertFalse(CorcBubbleModel().expanded().folded(visibleCount: 1).isExpanded)
    XCTAssertTrue(CorcBubbleModel().expanded().folded(visibleCount: 2).isExpanded)
  }

  func testNoAsksAndNoNoteIsEmpty() {
    XCTAssertTrue(CorcBubbleModel().layout([], now: Ask.t0).isEmpty)
    XCTAssertFalse(CorcBubbleModel().noting("That ask changed.", at: Ask.t0).layout([], now: Ask.t0).isEmpty)
  }

  /// ⟲ A note shows for its lifetime, then goes; the next click's note replaces it, and nil clears it.
  func testANoteShowsForItsLifetime() {
    let model = CorcBubbleModel().noting("That ask changed.", at: Ask.t0)
    XCTAssertEqual(model.layout([], now: Ask.t0.addingTimeInterval(7)).note, "That ask changed.")
    XCTAssertNil(model.layout([], now: Ask.t0.addingTimeInterval(CorcBubbleModel.noteLifetime)).note)
    XCTAssertEqual(model.noteExpiry(after: Ask.t0), Ask.t0.addingTimeInterval(CorcBubbleModel.noteLifetime))
    XCTAssertNil(model.noteExpiry(after: Ask.t0.addingTimeInterval(9)))
    XCTAssertNil(model.noting(nil, at: Ask.t0).layout([], now: Ask.t0).note)
  }

  /// The bubble is large while an ask drawn has three or more choices (a limit), else small.
  func testTheSizeFollowsTheAsksDrawn() throws {
    let limit = try XCTUnwrap(Ask.only(Ask.showing(Ask.limit(isUsageOn: false))))
    XCTAssertEqual(limit.size, .large)
    XCTAssertEqual(CorcBubbleModel().layout([limit], now: Ask.t0).size, .large)
    XCTAssertEqual(CorcBubbleModel().layout(asks(2), now: Ask.t0).size, .small)
    XCTAssertGreaterThan(CorcAskSize.large.bubbleWidth, CorcAskSize.small.bubbleWidth)
  }

  /// The bubble's own words follow the ask rules (A1 #7): no toad touch, a verb on every control.
  func testTheBubbleWordsFollowTheVoiceGuide() {
    for words in CorcBubbleWords.allCases {
      for banned in ["pond", "hop", "calm", "croak", "ribbit"] {
        XCTAssertFalse(words.rawValue.lowercased().contains(banned), "\(words): \(banned)")
      }
    }
    XCTAssertTrue(CorcBubbleWords.moreLabel.rawValue.hasPrefix("Show "))
    XCTAssertTrue(CorcBubbleWords.less.rawValue.hasPrefix("Show "))
    XCTAssertEqual(CorcBubbleWords.newAskAnnouncement.filled(["words": "Pane \"{pane}\""]), "New ask: Pane \"{pane}\"")
  }

  /// ⟲ Every banner ask, alone in the bubble, is drawn whole: its words, every button, and the size its choices need.
  func testEveryBannerAskIsDrawnWhole() throws {
    for fixture in PaneAutomationBannerFixture.all {
      let ask = try XCTUnwrap(Ask.only(Ask.showing(fixture.banner)), fixture.name)
      let layout = CorcBubbleModel().layout([ask], now: Ask.t0)
      XCTAssertEqual(layout.asks, [ask], fixture.name)
      XCTAssertEqual(layout.size, ask.buttons.count >= 3 ? .large : .small, fixture.name)
      XCTAssertNotNil(ask.yes, fixture.name)
      XCTAssertNotNil(ask.no, fixture.name)
    }
  }

  // MARK: The question part (corc1's rulings, 2026-10-28)

  private let typing = CorcQuestionPartState(isTypingOrWaiting: true, isShowingAnswer: false)
  private let answer = CorcQuestionPartState(isTypingOrWaiting: false, isShowingAnswer: true)

  private func opened() -> CorcBubbleModel {
    CorcBubbleModel().questionPart(.avatarClicked, state: .idle).model
  }

  /// ⟲ Closed, with no ask: the bubble draws nothing (zero size, Corc alone). A click on Corc opens the question part,
  /// with no cancel, whatever it holds.
  func testAClickOnCorcOpensTheQuestionPart() {
    XCTAssertTrue(CorcBubbleModel().layout([], now: Ask.t0).isEmpty)
    for state in [CorcQuestionPartState.idle, typing, answer] {
      let open = CorcBubbleModel().questionPart(.avatarClicked, state: state)
      XCTAssertTrue(open.model.isQuestionOpen)
      XCTAssertFalse(open.cancelsQuestion)
      XCTAssertTrue(open.model.layout([], now: Ask.t0).showsQuestion)
      XCTAssertFalse(open.model.layout([], now: Ask.t0).isEmpty)
    }
  }

  /// ⟲ A second click closes the part when nothing is typed or waiting — a shown answer closes with it — and cancels
  /// once; it keeps a draft or a question in flight.
  func testASecondClickClosesUnlessTypingOrWaiting() {
    for state in [CorcQuestionPartState.idle, answer] {
      let close = opened().questionPart(.avatarClicked, state: state)
      XCTAssertFalse(close.model.isQuestionOpen, "\(state)")
      XCTAssertTrue(close.cancelsQuestion)
      XCTAssertFalse(close.model.questionPart(.avatarClicked, state: state).cancelsQuestion, "a reopen cancels nothing")
    }
    let kept = opened().questionPart(.avatarClicked, state: typing)
    XCTAssertTrue(kept.model.isQuestionOpen)
    XCTAssertFalse(kept.cancelsQuestion)
  }

  /// ⟲ A shown answer stays when the panel resigns key, and goes on Escape or a click on Corc.
  func testAShownAnswerStaysUntilEscapeOrAClickOnCorc() {
    XCTAssertTrue(opened().questionPart(.resignedKey, state: answer).model.isQuestionOpen)
    XCTAssertFalse(opened().questionPart(.resignedKey, state: answer).cancelsQuestion)
    XCTAssertFalse(opened().questionPart(.escape, state: answer).model.isQuestionOpen)
    XCTAssertFalse(opened().questionPart(.avatarClicked, state: answer).model.isQuestionOpen)
  }

  /// ⟲ Escape closes whatever the part holds, and cancels once; on a closed part it does nothing.
  func testEscapeClosesAndCancelsOnce() {
    for state in [CorcQuestionPartState.idle, typing, answer] {
      let escape = opened().questionPart(.escape, state: state)
      XCTAssertFalse(escape.model.isQuestionOpen, "\(state)")
      XCTAssertTrue(escape.cancelsQuestion)
      XCTAssertFalse(escape.model.questionPart(.escape, state: state).cancelsQuestion, "closed: nothing to cancel")
    }
  }

  /// ⟲ The panel resigning key closes the part only when nothing is typed, waiting or shown (and cancels once); a
  /// closed part stays closed.
  func testResigningKeyClosesOnlyAnIdlePart() {
    let idle = opened().questionPart(.resignedKey, state: .idle)
    XCTAssertFalse(idle.model.isQuestionOpen)
    XCTAssertTrue(idle.cancelsQuestion)
    for busy in [typing, answer] {
      XCTAssertTrue(opened().questionPart(.resignedKey, state: busy).model.isQuestionOpen, "\(busy)")
    }
    XCTAssertFalse(CorcBubbleModel().questionPart(.resignedKey, state: .idle).model.isQuestionOpen)
    XCTAssertFalse(CorcBubbleModel().questionPart(.resignedKey, state: .idle).cancelsQuestion)
  }

  // MARK: Size changes

  /// ⟲ Every change point changes what the bubble draws (the App tells the panel to measure again on each): an ask
  /// shown or gone, Later, "N more" and "Show less", a note shown or gone, the question part opened or closed. A fold
  /// of the same asks changes nothing.
  func testEveryChangePointChangesTheLayout() throws {
    let three = asks(3)
    let base = CorcBubbleModel()
    let before = base.layout(three, now: Ask.t0)
    let changes: [(String, CorcBubbleLayout)] = [
      ("an ask shown", base.layout(asks(4), now: Ask.t0)),
      ("an ask gone or put off", base.layout(Array(three.dropFirst()), now: Ask.t0)),
      ("N more", base.expanded().layout(three, now: Ask.t0)),
      ("a note", base.noting("That ask changed.", at: Ask.t0).layout(three, now: Ask.t0)),
      ("the question part", base.questionPart(.avatarClicked, state: .idle).model.layout(three, now: Ask.t0)),
    ]
    for (name, after) in changes { XCTAssertNotEqual(after, before, name) }
    XCTAssertNotEqual(base.expanded().collapsed().layout(three, now: Ask.t0), base.expanded().layout(three, now: Ask.t0), "Show less")
    let noted = base.noting("That ask changed.", at: Ask.t0)
    XCTAssertNotEqual(noted.layout(three, now: Ask.t0.addingTimeInterval(9)), noted.layout(three, now: Ask.t0), "the note goes")
    XCTAssertEqual(base.folded(visibleCount: 3).layout(three, now: Ask.t0), before, "the same fold changes nothing")
  }
}
