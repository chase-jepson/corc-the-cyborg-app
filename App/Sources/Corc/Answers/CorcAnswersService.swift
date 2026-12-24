import AppKit
import CommandOSShell
import CorcAnswerCore
import HelpCore
import SwiftUI

/// Corc's typed questions (plan §4.5): the question field and the answer view that U2's bubble embeds, and the
/// door to K1's answer core. The flow is in `CorcQuestionFlow`, the live state in `CorcAnswerInputs`, the call in
/// `CorcLiveQuestionRunner`.
@MainActor
final class CorcAnswersService: CorcQuestionAnswering {
  /// Parsed once per launch (the topics are bundled): a topic id to its title for the Help buttons.
  private static let library = try? HelpLibrary.bundled()

  private let runner: CorcLiveQuestionRunner
  private let flow: CorcQuestionFlow

  init(
    dependencies: CorcDependencies, sounds: CorcSounds, panel: any CorcAnswerPanelInputs,
    openAsks: any CorcOpenAsksReading
  ) {
    let runner = CorcLiveQuestionRunner(dependencies: dependencies, openAsks: openAsks)
    self.runner = runner
    flow = CorcQuestionFlow(
      runner: runner, cues: panel, hasTopic: { Self.library?.topic($0) != nil },
      playAnswerReady: { sounds.policy.answerReady(isEnabled: sounds.isEnabled) },
      playCallFailed: { sounds.policy.callFailed(isEnabled: sounds.isEnabled) })
  }

  func questionView() -> AnyView {
    AnyView(CorcQuestionHelpView(flow: flow, library: Self.library))
  }

  /// The bubble closed.
  func cancel() {
    flow.close()
  }

  /// At quit: the question in flight ends and its CLI is gone before this returns.
  func cancelAndWait() async {
    flow.close()
    await runner.cancelAndWait()
  }
}

/// U2's bubble reads what its close rules need (corc1's addendum 6), from the flow's draft, composition and phase
/// (`CorcQuestionFlow.Phase`: idle, waiting, or an answer or failure line shown). Read only.
extension CorcAnswersService: CorcQuestionPartReading {
  var isTypingOrWaiting: Bool { flow.isTypingOrWaiting }
  var isShowingAnswer: Bool { if case .shown = flow.phase { true } else { false } }
}

/// The view with the Help window's opener: a Help button asks `HelpNavigator` for the topic, then opens the Help
/// window with this scene's `openWindow`.
private struct CorcQuestionHelpView: View {
  let flow: CorcQuestionFlow
  let library: HelpLibrary?
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    CorcQuestionView(
      flow: flow, title: { library?.topic($0)?.title },
      openHelp: { id in
        HelpNavigator.shared.show(topicID: id)
        openWindow(id: HelpView.windowID)
        // #80: Corc floats over another app, so opening Help does not bring Corc forward; activate it.
        NSApp.activate()
      })
  }
}
