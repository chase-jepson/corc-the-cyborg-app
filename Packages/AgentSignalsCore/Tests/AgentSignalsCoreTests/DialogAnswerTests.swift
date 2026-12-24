import Foundation
import XCTest
@testable import AgentSignalsCore

/// review-f3 round 3 N1 (CT-76, never lose a draft): Chase answers the agent's permission prompt, then
/// types while the tool runs. The input machine leaves `.dialog` only at the next hook line, so those
/// keys must still count as prompt input (A9), and the draft they leave must be visible to a rotation
/// about to retire the pane.
final class DialogAnswerTests: XCTestCase {
  /// A Claude turn that shows a permission prompt at 1 s.
  private func machineAtADialog() -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying(signal(promptIn, at: 0))
      .applying(signal(.permissionRequested(tool: "Bash"), at: 1))
  }

  /// ⟲ The Enter that answers the dialog is no prompt input; a key after it is, though no hook line
  /// has ended the dialog yet.
  func testAKeyAfterTheDialogAnswerIsPromptInput() {
    var machine = machineAtADialog()
    machine = machine.recordingUserInput(at: Clock.at(2), isSubmitKey: true)
    XCTAssertNil(machine.lastPromptInputAt, "the answer itself is not typing (review-f3 M4)")

    machine = machine.recordingUserInput(at: Clock.at(3), isSubmitKey: false)

    XCTAssertEqual(machine.lastPromptInputAt, Clock.at(3), "a draft typed while the approved tool runs is typing")
  }

  /// Keys that pick an answer (arrows, a digit) before the answering Enter stay the dialog's.
  func testKeysBeforeTheAnswerStayTheDialogs() {
    var machine = machineAtADialog()
    machine = machine.recordingUserInput(at: Clock.at(2), isSubmitKey: false)
    machine = machine.recordingUserInput(at: Clock.at(3), isSubmitKey: true)

    XCTAssertNil(machine.lastPromptInputAt)
  }

  /// ⟲ A new dialog in the same turn needs its own answer: its keys are its own again.
  func testANewDialogNeedsItsOwnAnswer() {
    var machine = machineAtADialog()
    machine = machine.recordingUserInput(at: Clock.at(2), isSubmitKey: true)
    machine = machine.applying(signal(.toolFinished(name: "Bash"), at: 3))
    machine = machine.applying(signal(.permissionRequested(tool: "Edit"), at: 4))

    machine = machine.recordingUserInput(at: Clock.at(5), isSubmitKey: false)

    XCTAssertNil(machine.lastPromptInputAt, "the second dialog's key is its own")
  }

  /// ⟲ An Enter after the answer, while the tool still runs, queues a prompt: it is a mid-turn Enter, so a
  /// submission right after the next turn end sends the draft — the turn ends 3.5 s after the Enter, past
  /// an idle-prompt Enter's 2 s (review-f3a S4: with the turn ending 1 s after, either kind matched).
  func testAnEnterAfterTheAnswerQueuesTheDraft() {
    var machine = machineAtADialog()
    machine = machine.recordingUserInput(at: Clock.at(2), isSubmitKey: true)
    machine = machine.recordingUserInput(at: Clock.at(3), isSubmitKey: false)
    machine = machine.recordingUserInput(at: Clock.at(4), isSubmitKey: true)
    machine = machine.applying(signal(cleanStop, at: 7.5))
    machine = machine.applying(signal(promptIn, at: 8))

    XCTAssertFalse(machine.hasUnsentDraft, "the queued prompt sent the draft")
    XCTAssertEqual(machine.lastSubmission?.userEnterAt, Clock.at(4))
  }

  // MARK: The draft a retire would lose

  /// ⟲ `hasUnsentDraft` is the draft tracker's answer: text typed and not sent, in any phase.
  func testAKeyNotSentIsAnUnsentDraftInEveryPhase() {
    var machine = machineAtADialog()
    XCTAssertFalse(machine.hasUnsentDraft)
    machine = machine.recordingUserInput(at: Clock.at(2), isSubmitKey: true)
    XCTAssertFalse(machine.hasUnsentDraft, "an Enter that answered the dialog sends no draft")
    machine = machine.recordingUserInput(at: Clock.at(3), isSubmitKey: false)
    XCTAssertTrue(machine.hasUnsentDraft, "during the tool run")

    machine = machine.applying(signal(cleanStop, at: 4))

    XCTAssertTrue(machine.hasUnsentDraft, "at the prompt")
    XCTAssertEqual(machine.state, .userDrafting(since: Clock.at(3)))
  }

  func testASentPromptLeavesNoDraft() {
    var machine = AgentInputStateMachine(subscription: testAccount, generation: 1).applying(signal(cleanStop, at: 0))
    machine = machine.recordingUserInput(at: Clock.at(1), isSubmitKey: false)
    machine = machine.recordingUserInput(at: Clock.at(2), isSubmitKey: true)
    machine = machine.applying(signal(promptIn, at: 2.5))

    XCTAssertFalse(machine.hasUnsentDraft)
  }

  /// An exited CLI took its prompt with it: nothing is left to lose.
  func testAnExitedSessionHasNoDraftToLose() {
    var machine = AgentInputStateMachine(subscription: testAccount, generation: 1).applying(signal(cleanStop, at: 0))
    machine = machine.recordingUserInput(at: Clock.at(1), isSubmitKey: false)
    machine = machine.applying(signal(.sessionEnded(reason: nil), at: 2))

    XCTAssertFalse(machine.hasUnsentDraft)
  }
}
