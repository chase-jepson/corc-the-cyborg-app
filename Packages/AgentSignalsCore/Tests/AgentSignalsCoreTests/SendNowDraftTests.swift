import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-sendnow (backlog-delta K12): a prompt the owner sends with Claude's send-now chord (Ctrl-Return, Ctrl-X Ctrl-S)
/// ends the draft with the same proof a plain Enter needs — a prompt submission must take it — and never with less.
/// Not taken, it holds to the next prompt as an unseen Enter does, whatever an empty box shows. A Codex pane, and a
/// Claude dialog waiting for its answer, read it as any other key: draft input, as before this lane.
final class SendNowDraftTests: XCTestCase {
  private static let drafts: [InjectionHold] = [.userTyping, .userDraft, .unseenEnter]

  private func draftHolds(_ machine: AgentInputStateMachine, now seconds: TimeInterval, box: ClaudeBoxLook? = nil) -> [InjectionHold] {
    machine.injectionVerdict(for: .message, now: Clock.at(seconds), context: openContext(claudeBox: box)).holds
      .filter { Self.drafts.contains($0) }
  }

  private func typed(_ machine: AgentInputStateMachine, at seconds: TimeInterval) -> AgentInputStateMachine {
    machine.recordingUserInput(at: Clock.at(seconds), isSubmitKey: false, isTextEdit: true)
  }

  private func sendNow(_ machine: AgentInputStateMachine, at seconds: TimeInterval) -> AgentInputStateMachine {
    machine.recordingUserInput(at: Clock.at(seconds), isSubmitKey: false, isSendNow: true)
  }

  private let secondPrompt = AgentSignal.Kind.promptSubmitted(promptID: "p2", markers: [])

  // MARK: At the prompt

  /// ⟲ Text, then send-now at the prompt, then its prompt's submission 30 ms later: the draft is sent, and the
  /// submission took the send-now as its owner's Enter (MU12: the fix reverted leaves the draft held).
  func testASendNowTakenByItsSubmissionSendsTheDraft() {
    let machine = sendNow(typed(.claudeAtPrompt(), at: 6), at: 7).applying(signal(secondPrompt, at: 7.03))
    XCTAssertNil(machine.unsentInput(now: Clock.at(30)))
    XCTAssertEqual(draftHolds(machine, now: 30), [])
    XCTAssertEqual(machine.lastSubmission?.userEnterAt, Clock.at(7))
  }

  /// ⟲ A send-now no submission took (the text may still be in the box): the draft holds — first as typing, then
  /// as an unseen Enter — and a look at an empty box does not end it (MU5: a send-now that ends the draft by itself).
  func testASendNowNoSubmissionTookHolds() {
    let machine = sendNow(typed(.claudeAtPrompt(), at: 6), at: 7)
    XCTAssertEqual(machine.unsentInput(now: Clock.at(7.5)), .draft)
    XCTAssertEqual(draftHolds(machine, now: 7.5), [.userTyping])
    XCTAssertEqual(machine.unsentInput(now: Clock.at(30)), .unseenEnter)
    XCTAssertEqual(draftHolds(machine, now: 30), [.unseenEnter])
    let emptyBox = ClaudeBoxLook(box: .empty, at: Clock.at(29))
    XCTAssertEqual(machine.unsentInput(now: Clock.at(30), seen: emptyBox), .unseenEnter)
    XCTAssertEqual(draftHolds(machine, now: 30, box: emptyBox), [.unseenEnter])
    XCTAssertTrue(machine.hasUnsentDraft)
  }

  /// ⟲ (corc's A1) Send-now on an empty box with nothing queued sends nothing: the pane reads it exactly as a plain
  /// Enter on an empty box — at the prompt and during a turn, in its window and after it, with and without a look at
  /// the empty box. No worse than Enter today.
  func testASendNowOnAnEmptyBoxMatchesAPlainEnterOnOne() {
    let working = AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying([signal(.sessionStarted(.startup), at: 0), signal(promptIn, at: 1), signal(.toolStarted(name: "Bash"), at: 2)])
    let cases: [(name: String, start: AgentInputStateMachine, ends: [AgentSignal])] = [
      ("at the prompt", .claudeAtPrompt(), []), ("during a turn", working, [signal(cleanStop, at: 12)]),
    ]
    for (name, start, ends) in cases {
      let viaSendNow = sendNow(start, at: 7).applying(ends)
      let viaEnter = start.recordingUserInput(at: Clock.at(7), isSubmitKey: true).applying(ends)
      for seconds in [7.5, 8.5, 13.0, 30.0] {
        let box = ClaudeBoxLook(box: .empty, at: Clock.at(seconds - 0.1))
        XCTAssertEqual(viaSendNow.unsentInput(now: Clock.at(seconds)), viaEnter.unsentInput(now: Clock.at(seconds)), "\(name) at \(seconds)")
        XCTAssertEqual(
          viaSendNow.unsentInput(now: Clock.at(seconds), seen: box), viaEnter.unsentInput(now: Clock.at(seconds), seen: box),
          "\(name) at \(seconds), the box seen empty")
        XCTAssertEqual(draftHolds(viaSendNow, now: seconds), draftHolds(viaEnter, now: seconds), "\(name) at \(seconds)")
      }
      XCTAssertEqual(viaSendNow.unsentInput(now: Clock.at(30)), .unseenEnter, name)
    }
  }

  // MARK: During a turn

  /// ⟲ A send-now during a turn follows a mid-turn Enter (S6): it stays fresh until 2 s after the next turn end, so a
  /// submission 0.5 s after that end, 5 s after the key, takes it (MU9: read as an idle Enter it lapses 2 s after the
  /// key, and the draft holds).
  func testAMidTurnSendNowWaitsForTheTurnEnd() {
    var machine = AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying([signal(.sessionStarted(.startup), at: 0), signal(promptIn, at: 1), signal(.toolStarted(name: "Bash"), at: 2)])
    machine = sendNow(typed(machine, at: 2.5), at: 3)
    machine = machine.applying([signal(cleanStop, at: 7.5), signal(secondPrompt, at: 8)])
    XCTAssertFalse(machine.hasUnsentDraft, "the queued send-now sent the draft")
    XCTAssertEqual(machine.lastSubmission?.userEnterAt, Clock.at(3))
  }

  // MARK: Not an Enter

  /// A Claude turn that shows a permission prompt at 1 s.
  private func machineAtADialog() -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying([signal(promptIn, at: 0), signal(.permissionRequested(tool: "Bash"), at: 1)])
  }

  /// ⟲ While a dialog waits for its answer, a send-now is no answer and no Enter (Claude binds only Enter there): it
  /// leaves draft input, as any key there does, and the next Enter still answers the dialog (MU7).
  func testASendNowWhileADialogWaitsIsNoAnswer() {
    var machine = sendNow(machineAtADialog(), at: 2)
    XCTAssertTrue(machine.hasUnsentDraft, "fail safe: the send-now did not answer the dialog")
    XCTAssertNil(machine.lastPromptInputAt)
    machine = machine.recordingUserInput(at: Clock.at(3), isSubmitKey: true)
    XCTAssertNil(machine.lastPromptInputAt, "the Enter after it still answers the dialog")
  }

  /// ⟲ Once the dialog is answered, a send-now while the tool runs is a mid-turn Enter again.
  func testASendNowAfterTheDialogsAnswerIsAnEnter() {
    var machine = machineAtADialog().recordingUserInput(at: Clock.at(2), isSubmitKey: true)
    machine = sendNow(typed(machine, at: 3), at: 4)
    machine = machine.applying([signal(cleanStop, at: 7.5), signal(secondPrompt, at: 8)])
    XCTAssertFalse(machine.hasUnsentDraft)
    XCTAssertEqual(machine.lastSubmission?.userEnterAt, Clock.at(4))
  }

  /// A Codex generation-1 machine whose prompt went in at 1 s and whose turn ended at 5 s.
  private func codexAtPrompt() -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying([signal(.sessionStarted(.startup), at: 0), signal(promptIn, at: 1), signal(cleanStop, at: 5)])
  }

  /// ⟲ In a Codex pane the chord is another key (S7; Codex writes are off): a rollout user message right after it
  /// takes no Enter, and the draft holds — where a plain Enter, the control, is taken (MU6).
  func testACodexPaneReadsSendNowAsAKey() {
    let userMessage = signal(.promptRecorded(markers: []), at: 7.03)
    let viaSendNow = sendNow(typed(codexAtPrompt(), at: 6), at: 7).applying(userMessage)
    XCTAssertTrue(viaSendNow.hasUnsentDraft)
    XCTAssertEqual(viaSendNow.unsentInput(now: Clock.at(30)), .draft)
    XCTAssertNil(viaSendNow.lastSubmission?.userEnterAt)
    let viaEnter = typed(codexAtPrompt(), at: 6).recordingUserInput(at: Clock.at(7), isSubmitKey: true).applying(userMessage)
    XCTAssertNil(viaEnter.unsentInput(now: Clock.at(30)), "the control: a Codex Enter is taken")
  }

  // MARK: The tap

  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// A watched pane at its prompt after one past owner turn (`FakeTerminal`, real time).
  private func watchedPane(_ monitors: AgentPaneMonitors, _ paneID: UUID) throws -> (FakeTerminal, AgentPaneMonitor) {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let terminal = FakeTerminal(spoolPath: folder.path("signals.jsonl"))
    terminal.showPrompt()
    try terminal.pastTurn()
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
      launchedAt: Date().addingTimeInterval(-60), launchVersion: "2.1.293", expectsStatusLine: false)
    let monitor = monitors.watch(
      paneID: paneID, configuration: configuration, source: terminal, rolledSpoolPath: folder.path("signals.1.jsonl"),
      spoolCapBytes: 8 * 1024 * 1024)
    return (terminal, monitor)
  }

  /// ⟲ The tap drains the spool before a send-now, as before an Enter: a turn start not read yet is applied first,
  /// so the send-now counts as typed during that turn (MU8). A plain key, the control, drains nothing.
  func testTheTapDrainsTheSpoolBeforeASendNow() throws {
    let monitors = AgentPaneMonitors()
    let paneID = UUID()
    let (terminal, monitor) = try watchedPane(monitors, paneID)
    _ = monitor.poll()
    try terminal.hook("UserPromptSubmit", ["prompt_id": "p1", "prompt": "work"])
    monitors.recordUserInput(pane: paneID, isSubmitKey: false)
    XCTAssertNotEqual(monitor.current.signals.machine.state, .working, "the control: a key drains nothing")
    monitors.recordUserInput(pane: paneID, isSubmitKey: false, isSendNow: true)
    XCTAssertEqual(monitor.current.signals.machine.state, .working, "the send-now was recorded before the turn's start")
  }

  /// ⟲ A send-now kept before the pane's monitor exists (B5) is another key: it holds as typing, never as an Enter.
  func testASendNowBeforeTheMonitorIsKeptAsAKey() throws {
    let monitors = AgentPaneMonitors()
    let paneID = UUID()
    XCTAssertNil(monitors.recordUserInput(pane: paneID, isSubmitKey: false, isSendNow: true))
    let (_, monitor) = try watchedPane(monitors, paneID)
    let later = Date().addingTimeInterval(60)
    XCTAssertEqual(monitor.poll().signals.machine.unsentInput(now: later), .draft)
  }
}
