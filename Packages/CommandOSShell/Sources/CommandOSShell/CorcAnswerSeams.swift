import SwiftUI

/// Corc's integration seams, part 3: typed questions (step 6 I0, plan §4.5). Protocols only (see
/// `CorcPanelSeams.swift`). `CorcAnswerCore`'s types never cross a seam.

/// U3 fills this (`App/Sources/Corc/Answers/`): the text field and the answer view U2's bubble embeds, and the
/// one door to a model call (`CorcAnswerService`, made lazily on the first question, never at launch).
@MainActor
public protocol CorcQuestionAnswering: AnyObject {
  /// The question field and the answer view.
  func questionView() -> AnyView
  /// The bubble closed: stop the call in flight, if any.
  func cancel()
  /// At quit: SIGTERM, a 1 s grace, then the SIGKILL sweep; returns once the CLI is gone. A child outlives
  /// the app unless the app ends it (CorcAnswerCore README, contract step 5). `CorcServices.beginQuit(then:)`
  /// awaits it with a time limit, off the main thread's blocking path.
  func cancelAndWait() async
}
