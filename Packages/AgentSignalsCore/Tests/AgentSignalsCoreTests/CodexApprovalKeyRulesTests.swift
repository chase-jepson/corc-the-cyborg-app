import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX3 (#58): the keys and the phase of a Codex pane at an approval overlay. D1: fail closed both ways: an unknown overlay is no approval,
/// and a key with no read at or after it is draft input. D2: at a positively read overlay the keys are dialog keys: no draft, no
/// `lastPromptInputAt`. D3: a form's typed text. D7: a Claude pane changes in nothing.
final class CodexApprovalKeyRulesTests: XCTestCase {
  private typealias Machine = AgentInputStateMachine

  /// A look with a view's frames (`ViewFeed`).
  private func look(_ kind: CodexApprovalKind?, taken: UInt64 = 10, inFlight: UInt64 = 0) -> CodexOverlayLook {
    let reading: CodexOverlayLook.Reading = kind.map { .shows($0) } ?? .noOverlay
    return CodexOverlayLook(reading: reading, framesTaken: taken, framesInFlight: inFlight)
  }

  private func codex(_ kind: AgentSignal.Kind, at seconds: TimeInterval) -> AgentSignal {
    AgentSignal(generation: 1, at: Clock.at(seconds), kind: kind)
  }

  private static let turnID = "t1"

  /// A Codex pane in a turn since `start` seconds: `task_started`, and the prompt it holds.
  private func inTurn(start: TimeInterval = 1) -> Machine {
    Machine(subscription: .codexPersonal, generation: 1).applying([
      codex(.turnStarted(turnID: Self.turnID), at: start),
      codex(.promptRecorded(markers: []), at: start + 0.01),
    ])
  }

  /// A Codex pane at its prompt: that turn ended at `end`.
  private func atPrompt(end: TimeInterval = 5) -> Machine {
    inTurn().applying(codex(.turnEnded(TurnEnd(turnID: Self.turnID, replyHead: "Done.", replyLength: 5)), at: end))
  }

  private func shown(_ kind: CodexApprovalKind) -> AgentSignal.Kind { .screenDialogShown(isPermission: kind.isPermission) }

  private func key(
    _ machine: Machine, at seconds: TimeInterval, enter: Bool = false, _ look: CodexOverlayLook?
  ) -> Machine {
    machine.recordingUserInput(at: Clock.at(seconds), isSubmitKey: enter, codexLook: look)
  }

  // MARK: D2: dialog keys

  /// ⟲ At a positively read overlay every key is a dialog key: no draft, no prompt input. The owner's own input time still moves: a
  /// write waits for it as for any key.
  func testAKeyAtAPositivelyReadOverlayIsADialogKey() {
    for kind in CodexApprovalKind.allCases {
      let waiting = inTurn().applying(codex(shown(kind), at: 2))
      for enter in [false, true] {
        let keyed = key(waiting, at: 3, enter: enter, look(kind))
        XCTAssertEqual(keyed.hasUnsentDraft, kind == .form && !enter, "\(kind) \(enter): only a form's own text counts, for a retire")
        XCTAssertNil(keyed.lastPromptInputAt, "\(kind) \(enter)")
        XCTAssertEqual(keyed.lastUserInputAt, Clock.at(3), "\(kind) \(enter)")
        XCTAssertEqual(keyed.state, .awaitingPermission, "\(kind) \(enter)")
      }
    }
  }

  /// ⟲ The whole round: approve with Enter, the overlay goes, the turn ends: nothing holds the pane, and no phantom draft stops the next
  /// write. Before CX3, the Enter was typing: "Messages and rotation for that pane then wait" (CT-98).
  func testAnsweringAnOverlayLeavesNoPhantomDraft() {
    let answered = key(inTurn().applying(codex(shown(.exec), at: 2)), at: 3, enter: true, look(.exec))
      .applying(codex(.screenDialogGone, at: 3.2))
      .applying(codex(.turnEnded(TurnEnd(turnID: Self.turnID, replyHead: "Done.", replyLength: 5)), at: 5))
    XCTAssertFalse(answered.hasUnsentDraft)
    XCTAssertNil(answered.unsentInput(now: Clock.at(9)))
    XCTAssertEqual(answered.state, .atPrompt(since: Clock.at(5)))
    let verdict = answered.injectionVerdict(for: .message, now: Clock.at(9), context: openContext())
    XCTAssertEqual(verdict.holds, [])
  }

  /// ⟲ The answer proves no prompt: a dialog key is no typed key to the owner's proof. An Enter with nothing typed before it but keys at an
  /// overlay sends no prompt of the owner's on their strength; with those keys read as typing it would.
  func testADialogKeyProvesNoOwnersPrompt() throws {
    func isOwnerProven(keyLook: CodexOverlayLook?) throws -> Bool? {
      let folder = try TempFolder()
      defer { folder.remove() }
      try folder.write("signals.jsonl", "")
      let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
      func line(_ type: String, _ payload: [String: Any], at seconds: TimeInterval) throws -> String {
        let object: [String: Any] = ["timestamp": iso.format(Clock.at(seconds)), "type": type, "payload": payload]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
      }
      try folder.write("rollout.jsonl", try line("session_meta", ["id": "r1", "cwd": "/private/tmp/x", "cli_version": "0.164.0"], at: 0.5))
      var signals = AgentPaneSignals(
        .init(
          agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
          launchedAt: Clock.at(0), launchVersion: "0.164.0", expectsStatusLine: false))
      signals = signals.followingCLIFile(folder.path("rollout.jsonl"))
      signals = signals.recordingUserInput(isSubmitKey: false, codexLook: keyLook, at: Clock.at(2))
      signals = signals.recordingUserInput(isSubmitKey: true, codexLook: look(nil), at: Clock.at(4))
      try folder.append("rollout.jsonl", try line("event_msg", ["type": "task_started", "turn_id": "t1"], at: 4.05))
      try folder.append(
        "rollout.jsonl",
        try line("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "hello"]]], at: 4.1))
      let (_, events) = signals.draining(now: Clock.at(5))
      for case .prompt(let prompt) in events { return prompt.isOwnerProven }
      return nil
    }
    XCTAssertEqual(try isOwnerProven(keyLook: look(.exec)), false)
    XCTAssertEqual(try isOwnerProven(keyLook: nil), true, "a key with no look is typing, and proves the prompt")
  }

  // MARK: D1: fail closed

  /// ⟲ A2: a key with no read of its own is draft input, though the phase says a dialog shows: a key kept before the monitor, a pane
  /// with no view, the tap's look never made. Never a dialog key on the strength of an older look.
  func testAKeyWithNoScreenReadCountsAsADraft() {
    let waiting = inTurn().applying(codex(shown(.exec), at: 2))
    XCTAssertEqual(waiting.state, .awaitingPermission)
    let typed = key(waiting, at: 3, nil)
    XCTAssertTrue(typed.hasUnsentDraft)
    XCTAssertEqual(typed.lastPromptInputAt, Clock.at(3))
    let entered = key(waiting, at: 3, enter: true, nil)
    XCTAssertTrue(entered.hasUnsentDraft, "an Enter with no read is no answer")
    XCTAssertEqual(entered.lastPromptInputAt, Clock.at(3))
    // The same in the machine's own default: no look passed at all.
    let bare = waiting.recordingUserInput(at: Clock.at(3), isSubmitKey: false)
    XCTAssertTrue(bare.hasUnsentDraft)
    XCTAssertEqual(bare.lastPromptInputAt, Clock.at(3))
  }

  /// ⟲ A look that reads no overlay or can't tell makes its key draft input, whatever the phase; so does an overlay the shapes don't
  /// know, which reads as none.
  func testAKeyWhoseLookReadsNoOverlayCountsAsADraft() {
    let waiting = inTurn().applying(codex(shown(.exec), at: 2))
    for reading in [CodexOverlayLook.Reading.noOverlay, .cannotTell] {
      let typed = key(waiting, at: 3, CodexOverlayLook(reading: reading, framesTaken: 10, framesInFlight: 0))
      XCTAssertTrue(typed.hasUnsentDraft, "\(reading)")
      XCTAssertEqual(typed.lastPromptInputAt, Clock.at(3), "\(reading)")
    }
  }

  /// ⟲ A3: the key rule isn't stuck on the phase: the overlay goes, and the next key is draft input again. A stale phase with the look
  /// reading none is the same.
  func testKeysAfterTheOverlayGoesAreDraftInput() {
    let gone = key(inTurn().applying(codex(shown(.exec), at: 2)), at: 3, enter: true, look(.exec))
      .applying(codex(.screenDialogGone, at: 3.2))
    XCTAssertFalse(gone.hasUnsentDraft)
    let typed = key(gone, at: 4, look(nil, taken: 11))
    XCTAssertTrue(typed.hasUnsentDraft)
    XCTAssertEqual(typed.lastPromptInputAt, Clock.at(4))
    XCTAssertEqual(typed.state, .working)
  }

  /// ⟲ Measured on 0.164 (`g-fast-exec-*`): `y` and `Z` at once: the `y` closes the overlay, the `Z` lands in the input box, while the
  /// view still draws the overlay. A look older than the key before it is no proof: that key is draft input.
  func testAKeyRightAfterAKeyAtAnOverlayIsADraft() {
    let waiting = inTurn().applying(codex(shown(.exec), at: 2))
    let answered = key(waiting, at: 3, look(.exec, taken: 10))
    XCTAssertFalse(answered.hasUnsentDraft)
    let second = key(answered, at: 3.001, look(.exec, taken: 10))
    XCTAssertTrue(second.hasUnsentDraft)
    XCTAssertEqual(second.lastPromptInputAt, Clock.at(3.001))
  }

  /// ⟲ A frame since that key, or the settle time with no frame, makes the screen's word good again: arrows, typing in a form.
  func testANewFrameOrTheSettleLetsTheNextKeyBeADialogKey() {
    let answered = key(inTurn().applying(codex(shown(.exec), at: 2)), at: 3, look(.exec, taken: 10))
    XCTAssertFalse(key(answered, at: 3.01, look(.exec, taken: 11)).hasUnsentDraft)
    let settled = 3 + Machine.dialogKeySettleSeconds
    XCTAssertFalse(key(answered, at: settled, look(.exec, taken: 10)).hasUnsentDraft)
    XCTAssertTrue(key(answered, at: settled - 0.01, look(.exec, taken: 10)).hasUnsentDraft)
    // A reader with no view facts has only the settle.
    let none = CodexOverlayLook(reading: .shows(.exec), framesTaken: nil, framesInFlight: 0)
    let viewless = key(inTurn().applying(codex(shown(.exec), at: 2)), at: 3, none)
    XCTAssertFalse(viewless.hasUnsentDraft)
    XCTAssertTrue(key(viewless, at: 3.5, none).hasUnsentDraft)
    XCTAssertFalse(key(viewless, at: settled, none).hasUnsentDraft)
  }

  /// ⟲ Frames on their way to the view at the look: the rows are older than what Codex shows. A positive read is no proof, and the key
  /// is draft input.
  func testAKeyWithFramesInFlightCountsAsADraft() {
    let waiting = inTurn().applying(codex(shown(.exec), at: 2))
    XCTAssertTrue(key(waiting, at: 3, look(.exec, inFlight: 1)).hasUnsentDraft)
  }

  // MARK: D3: forms

  /// ⟲ A4: a form's typed text is no draft, while it shows or after it closes: it went with the form, however it closed. What Corc would
  /// type next finds an empty box.
  func testAFormsTypedTextIsNoDraftAfterItCloses() {
    var machine = inTurn().applying(codex(shown(.form), at: 2))
    for (index, character) in [3.0, 3.1, 3.2].enumerated() {
      machine = key(machine, at: character, look(.form, taken: UInt64(10 + index)))
    }
    XCTAssertNil(machine.lastPromptInputAt)
    let verdict = machine.injectionVerdict(for: .message, now: Clock.at(9), context: openContext(codexScreen: .approval(.form)))
    XCTAssertFalse(verdict.holds.contains(.userTyping), "the form's text is no draft")
    // The watch's looks: the form's gone at the first, and its text at the second (L1).
    let closed = machine.applying(codex(.screenDialogGone, at: 3.5)).applying(codex(.screenDialogGone, at: 3.75))
      .applying(codex(.turnEnded(TurnEnd(turnID: Self.turnID, replyHead: "Done.", replyLength: 5)), at: 5))
    XCTAssertFalse(closed.hasUnsentDraft)
    XCTAssertNil(closed.unsentInput(now: Clock.at(9)))
    XCTAssertEqual(closed.state, .atPrompt(since: Clock.at(5)))
    XCTAssertEqual(closed.injectionVerdict(for: .message, now: Clock.at(9), context: openContext()).holds, [])
  }

  /// ⟲ While a form holds typed text a rotation may not retire the pane on the word "nothing unsent": it would lose that text. Nor
  /// may any write go in: a paste would land in the field, and a CR would send it.
  func testAFormsTextIsKeptWhileItShows() {
    let typed = key(inTurn().applying(codex(shown(.form), at: 2)), at: 3, look(.form))
    XCTAssertEqual(typed.unsentInput(now: Clock.at(9)), .draft)
    XCTAssertTrue(typed.hasUnsentDraft)
    XCTAssertEqual(typed.turnSettle(now: Clock.at(9)), .turnRunning)
    for kind in WriteKind.allCases {
      let verdict = typed.injectionVerdict(for: kind, now: Clock.at(9), context: openContext(codexScreen: .approval(.form)))
      XCTAssertTrue(verdict.holds.contains(.elicitationDialog), "\(kind)")
    }
    // A form's Enter sends or moves on: no text typed, no draft to keep.
    let entered = key(inTurn().applying(codex(shown(.form), at: 2)), at: 3, enter: true, look(.form))
    XCTAssertNil(entered.unsentInput(now: Clock.at(9)))
    // It goes with the form, on a look that says so, with no dialog phase left: a record moved the phase on.
    let movedOn = typed.applying(codex(.toolFinished(name: nil), at: 4))
    XCTAssertEqual(movedOn.needsScreenDialogSignal(for: .noOverlay), .screenDialogGone)
    let lookedOnce = movedOn.applying(codex(.screenDialogGone, at: 5))
    XCTAssertEqual(lookedOnce.needsScreenDialogSignal(for: .noOverlay), .screenDialogGone, "the second look lets it go")
    XCTAssertNil(lookedOnce.applying(codex(.screenDialogGone, at: 5.25)).unsentInput(now: Clock.at(9)))
  }

  /// ⟲ L1: one look of no overlay isn't the form's end: a look can land mid-resize, before Codex's redraw (replayed in `cx3-mix`). Its text
  /// stands until two looks in a row found none; a look that reads the form again starts that over.
  func testOneLookOfNoOverlayKeepsAFormsText() {
    let typed = key(inTurn().applying(codex(shown(.form), at: 2)), at: 3, look(.form))
    let lookedOnce = typed.applying(codex(.screenDialogGone, at: 4))
    XCTAssertEqual(lookedOnce.unsentInput(now: Clock.at(9)), .draft)
    XCTAssertEqual(lookedOnce.state, .working, "the dialog lifts at one look; the screen check still holds")
    let back = lookedOnce.applying(codex(shown(.form), at: 4.25)).applying(codex(.screenDialogGone, at: 4.5))
    XCTAssertEqual(back.unsentInput(now: Clock.at(9)), .draft, "a look that read the form started the count over")
    XCTAssertNil(back.applying(codex(.screenDialogGone, at: 4.75)).unsentInput(now: Clock.at(9)))
  }

  /// ⟲ A draft typed before the overlay stays under it (measured: `g-under-form-after`, `g-under-exec-after`): answering doesn't clear it,
  /// and it holds the next write.
  func testADraftTypedBeforeAnOverlayStands() {
    let drafted = key(inTurn(), at: 1.5, look(nil))
    let answered = key(drafted.applying(codex(shown(.form), at: 2)), at: 3, look(.form))
      .applying(codex(.screenDialogGone, at: 3.2))
      .applying(codex(.turnEnded(TurnEnd(turnID: Self.turnID, replyHead: "Done.", replyLength: 5)), at: 5))
    XCTAssertTrue(answered.hasUnsentDraft)
    XCTAssertEqual(answered.unsentInput(now: Clock.at(9)), .draft)
    XCTAssertEqual(answered.lastPromptInputAt, Clock.at(1.5))
    XCTAssertTrue(answered.injectionVerdict(for: .message, now: Clock.at(9), context: openContext()).holds.contains(.userDraft))
  }

  // MARK: Not a Claude-style prompt

  /// ⟲ A5: Claude's rule is that one Enter answers a dialog and the keys go to the prompt again. A Codex form's Enter moves to its next
  /// field: its screen still shows the form, so the keys after it are still the form's.
  func testAKeyAfterAnEnterAtAFormStaysADialogKey() {
    let entered = key(inTurn().applying(codex(shown(.form), at: 2)), at: 3, enter: true, look(.form, taken: 10))
    let next = key(entered, at: 3.2, look(.form, taken: 11))
    XCTAssertNil(next.lastPromptInputAt)
    let verdict = next.injectionVerdict(for: .message, now: Clock.at(9), context: openContext(codexScreen: .approval(.form)))
    XCTAssertFalse(verdict.holds.contains(.userTyping), "no draft")
  }

  /// ⟲ Claude's dialog drops every Enter stamped at or after it. A Codex look comes after the keys: the owner's Enter just before the
  /// look, stamped at it or after, had a look of its own; it stays what that look said. No key is dropped by a later look.
  func testALookAtAnOverlayDropsNoKey() {
    let entered = key(inTurn(), at: 2, enter: true, look(nil))
    XCTAssertTrue(entered.hasUnsentDraft)
    let looked = entered.applying(codex(shown(.exec), at: 2))
    XCTAssertTrue(looked.hasUnsentDraft, "the Enter at the look's own stamp stays")
    XCTAssertEqual(looked.unsentInput(now: Clock.at(2.5)), .draft)
  }

  /// ⟲ Keys at a Codex overlay never turn its hold into "interrupted": the screen says it still shows.
  func testACodexOverlayKeepsItsOwnWordsAfterAKey() {
    let keyed = key(inTurn().applying(codex(shown(.exec), at: 2)), at: 3, look(.exec))
    let verdict = keyed.injectionVerdict(for: .message, now: Clock.at(9), context: openContext(codexScreen: .approval(.exec)))
    XCTAssertTrue(verdict.holds.contains(.permissionPrompt))
    XCTAssertFalse(verdict.holds.contains(.turnInterrupted))
    XCTAssertEqual(verdict.holds.filter { $0 == .permissionPrompt }.count, 1, "the phase and the screen say it once")
  }

  // MARK: The phase

  /// ⟲ The screen watch gives the `.dialog` phase: Waiting in every reader (`.awaitingPermission`), a turn that runs, the owner asked.
  func testAnOverlayShownIsTheDialogPhase() {
    for kind in CodexApprovalKind.allCases {
      let machine = inTurn().applying(codex(shown(kind), at: 2))
      XCTAssertEqual(machine.state, .awaitingPermission, "\(kind)")
      XCTAssertEqual(machine.turnSettle(now: Clock.at(9)), .turnRunning, "\(kind)")
      XCTAssertTrue(machine.isTurnOpen, "\(kind)")
      let hold: InjectionHold = kind.isPermission ? .permissionPrompt : .elicitationDialog
      XCTAssertTrue(machine.injectionVerdict(for: .deliverNow, now: Clock.at(9), context: openContext()).holds.contains(hold), "\(kind)")
    }
    XCTAssertTrue(PaneSignalEvent.signal(codex(.screenDialogShown(isPermission: true), at: 2)).asksOwner)
    XCTAssertTrue(PaneSignalEvent.signal(codex(.screenDialogShown(isPermission: false), at: 2)).asksOwner)
    XCTAssertFalse(PaneSignalEvent.signal(codex(.screenDialogGone, at: 2)).asksOwner)
  }

  /// ⟲ A look says "shown" once, and again only for another sort of overlay or when a record moved the phase on; "gone" only for a
  /// dialog that shows. A look that can't tell says nothing.
  func testALookSignalsOnlyChanges() {
    let idle = atPrompt()
    XCTAssertNil(idle.needsScreenDialogSignal(for: .noOverlay))
    XCTAssertNil(idle.needsScreenDialogSignal(for: .cannotTell))
    XCTAssertEqual(idle.needsScreenDialogSignal(for: .shows(.exec)), .screenDialogShown(isPermission: true))
    let waiting = idle.applying(codex(shown(.exec), at: 6))
    XCTAssertNil(waiting.needsScreenDialogSignal(for: .shows(.patch)), "both are permission prompts")
    XCTAssertEqual(waiting.needsScreenDialogSignal(for: .shows(.form)), .screenDialogShown(isPermission: false))
    XCTAssertEqual(waiting.needsScreenDialogSignal(for: .noOverlay), .screenDialogGone)
    XCTAssertNil(waiting.needsScreenDialogSignal(for: .cannotTell), "a half-drawn frame leaves the dialog up")
    let working = inTurn().applying(codex(shown(.exec), at: 2)).applying(codex(.toolFinished(name: nil), at: 3))
    XCTAssertEqual(working.needsScreenDialogSignal(for: .shows(.exec)), .screenDialogShown(isPermission: true))
    let exited = inTurn().applying(codex(.sessionEnded(reason: nil), at: 3))
    XCTAssertNil(exited.needsScreenDialogSignal(for: .shows(.exec)))
    XCTAssertEqual(exited.applying(codex(shown(.exec), at: 4)).state, .exited)
  }

  /// ⟲ A sub-agent's approval shows while the main thread sits at its prompt (measured: `u-sub-exec`). The pane reads Waiting; when the
  /// overlay goes, it's at its prompt again, with its turn end kept: no first-turn hold, no working state.
  func testAnOverlayOverAnIdlePaneGivesTheIdlePaneBack() {
    let waiting = atPrompt().applying(codex(shown(.exec), at: 6))
    XCTAssertEqual(waiting.state, .awaitingPermission)
    XCTAssertTrue(waiting.injectionVerdict(for: .message, now: Clock.at(9), context: openContext()).holds.contains(.permissionPrompt))
    let back = waiting.applying(codex(.screenDialogGone, at: 7))
    XCTAssertEqual(back.state, .atPrompt(since: Clock.at(5)))
    XCTAssertEqual(back.turnSettle(now: Clock.at(9)), .settled)
    XCTAssertEqual(back.lastTurnEnd?.turnID, Self.turnID)
    XCTAssertEqual(back.injectionVerdict(for: .message, now: Clock.at(9), context: openContext()).holds, [])
  }

  /// ⟲ A turn the overlay covered works on from the look that saw it go, in the words of a working turn.
  func testAnOverlayOverATurnGivesTheTurnBack() {
    let back = inTurn().applying(codex(shown(.exec), at: 2)).applying(codex(.screenDialogGone, at: 3))
    XCTAssertEqual(back.state, .working)
    XCTAssertEqual(back.turnSettle(now: Clock.at(9)), .turnRunning)
    XCTAssertEqual(back.injectionVerdict(for: .message, now: Clock.at(9), context: openContext()).holds, [.agentWorking])
    // A pane that had seen nothing yet goes back to that.
    let fresh = Machine(subscription: .codexPersonal, generation: 1)
    XCTAssertEqual(fresh.applying(codex(shown(.exec), at: 2)).applying(codex(.screenDialogGone, at: 3)).state, .starting)
  }

  /// ⟲ A look's stamp is no record's. A turn end Codex stamped before the look, read after it, still ends the turn: while the overlay
  /// shows (a sub-agent's over the main thread's turn), and right after the look that saw it go. Never a pane deaf for good.
  func testALookNeverRefusesAnOlderTurnEnd() {
    let shownFirst = inTurn().applying(codex(shown(.exec), at: 4))
      .applying(codex(.turnEnded(TurnEnd(turnID: Self.turnID, replyHead: "Done.", replyLength: 5)), at: 3.5))
    XCTAssertEqual(shownFirst.lastTurnEnd?.turnID, Self.turnID)
    XCTAssertEqual(shownFirst.needsScreenDialogSignal(for: .shows(.exec)), .screenDialogShown(isPermission: true))
    let goneFirst = inTurn().applying(codex(shown(.exec), at: 2)).applying(codex(.screenDialogGone, at: 4))
      .applying(codex(.turnEnded(TurnEnd(turnID: Self.turnID, replyHead: "Done.", replyLength: 5)), at: 3.5))
    XCTAssertEqual(goneFirst.state, .atPrompt(since: Clock.at(3.5)))
  }

  /// ⟲ Esc at the overlay: Codex's `turn_aborted` moves the phase on, and the look that sees it gone changes nothing. Interrupted holds.
  func testEscAtAnOverlayEndsAsAnInterruptedTurn() {
    let escaped = key(inTurn().applying(codex(shown(.exec), at: 2)), at: 3, look(.exec))
      .applying(codex(.turnAborted(turnID: Self.turnID), at: 3.01))
    XCTAssertEqual(escaped.needsScreenDialogSignal(for: .noOverlay), nil)
    let verdict = escaped.injectionVerdict(for: .message, now: Clock.at(9), context: openContext())
    XCTAssertEqual(verdict.holds, [.turnInterrupted])
    XCTAssertFalse(escaped.hasUnsentDraft)
  }

  // MARK: D7: Claude panes change in nothing

  /// ⟲ A Claude pane: a look or a screen signal does nothing; its keys go by its dialog phase, as they did.
  func testAClaudePaneTakesNoLook() {
    let claude = Machine.claudeAtPrompt()
    XCTAssertNil(claude.needsScreenDialogSignal(for: .shows(.exec)))
    XCTAssertEqual(claude.applying(codex(.screenDialogShown(isPermission: true), at: 6)).state, claude.state)
    XCTAssertNil(claude.dialogKeyKind(look(.exec), at: Clock.at(6)))
    let typed = claude.recordingUserInput(at: Clock.at(6), isSubmitKey: false, codexLook: look(.exec))
    XCTAssertTrue(typed.hasUnsentDraft, "a Claude key at its prompt is draft input, whatever a look says")
    XCTAssertEqual(typed.lastPromptInputAt, Clock.at(6))
    // Claude's own dialog: a key before its answer, as ever.
    let dialog = claude.applying(codex(.permissionRequested(tool: "Bash"), at: 6))
    let answered = dialog.recordingUserInput(at: Clock.at(7), isSubmitKey: true)
    XCTAssertNil(answered.lastPromptInputAt)
    XCTAssertEqual(answered.recordingUserInput(at: Clock.at(8), isSubmitKey: false).lastPromptInputAt, Clock.at(8))
  }
}
