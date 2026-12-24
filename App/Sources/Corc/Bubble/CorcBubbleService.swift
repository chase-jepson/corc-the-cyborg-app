import CommandOSShell
import CorcAsksCore
import Observation
import SwiftUI

/// The bubble beside the avatar (plan §4.4; step 6 U2 #1): the asks Corc shows, and U3's question field and answer
/// view while the question part is open (`CorcBubbleView`). With no ask and the question part closed it draws nothing,
/// so U1's panel measures zero and shows Corc alone. A click on Corc opens or closes the question part; the panel is
/// told after every change that can change the bubble's size.
@MainActor
final class CorcBubbleService: CorcBubbleProviding {
  /// The asks the bubble shows (U2's own service: the snapshot, the book, the buttons' routes, the bubble's model).
  private let asks: CorcAsksService
  /// U3's question field and answer view, which the bubble embeds.
  private let questions: any CorcQuestionAnswering
  /// The question part's state when the panel was last told (`followQuestionPart`).
  private var toldState = CorcQuestionPartState.idle

  init(asks: CorcAsksService, questions: any CorcQuestionAnswering) {
    self.asks = asks
    self.questions = questions
  }

  func bubbleView() -> AnyView {
    AnyView(CorcBubbleView(bubble: self, asks: asks, questions: questions))
  }

  /// A click on Corc (not on the bubble): opens the question part, or closes it when nothing is typed or waiting. The
  /// panel then puts the cursor in the field while the part is open (`isQuestionOpen`).
  func avatarClicked() {
    questionPart(.avatarClicked)
  }

  var isQuestionOpen: Bool { asks.bubble.isQuestionOpen }

  /// The panel embeds the bubble: it hears each change that can change the bubble's size. An answer shown or cleared,
  /// or a question sent, is told too, a turn later, outside any view body.
  func observeContentChanges(_ onChange: @escaping @MainActor () -> Void) {
    asks.onContentChange = onChange
    followQuestionPart()
  }

  /// Escape in the question part, or the panel resigning key (`CorcBubbleView`).
  func questionPart(_ event: CorcQuestionPartEvent) {
    if asks.questionPart(event, state: questionPartState) { questions.cancel() }
  }

  /// What U3's question part holds (`CorcQuestionPartReading`, which U3's service conforms to). A service that can't
  /// say counts as typing, so nothing but Escape closes the part.
  private var questionPartState: CorcQuestionPartState {
    guard let reader = questions as? any CorcQuestionPartReading else {
      return CorcQuestionPartState(isTypingOrWaiting: true, isShowingAnswer: true)
    }
    return CorcQuestionPartState(isTypingOrWaiting: reader.isTypingOrWaiting, isShowingAnswer: reader.isShowingAnswer)
  }

  /// Tells the panel when the part's state changes (an answer shown or cleared, a question sent), then follows again.
  private func followQuestionPart() {
    guard let reader = questions as? any CorcQuestionPartReading else { return }
    let state = withObservationTracking {
      CorcQuestionPartState(isTypingOrWaiting: reader.isTypingOrWaiting, isShowingAnswer: reader.isShowingAnswer)
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if questionPartState != toldState { asks.contentGeometryChanged() }
        followQuestionPart()
      }
    }
    toldState = state
  }
}
