import Foundation

/// U2's read of U3's question part (corc1's addendum 6): what the two close rules need. Fixed by the same pattern as
/// `CorcOpenAsksReading`: U3's `CorcAnswersService` conforms, U2's bubble casts the `CorcQuestionAnswering` it holds.
/// An App-side protocol, not a shell seam. Both are read only: computed values, no side effect.
@MainActor
protocol CorcQuestionPartReading: AnyObject {
  /// The field holds typed text, or a question waits (a Help search or a model call).
  var isTypingOrWaiting: Bool { get }
  /// An answer, or Corc's failure words, shows.
  var isShowingAnswer: Bool { get }
}
