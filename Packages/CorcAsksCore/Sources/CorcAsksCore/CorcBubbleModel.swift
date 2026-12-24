import Foundation

/// What Corc's bubble shows (plan §4.4; step 6 U2 #1): the asks the book shows, as a stack, and U3's question part.
/// Collapsed the stack shows the top ask and "N more"; expanded it shows up to `expandedLimit` asks, and "Show less".
/// A note (why a click ran nothing, "That ask changed.") shows above them until the next click or for `noteLifetime`.
/// The question part shows only while open (corc1's ruling, 2026-10-28): a click on Corc opens it, and it closes on
/// Escape, on a second click on Corc with nothing typed or waiting, or when the panel resigns key with nothing typed,
/// waiting or shown (`questionPart(_:state:)`). With
/// no ask, no note and the question part closed, the bubble draws nothing: zero size, Corc alone. A plain value with
/// explicit updates, like the book; the App keeps one and redraws from `layout(_:now:)`.
public struct CorcBubbleModel: Sendable, Equatable {
  /// The most asks the expanded stack shows at once: the bubble's height follows its content, so it stays short.
  /// Answering, Later or Dismiss brings the next ask up.
  public static let expandedLimit = 4
  /// How long a note stays without a click.
  public static let noteLifetime: TimeInterval = 8

  public private(set) var isExpanded = false
  public private(set) var note: CorcBubbleNote?
  /// U3's question field and answer show.
  public private(set) var isQuestionOpen = false

  public init() {}

  /// What to draw for `visible` (the book's visible asks) at `now`.
  public func layout(_ visible: [CorcAsk], now: Date) -> CorcBubbleLayout {
    let isStacked = isExpanded && visible.count > 1
    let shown = Array(visible.prefix(isStacked ? Self.expandedLimit : 1))
    return CorcBubbleLayout(
      asks: shown, moreCount: visible.count - shown.count, canExpand: !isStacked && visible.count > 1,
      canCollapse: isStacked, note: shownNote(at: now)?.text, showsQuestion: isQuestionOpen)
  }

  /// The model after a question-part event, and whether the question in flight must stop (`CorcQuestionAnswering
  /// .cancel`): once, on the close itself (corc1's rulings, 2026-10-28).
  /// - A click on Corc opens a closed part. It closes an open one when nothing is typed or waiting; a shown answer
  ///   closes with it (so an answer never sticks once the panel resigned key, where Escape can't reach it).
  /// - Escape closes an open part, whatever it holds.
  /// - The panel resigning key closes an open part only when nothing is typed, waiting or shown: an answer stays.
  public func questionPart(_ event: CorcQuestionPartEvent, state: CorcQuestionPartState) -> CorcQuestionPartChange {
    let closes: Bool
    switch event {
    case .avatarClicked:
      guard isQuestionOpen else {
        var next = self
        next.isQuestionOpen = true
        return CorcQuestionPartChange(model: next, cancelsQuestion: false)
      }
      closes = !state.isTypingOrWaiting
    case .escape:
      closes = isQuestionOpen
    case .resignedKey:
      closes = isQuestionOpen && !state.isTypingOrWaiting && !state.isShowingAnswer
    }
    guard closes else { return CorcQuestionPartChange(model: self, cancelsQuestion: false) }
    var next = self
    next.isQuestionOpen = false
    return CorcQuestionPartChange(model: next, cancelsQuestion: true)
  }

  /// "N more": show the stack.
  public func expanded() -> CorcBubbleModel {
    var next = self
    next.isExpanded = true
    return next
  }

  /// "Show less": back to the top ask. Also when the stack empties, so the next ask starts collapsed.
  public func collapsed() -> CorcBubbleModel {
    var next = self
    next.isExpanded = false
    return next
  }

  /// A click's note replaces the last one; nil clears it (a click with nothing to say).
  public func noting(_ text: String?, at now: Date) -> CorcBubbleModel {
    var next = self
    next.note = text.map { CorcBubbleNote(text: $0, shownAt: now) }
    return next
  }

  /// When the note goes by itself: the App redraws then. nil with no note showing.
  public func noteExpiry(after now: Date) -> Date? {
    shownNote(at: now).map { $0.shownAt.addingTimeInterval(Self.noteLifetime) }
  }

  /// The model after a fold: a stack with one ask or none left collapses.
  public func folded(visibleCount: Int) -> CorcBubbleModel {
    visibleCount > 1 ? self : collapsed()
  }

  private func shownNote(at now: Date) -> CorcBubbleNote? {
    guard let note, now < note.shownAt.addingTimeInterval(Self.noteLifetime) else { return nil }
    return note
  }
}

/// A question-part event the bubble hears.
public enum CorcQuestionPartEvent: Sendable, Equatable, CaseIterable {
  /// A click on Corc himself (`CorcBubbleProviding.avatarClicked`).
  case avatarClicked
  /// Escape in the question part.
  case escape
  /// The panel stopped being the key window (Chase clicked back into a pane or another window).
  case resignedKey
}

/// What U3's question part holds when an event comes (`CorcQuestionPartReading`).
public struct CorcQuestionPartState: Sendable, Equatable {
  /// The field holds typed text, or a question waits (a Help search or a model call).
  public var isTypingOrWaiting: Bool
  /// An answer, or Corc's failure words, shows.
  public var isShowingAnswer: Bool

  public init(isTypingOrWaiting: Bool, isShowingAnswer: Bool) {
    self.isTypingOrWaiting = isTypingOrWaiting
    self.isShowingAnswer = isShowingAnswer
  }

  /// Nothing typed, waiting or shown.
  public static let idle = CorcQuestionPartState(isTypingOrWaiting: false, isShowingAnswer: false)
}

/// A question-part event's outcome.
public struct CorcQuestionPartChange: Sendable, Equatable {
  public let model: CorcBubbleModel
  /// The part closed now: stop the question in flight (once).
  public let cancelsQuestion: Bool
}

/// A line the bubble says about the last click.
public struct CorcBubbleNote: Sendable, Equatable {
  public let text: String
  public let shownAt: Date
}

/// What the bubble draws.
public struct CorcBubbleLayout: Sendable, Equatable {
  /// The asks to draw, top first, each with its own buttons.
  public let asks: [CorcAsk]
  /// How many more asks wait below them ("N more"); 0 for none.
  public let moreCount: Int
  /// "N more" shows the stack.
  public let canExpand: Bool
  /// "Show less" goes back to the top ask.
  public let canCollapse: Bool
  /// The note above the asks; nil for none.
  public let note: String?
  /// U3's question field and answer show below the asks.
  public let showsQuestion: Bool

  /// Large when an ask drawn has three or more choices (plan §4.4), else small.
  public var size: CorcAskSize { asks.contains { $0.size == .large } ? .large : .small }

  /// The asks part shows: an ask, or a note about the last click.
  public var showsAsks: Bool { !asks.isEmpty || note != nil }

  /// Nothing to draw: the bubble measures zero and Corc shows alone.
  public var isEmpty: Bool { !showsAsks && !showsQuestion }

  /// "N more", when it shows.
  public var moreText: String? {
    moreCount > 0 ? CorcBubbleWords.more.filled(["count": "\(moreCount)"]) : nil
  }

  /// VoiceOver's name for "N more": its verb (plan §4.7).
  public var moreAccessibilityLabel: String? {
    moreCount > 0 ? CorcBubbleWords.moreLabel.filled(["count": "\(moreCount)"]) : nil
  }
}

extension CorcAskSize {
  /// The bubble's width in points for this size (plan §4.4: a small bubble for ✓ and ✗, a larger one only when the
  /// answer needs more). The height follows the content.
  public var bubbleWidth: Double {
    switch self {
    case .small: 260
    case .large: 340
    }
  }
}

/// The bubble's own words around the asks (step 6 U2; provisional until Chase reviews them, voice guide "Light": plain
/// words, no toad touch). The asks' own words and labels are `CorcAskWords`.
public enum CorcBubbleWords: String, Sendable, CaseIterable {
  /// How many asks wait below the ones shown.
  case more = "{count} more"
  /// VoiceOver's name for "N more".
  case moreLabel = "Show {count} more"
  case less = "Show less"
  /// VoiceOver's name for the asks part of the bubble.
  case asksLabel = "Corc's asks"
  /// VoiceOver's announcement of a new ask: Corc's words follow.
  case newAskAnnouncement = "New ask: {words}"
  /// A bubble route that needs the workspace window while it shows a sheet (corc1's words, review-u2 SHOULD-1).
  case finishMainWindowFirst = "Finish what's open in the main window first, then try again."
  /// The pane's project never showed after a route asked for it (review-u2 LOW-7; voice guide: no contraction in an
  /// error line, R2-N2).
  case paneNotOpened = "I could not open that pane."
  /// The same, for ✓ Show on a message: the Messages list never opened (R2-N2).
  case messagesNotOpened = "I could not open the Messages list."
  /// A file conflict's project is not one the app lists (review-u2 LOW-8).
  case fileNotOpened = "I could not open that file."
  /// A second Hand Off while its confirm is up (review-u2 R2-N1).
  case answerOpenConfirmFirst = "Answer the open Hand Off question first."

  public func filled(_ values: [String: String] = [:]) -> String { CorcAskWords.fill(rawValue, values) }
}
