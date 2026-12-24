import CorcAsksCore

/// U3's read of the asks that wait (`CorcLiveState.counts.openAsks`, CorcAnswerCore README field map). Fixed
/// by I0b so U3 never edits U2's files: U2's `CorcAsksService` conforms, U3's `CorcAnswersService` holds it.
/// An App-side protocol, not a shell seam, because it names `CorcAsksCore`'s `CorcAskKind`.
@MainActor
protocol CorcOpenAsksReading: AnyObject {
  /// The kind of every ask the bubble shows right now (after the book's Later, Dismiss and answered), one entry
  /// per ask, in the bubble's order. Empty when there is no snapshot yet.
  func openAskKinds() -> [CorcAskKind]
}
