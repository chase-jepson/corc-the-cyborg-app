import SwiftUI
import XCTest

@testable import CorcAvatarHost

@MainActor
final class CorcBubbleBudgetTests: XCTestCase {
  private typealias B = CorcBubbleBudget

  /// The height the bubble's parts take at a split with `topics` Help topic buttons and `noteLines` of note.
  private func total(_ split: B.Split, asks: Bool, question: Bool, noteLines: Int = 1) -> CGFloat {
    var height = B.padding
    if asks { height += B.asksChrome(noteLines: noteLines) + split.asks }
    if asks && question { height += B.partSpacing }
    if question { height += split.question }
    return height
  }

  func testNoCapLeavesTheViewsOwnLimits() {
    let split = B.split(capHeight: nil, showsAsks: true, showsQuestion: true)
    XCTAssertTrue(split.asks.isInfinite)
    XCTAssertEqual(B.answerHeight(room: split.question, topics: 3), B.answerMaximum)
  }

  func testEveryPartFitsTheCapAcrossNoteLinesAndPartCombos() {
    for cap in stride(from: 320.0, through: 420.0, by: 10.0) {
      for noteLines in 0...2 {
        for (asks, question) in [(true, true), (true, false), (false, true)] {
          let split = B.split(capHeight: cap, showsAsks: asks, showsQuestion: question, noteLines: noteLines)
          XCTAssertLessThanOrEqual(
            total(split, asks: asks, question: question, noteLines: noteLines), cap,
            "cap \(cap) note \(noteLines) asks \(asks) question \(question)")
          if asks { XCTAssertGreaterThanOrEqual(split.asks, B.minimumAsks) }
        }
      }
    }
  }

  func testTheAnswerGetsWhatTheTopicsLeaveAndNeverLessThanItsMinimum() {
    let room: CGFloat = 200
    XCTAssertGreaterThan(B.answerHeight(room: room, topics: 0), B.answerHeight(room: room, topics: 3))
    XCTAssertEqual(B.answerHeight(room: 10, topics: 3), B.minimumAnswer)
    XCTAssertEqual(B.answerHeight(room: 1000, topics: 0), B.answerMaximum)
  }

  func testMeasuredShortQuestionReturnsUnusedRoomToAsks() {
    let idle = B.split(capHeight: 360, showsAsks: true, showsQuestion: true, noteLines: 1, questionNeed: B.fieldHeight)
    let short = B.split(capHeight: 360, showsAsks: true, showsQuestion: true, noteLines: 1, questionNeed: 100)
    let long = B.split(capHeight: 360, showsAsks: true, showsQuestion: true, noteLines: 1, questionNeed: 306)
    XCTAssertEqual(idle.question, B.fieldHeight)
    XCTAssertEqual(short.question, 100)
    XCTAssertEqual(idle.asks, short.asks + 72)
    XCTAssertGreaterThan(short.asks, B.minimumAsks)
    XCTAssertEqual(long.asks, B.minimumAsks)
    XCTAssertLessThanOrEqual(total(idle, asks: true, question: true), 360)
    XCTAssertLessThanOrEqual(total(short, asks: true, question: true), 360)
    XCTAssertLessThanOrEqual(total(long, asks: true, question: true), 360)
  }

  func testNoteLinesCountNewlinesAndFollowTheTextWidth() {
    let wide: CGFloat = 336
    XCTAssertEqual(B.noteLines(for: nil, width: wide), 0)
    XCTAssertEqual(B.noteLines(for: "", width: wide), 0)
    XCTAssertEqual(B.noteLines(for: "short", width: wide), 1)
    XCTAssertEqual(B.noteLines(for: "a\nb\nc\nd", width: wide), 4, "three newlines: four lines, not one")
    XCTAssertGreaterThanOrEqual(B.noteLines(for: String(repeating: "W", count: 40), width: 236), 2, "wide characters wrap")
    XCTAssertGreaterThanOrEqual(B.noteLines(for: String(repeating: "x", count: 120), width: 176), 5, "an unbroken run wraps at the width")
    XCTAssertGreaterThan(
      B.noteLines(for: String(repeating: "x", count: 100), width: 176), B.noteLines(for: String(repeating: "x", count: 100), width: 336))
    XCTAssertGreaterThan(B.asksChrome(noteLines: 3), B.asksChrome(noteLines: 1))
  }

  /// The question part's stand-in, built from the SAME constants the views use: a field, a tall answer inside the
  /// room the split leaves it, and `topics` topic rows.
  private struct Stand: View {
    let topics: Int
    @Environment(\.corcBubbleCap) private var cap
    var body: some View {
      let split = CorcBubbleBudget.split(capHeight: cap?.height, showsAsks: true, showsQuestion: true, noteLines: 1)
      VStack(alignment: .leading, spacing: CorcBubbleBudget.partSpacing) {
        Color.red.frame(height: min(400, split.asks) + CorcBubbleBudget.asksChrome(noteLines: 1))
        VStack(alignment: .leading, spacing: CorcBubbleBudget.questionSpacing) {
          Color.blue.frame(height: CorcBubbleBudget.fieldHeight)
          VStack(spacing: CorcBubbleBudget.answerSpacing) {
            ScrollView { Color.green.frame(height: 600) }
              .frame(maxHeight: CorcBubbleBudget.answerHeight(room: split.question, topics: topics))
              .fixedSize(horizontal: false, vertical: true)
            ForEach(0..<topics, id: \.self) { _ in Color.gray.frame(height: CorcBubbleBudget.topicRowHeight) }
          }
        }
      }
      .padding(CorcBubbleBudget.edge)
      .frame(width: 300)
    }
  }

  /// The CONTENT fits: measured on its own, with no host clamp to hide an overflow.
  func testTheContentItselfFitsTheCapWithZeroToThreeTopics() {
    for cap in [330.0, 360.0, 420.0] {
      for topics in 0...3 {
        // Below this the minimum heights alone (asks 80, answer 40) cannot fit: not a case the split can serve.
        let floor =
          B.padding + B.partSpacing + B.asksChrome(noteLines: 1) + B.minimumAsks + B.questionChrome(topics: topics) + B.minimumAnswer
        guard cap >= floor else { continue }
        let view = NSHostingView(rootView: Stand(topics: topics).environment(\.corcBubbleCap, CGSize(width: 300, height: cap)))
        view.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(view.fittingSize.height, cap, "cap \(cap), \(topics) topics")
      }
    }
  }
}
