import CoreGraphics
import SwiftUI

/// The bubble's chrome numbers, and how a height-capped bubble shares its height between the asks and the question
/// part. ONE source of truth: `CorcBubbleView`, its ask stack and `CorcQuestionView` take their padding, spacing and
/// row heights from here, and the split reads the same constants. Pure arithmetic, so `swift test` covers it.
public enum CorcBubbleBudget {
  // MARK: The chrome the views use
  /// The bubble's padding on each side.
  public static let edge: CGFloat = 12
  /// Space between the asks part and the question part.
  public static let partSpacing: CGFloat = 12
  /// Space between the items of the asks part (note, asks, footer).
  public static let asksSpacing: CGFloat = 10
  /// Space between the question field and the answer.
  public static let questionSpacing: CGFloat = 8
  /// Space between the answer's scroll area and the Help topic buttons under it.
  public static let answerSpacing: CGFloat = 6
  /// The least height of a note line, of the footer, of the question field and of a Help topic button.
  public static let noteLineHeight: CGFloat = 16
  public static let footerHeight: CGFloat = 22
  public static let fieldHeight: CGFloat = 28
  public static let topicRowHeight: CGFloat = 24
  /// The width a character of the note is planned at (a wide one is about 12 pt, a narrow one 5): on the high side
  /// so a wrapped note is not under-counted.
  public static let noteCharacterWidth: CGFloat = 8.5

  // MARK: Limits
  /// The least height worth giving the asks, and the answer. The answer's own maximum when there is room.
  public static let minimumAsks: CGFloat = 80
  public static let minimumAnswer: CGFloat = 40
  public static let answerMaximum: CGFloat = 180
  /// How many Help topic buttons the split plans for when it does not know the answer yet.
  public static let plannedTopics = 3

  public static var padding: CGFloat { edge * 2 }

  /// The lines a note takes in a bubble whose text is `width` wide (0 for no note): each paragraph (a newline starts
  /// one) takes as many lines as its characters need at `noteCharacterWidth`.
  public static func noteLines(for note: String?, width: CGFloat) -> Int {
    guard let note, !note.isEmpty else { return 0 }
    let perLine = max(Int((width / noteCharacterWidth).rounded(.down)), 1)
    return note.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { lines, paragraph in
      lines + max(1, (paragraph.count + perLine - 1) / perLine)
    }
  }

  /// The asks part's fixed height: its note lines, the footer and the gaps around them (the asks scroll in what is left).
  public static func asksChrome(noteLines: Int) -> CGFloat {
    let note = noteLines > 0 ? CGFloat(noteLines) * noteLineHeight + asksSpacing : 0
    return note + footerHeight + asksSpacing
  }

  /// The question part's height around its answer: the field, the gap, and `topics` Help topic buttons.
  public static func questionChrome(topics: Int) -> CGFloat {
    fieldHeight + questionSpacing + CGFloat(topics) * (topicRowHeight + answerSpacing)
  }

  public struct Split: Equatable, Sendable {
    /// The most height for the scrolling asks (infinite: the view's own caps apply).
    public let asks: CGFloat
    /// The most height for the whole question part (field, answer and topics); infinite for no cap.
    public let question: CGFloat
  }

  /// The split of `capHeight` (nil: no cap). The question part takes what the asks can spare, up to its measured
  /// need. Until the question has been measured, reserve for the longest answer and three Help topics.
  public static func split(
    capHeight: CGFloat?, showsAsks: Bool, showsQuestion: Bool, noteLines: Int = 0, questionNeed: CGFloat? = nil
  ) -> Split {
    guard let capHeight else { return Split(asks: .infinity, question: .infinity) }
    let spacing = showsAsks && showsQuestion ? partSpacing : 0
    let available = capHeight - padding - spacing
    let asksFixed = showsAsks ? asksChrome(noteLines: noteLines) : 0
    guard showsQuestion else { return Split(asks: max(available - asksFixed, minimumAsks), question: 0) }
    let most = min(max(questionNeed ?? .infinity, fieldHeight), questionChrome(topics: plannedTopics) + answerMaximum)
    let least = min(most, questionChrome(topics: 0) + minimumAnswer)
    let spare = available - asksFixed - (showsAsks ? minimumAsks : 0)
    let question = min(max(spare, least), most)
    return Split(asks: max(available - asksFixed - question, minimumAsks), question: question)
  }

  /// The answer's scroll area, inside a question part of `room` that holds `topics` Help topic buttons.
  public static func answerHeight(room: CGFloat, topics: Int) -> CGFloat {
    min(max(room - questionChrome(topics: topics), minimumAnswer), answerMaximum)
  }
}

private struct CorcQuestionRoomKey: EnvironmentKey {
  static let defaultValue: CGFloat = .infinity
}

extension EnvironmentValues {
  /// The most height the question part may take, set by the bubble from its room (infinite: no limit).
  public var corcQuestionRoom: CGFloat {
    get { self[CorcQuestionRoomKey.self] }
    set { self[CorcQuestionRoomKey.self] = newValue }
  }
}
