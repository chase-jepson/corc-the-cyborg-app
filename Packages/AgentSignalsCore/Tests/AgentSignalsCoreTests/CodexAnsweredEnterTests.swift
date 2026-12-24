import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX8d, finding 1 of the first real Codex rotation (docs/evidence/codex-live-cx8b-2026-11-04.md): an Enter with no record (`/status`) stood through the handoff turn, and a look read across
/// Corc's own banner brought it back, so a finished handoff was thrown away. An Enter once answered stays answered. What answers it: a settled look at Codex's idle main box, a turn Corc typed
/// that ran to its end, the owner's next prompt, and a `/goal`'s own record. What doesn't: a look that can't read, an unsettled look, a turn that was aborted, Corc's write alone.
final class CodexAnsweredEnterTests: XCTestCase {
  /// A machine between turns, whose Enter came at second 10.
  private func pane(subscription: Subscription = .codexPersonal, enterAt: TimeInterval = 10) -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: subscription, generation: 1).recordingUserInput(at: Clock.at(enterAt), isSubmitKey: true)
  }

  private let terminal = TerminalModeTracker()

  private func idle(at seconds: TimeInterval) -> ClaudeBoxLook { ClaudeBoxLook(box: .empty, at: Clock.at(seconds)) }
  private func unreadable(at seconds: TimeInterval) -> ClaudeBoxLook { ClaudeBoxLook(box: .notSeen, at: Clock.at(seconds)) }

  private func unsent(_ machine: AgentInputStateMachine, _ look: ClaudeBoxLook, at seconds: TimeInterval) -> UnsentInput? {
    machine.unsentInput(now: Clock.at(seconds), seen: look, terminal: terminal)
  }

  private func context(_ look: ClaudeBoxLook) -> VerdictContext {
    VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: look, codexScreen: .mainConversation)
  }

  private func holds(_ machine: AgentInputStateMachine, _ kind: WriteKind, _ look: ClaudeBoxLook, at seconds: TimeInterval) -> [InjectionHold] {
    machine.injectionVerdict(for: kind, now: Clock.at(seconds), context: context(look)).holds
  }

  /// One whole turn in the pane: its start, its prompt's record, its end.
  private func turn(_ machine: AgentInputStateMachine, id: String, at seconds: TimeInterval, ends: Bool = true) -> AgentInputStateMachine {
    let next = machine
      .applying(AgentSignal(generation: 1, at: Clock.at(seconds), kind: .turnStarted(turnID: id)))
      .applying(AgentSignal(generation: 1, at: Clock.at(seconds + 0.1), kind: .promptRecorded(markers: [])))
    return ends ? next.applying(AgentSignal(generation: 1, at: Clock.at(seconds + 5), kind: .turnEnded(TurnEnd(turnID: id)))) : next
  }

  // MARK: A settled look

  /// ⟲ The bug: a settled look read the idle box. A later look across a banner can't read it, and the Enter stays gone: for the rotation's look, a handoff request and a message.
  func testASettledLookAnswersTheEnterForGood() {
    let before = pane()
    XCTAssertEqual(unsent(before, unreadable(at: 30), at: 30), .unseenEnter, "with no answer, a look that can't read stops it")
    let answered = before.notingBoxLook(idle(at: 20), terminal: terminal)
    XCTAssertNil(unsent(answered, unreadable(at: 30), at: 30))
    XCTAssertNil(answered.unsentInput(now: Clock.at(30)), "no look at all")
    XCTAssertFalse(holds(answered, .handoffRequest, unreadable(at: 30), at: 30).contains(.unseenEnter))
    XCTAssertFalse(holds(answered, .message, unreadable(at: 30), at: 30).contains(.unseenEnter))
  }

  /// ⟲ CX8e: on Codex, Continue and the limit's continue honor an answered Enter, like a message and the handoff request. `/status` in the evening, then a usage limit overnight, doesn't stall on that Enter.
  func testContinueAndTheLimitsContinueHonorAnAnsweredEnter() {
    let unanswered = pane()
    let answered = unanswered.notingBoxLook(idle(at: 20), terminal: terminal)
    for kind in [WriteKind.continuePrompt, .limitContinue] {
      XCTAssertTrue(holds(unanswered, kind, unreadable(at: 30), at: 30).contains(.unseenEnter), "\(kind): not yet answered, it holds")
      XCTAssertFalse(holds(answered, kind, unreadable(at: 30), at: 30).contains(.unseenEnter), "\(kind)")
      XCTAssertFalse(holds(answered, kind, unreadable(at: 8 * 3600), at: 8 * 3600).contains(.unseenEnter), "\(kind): hours later, a look that can't read")
    }
  }

  /// ⟲ What comes after the answer still holds them: a new Enter, and a real draft.
  func testARealDraftOrANewEnterStillHoldsContinue() {
    let answered = pane().notingBoxLook(idle(at: 20), terminal: terminal)
    let typed = answered.recordingUserInput(at: Clock.at(25), isSubmitKey: false, isTextEdit: true)
    let enter = answered.recordingUserInput(at: Clock.at(25), isSubmitKey: true)
    for kind in [WriteKind.continuePrompt, .limitContinue] {
      XCTAssertTrue(holds(typed, kind, idle(at: 30), at: 30).contains { $0 == .userTyping || $0 == .userDraft }, "\(kind)")
      XCTAssertTrue(holds(enter, kind, idle(at: 30), at: 30).contains(.unseenEnter), "\(kind)")
    }
    // A draft from before the answer holds them too (`testADraftIsNeverAnsweredByCorcsTurn`).
    let draft = pane().recordingUserInput(at: Clock.at(12), isSubmitKey: false, isTextEdit: true).notingBoxLook(idle(at: 20), terminal: terminal)
    XCTAssertTrue(holds(draft, .continuePrompt, idle(at: 30), at: 30).contains { $0 == .userTyping || $0 == .userDraft })
  }

  /// ⟲ Claude stays as it is: its Continue and limit's continue wait for the owner.
  func testAClaudePaneKeepsItsHold() {
    let looked = pane(subscription: .claudePersonal).notingBoxLook(idle(at: 20), terminal: terminal).notingAutomationWrite(at: Clock.at(21))
    for kind in [WriteKind.continuePrompt, .limitContinue] {
      XCTAssertTrue(holds(looked, kind, idle(at: 30), at: 30).contains(.unseenEnter), "\(kind)")
    }
  }

  // MARK: A handoff request left in the box (N2)

  /// ⟲ The toggle went off between the paste and the Enter, and Corc's request stays in the box. No key of the owner's made it, so it's no draft: no look says "You have text typed", whatever the box shows, and the rotation's look passes. The
  /// breaker it left holds every automatic write, so nothing is typed over it, in words that say to check the session. The next clean turn end closes it, and by then the text has gone with a prompt or been erased.
  func testARequestLeftInTheBoxIsNoDraftAndNothingTypesOverIt() {
    let reason = "Type into Codex sessions is off."
    let left = turn(AgentInputStateMachine(subscription: .codexPersonal, generation: 1), id: "p", at: 2)
      .notingAutomationWrite(at: Clock.at(20))
      .openingBreaker(at: Clock.at(21), reason: reason)
    let inTheBox = ClaudeBoxLook(box: .notSeen, at: Clock.at(30))
    XCTAssertNil(left.unsentInput(now: Clock.at(30), seen: inTheBox, terminal: terminal))
    XCTAssertNil(left.unsentInput(now: Clock.at(30)), "no look at all")
    for kind in [WriteKind.handoffRequest, .continuePrompt, .message] {
      XCTAssertTrue(holds(left, kind, inTheBox, at: 30).contains(.breakerOpen(reason)), "\(kind)")
      XCTAssertFalse(holds(left, kind, inTheBox, at: 30).contains { $0 == .userTyping || $0 == .userDraft || $0 == .unseenEnter }, "\(kind)")
    }
    // The owner sends a prompt: its turn's clean end closes the breaker, and the next rotation can write.
    let sent = turn(left.recordingUserInput(at: Clock.at(40), isSubmitKey: true), id: "t", at: 40.1)
    XCTAssertFalse(sent.isBreakerOpen)
    XCTAssertFalse(holds(sent, .handoffRequest, idle(at: 60), at: 60).contains(.breakerOpen(reason)))
  }

  // MARK: What an answer doesn't touch

  /// ⟲ Mutant M5: a draft is never answered, whatever answered an Enter. Text typed before Corc's own turn: Deliver Now takes the owner's text with it, and after the owner erased it a message goes on the empty box. Either
  /// way that turn answers an Enter from before its write, and the look after it can't read: the text still counts, and retiring the pane must not lose it.
  func testADraftIsNeverAnsweredByCorcsTurn() {
    let isUsersHold = { (hold: InjectionHold) in hold == .userTyping || hold == .userDraft }
    let fresh = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    let cases: [(label: String, typed: AgentInputStateMachine, kind: WriteKind)] = [
      ("Deliver Now", pane().recordingUserInput(at: Clock.at(12), isSubmitKey: false, isTextEdit: true), .deliverNow),
      ("erased", fresh.recordingUserInput(at: Clock.at(12), isSubmitKey: false, isTextEdit: true), .message),
    ]
    for (label, typed, kind) in cases {
      XCTAssertFalse(holds(typed, kind, idle(at: 20), at: 20).contains(where: isUsersHold), "\(label): the write can go")
      let ran = turn(typed.notingAutomationWrite(at: Clock.at(20)), id: "t", at: 20.5)
      XCTAssertEqual(unsent(ran, unreadable(at: 30), at: 30), .draft, label)
      XCTAssertEqual(ran.unsentInput(now: Clock.at(30)), .draft, "\(label): no look at all")
    }
  }

  /// ⟲ Mutant M6: only a prompt recorded after Corc's write is Corc's turn. A write that gave up with no prompt after it, then a later turn that isn't Corc's: the prompt it finds is from before the write, so the Enter stands.
  func testAWriteThatGaveUpAnswersNothing() {
    let earlier = turn(AgentInputStateMachine(subscription: .codexPersonal, generation: 1), id: "p", at: 2)
    let gaveUp = earlier.recordingUserInput(at: Clock.at(10), isSubmitKey: true).notingAutomationWrite(at: Clock.at(20))
    let later = gaveUp
      .applying(AgentSignal(generation: 1, at: Clock.at(30), kind: .turnStarted(turnID: "g")))
      .applying(AgentSignal(generation: 1, at: Clock.at(35), kind: .turnEnded(TurnEnd(turnID: "g"))))
    XCTAssertEqual(unsent(later, unreadable(at: 40), at: 40), .unseenEnter)
  }

  /// ⟲ A look too soon after the Enter, or with output inside the settle, or one that can't read answers nothing. The strictest settle: a message's 3 s.
  func testOnlyASettledLookAnswers() {
    XCTAssertEqual(unsent(pane().notingBoxLook(idle(at: 12.5), terminal: terminal), unreadable(at: 30), at: 30), .unseenEnter, "past the Enter's window, inside the settle")
    XCTAssertEqual(unsent(pane().notingBoxLook(unreadable(at: 20), terminal: terminal), unreadable(at: 30), at: 30), .unseenEnter, "a look that can't read")
    let busy = TerminalModeTracker().feeding(Data("\u{1B}[?2004hx".utf8), at: Clock.at(18))
    XCTAssertEqual(unsent(pane().notingBoxLook(idle(at: 20), terminal: busy), unreadable(at: 30), at: 30), .unseenEnter, "output 2 s before the look")
  }

  /// ⟲ A turn that runs shows no idle box to the reader, but a look reading one mid-turn answers nothing.
  func testNoLookAnswersDuringATurn() {
    let working = turn(pane(), id: "t", at: 14, ends: false)
    XCTAssertEqual(unsent(working.notingBoxLook(idle(at: 20), terminal: terminal), unreadable(at: 30), at: 30), .unseenEnter)
  }

  /// ⟲ What came after the answer isn't answered: a new Enter stands, and typed text is a draft.
  func testWhatComesAfterTheAnswerStands() {
    let answered = pane().notingBoxLook(idle(at: 20), terminal: terminal)
    let enter = answered.recordingUserInput(at: Clock.at(25), isSubmitKey: true)
    XCTAssertEqual(unsent(enter, unreadable(at: 30), at: 30), .unseenEnter)
    let typed = answered.recordingUserInput(at: Clock.at(25), isSubmitKey: false, isTextEdit: true)
    XCTAssertEqual(unsent(typed, unreadable(at: 30), at: 30), .draft)
    XCTAssertEqual(unsent(typed, idle(at: 24), at: 30), .draft, "a look from before the key says nothing of it")
  }

  /// ⟲ A real draft is never answered by the note: its box never reads empty. Text the owner erased is (CX8g; this test was `testADraftIsNotAnsweredByTheNote`, from when the note read only an unseen Enter).
  func testTheNoteAnswersAnErasedDraftAndNoRealOne() {
    let typed = pane().recordingUserInput(at: Clock.at(12), isSubmitKey: false, isTextEdit: true)
    XCTAssertEqual(unsent(typed.notingBoxLook(ClaudeBoxLook(box: .notEmpty, at: Clock.at(20)), terminal: terminal), unreadable(at: 30), at: 30), .draft)
    XCTAssertEqual(unsent(typed.notingBoxLook(unreadable(at: 20), terminal: terminal), unreadable(at: 30), at: 30), .draft)
    XCTAssertNil(unsent(typed.notingBoxLook(idle(at: 20), terminal: terminal), unreadable(at: 30), at: 30))
  }

  // MARK: A turn Corc typed

  /// ⟲ Corc's own turn, run to its end, answers the Enter. Its write alone doesn't, and neither does the turn while it runs.
  func testACorcTypedTurnThatRanToItsEndAnswers() {
    let wrote = pane().notingAutomationWrite(at: Clock.at(20))
    XCTAssertEqual(unsent(wrote, unreadable(at: 21), at: 21), .unseenEnter, "the write alone")
    let running = turn(wrote, id: "t", at: 20.5, ends: false)
    XCTAssertEqual(unsent(running, unreadable(at: 22), at: 22), .unseenEnter, "the turn while it runs")
    let ended = turn(wrote, id: "t", at: 20.5)
    XCTAssertNil(unsent(ended, unreadable(at: 30), at: 30))
  }

  /// ⟲ A turn nobody typed through Corc answers nothing: a goal's own, or one with no write before it.
  func testATurnCorcDidNotTypeDoesNotAnswer() {
    XCTAssertEqual(unsent(turn(pane(), id: "t", at: 20), unreadable(at: 30), at: 30), .unseenEnter)
  }

  /// ⟲ A turn that was aborted ran to no end.
  func testAnAbortedTurnDoesNotAnswer() {
    let aborted = turn(pane().notingAutomationWrite(at: Clock.at(20)), id: "t", at: 20.5, ends: false)
      .applying(AgentSignal(generation: 1, at: Clock.at(22), kind: .turnAborted(turnID: "t")))
    XCTAssertEqual(unsent(aborted, unreadable(at: 30), at: 30), .unseenEnter)
  }

  /// ⟲ An Enter typed after Corc's write stands: it may be the owner's queued prompt, and Corc's turn says nothing of it.
  func testAnEnterAfterCorcsWriteStands() {
    let wrote = pane().notingAutomationWrite(at: Clock.at(20))
    let running = turn(wrote, id: "t", at: 20.5, ends: false).recordingUserInput(at: Clock.at(22), isSubmitKey: true)
    let ended = running.applying(AgentSignal(generation: 1, at: Clock.at(25.5), kind: .turnEnded(TurnEnd(turnID: "t"))))
    XCTAssertEqual(unsent(ended, unreadable(at: 30), at: 30), .unseenEnter)
  }

  // MARK: What else clears it, and Claude

  /// ⟲ The owner's next prompt takes it, whole, for every kind: as before.
  func testTheOwnersPromptClearsIt() {
    let typed = pane().recordingUserInput(at: Clock.at(20), isSubmitKey: true)
    let ended = turn(typed, id: "t", at: 20.1)
    XCTAssertNil(unsent(ended, unreadable(at: 30), at: 30))
    XCTAssertFalse(holds(ended, .continuePrompt, unreadable(at: 30), at: 30).contains(.unseenEnter))
  }

  /// ⟲ Claude keeps every Enter by design (`isAnswered`): no look and no turn of Corc's answers one, and its result stays the same.
  func testClaudeKeepsItsEnter() {
    let looked = pane(subscription: .claudePersonal).notingBoxLook(idle(at: 20), terminal: terminal)
    XCTAssertEqual(unsent(looked, idle(at: 30), at: 30), .unseenEnter)
    let wrote = pane(subscription: .claudePersonal).notingAutomationWrite(at: Clock.at(20))
      .applying(AgentSignal(generation: 1, at: Clock.at(20.5), kind: .promptSubmitted(promptID: "p", markers: [])))
      .applying(AgentSignal(generation: 1, at: Clock.at(25), kind: .turnEnded(TurnEnd())))
    XCTAssertEqual(unsent(wrote, idle(at: 30), at: 30), .unseenEnter)
  }

  // MARK: What else a settled look answers (CX8g)

  private func typed(_ machine: AgentInputStateMachine, at seconds: TimeInterval, isTextEdit: Bool = true) -> AgentInputStateMachine {
    machine.recordingUserInput(at: Clock.at(seconds), isSubmitKey: false, isTextEdit: isTextEdit)
  }

  private func clean() -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: Clock.at(1), kind: .turnStarted(turnID: "t")))
      .applying(AgentSignal(generation: 1, at: Clock.at(1.1), kind: .promptRecorded(markers: [])))
      .applying(AgentSignal(generation: 1, at: Clock.at(5), kind: .turnEnded(TurnEnd(turnID: "t"))))
  }

  /// ⟲ Mutant: the breaker not lapsing. A breaker on an idle pane lapses on a settled look at its idle main box: live, 96 s with no run, and only a prompt freed it. An unsettled look, a look that can't read and a running turn don't. Then it stands.
  func testTheBreakerLapsesOnASettledLook() {
    let opened = clean().openingBreaker(at: Clock.at(20), reason: "x")
    XCTAssertTrue(opened.isBreakerOpen)
    XCTAssertFalse(opened.notingBoxLook(idle(at: 23), terminal: terminal).isBreakerOpen, "settled")
    XCTAssertTrue(opened.notingBoxLook(idle(at: 22.9), terminal: terminal).isBreakerOpen, "too soon")
    XCTAssertTrue(opened.notingBoxLook(unreadable(at: 40), terminal: terminal).isBreakerOpen, "can't read")
    let working = opened.applying(AgentSignal(generation: 1, at: Clock.at(21), kind: .turnStarted(turnID: "u")))
    XCTAssertTrue(working.notingBoxLook(idle(at: 40), terminal: terminal).isBreakerOpen, "a turn is open")
    let noisy = TerminalModeTracker().feeding(Data("x".utf8), at: Clock.at(39))
    XCTAssertTrue(opened.notingBoxLook(idle(at: 40), terminal: noisy).isBreakerOpen, "not quiet")
  }

  /// ⟲ A breaker opened by a real failure with text still in the box stands: no look reads that box as empty.
  func testABreakerWithTextInTheBoxStands() {
    let opened = clean().openingBreaker(at: Clock.at(20), reason: "x").notingWriteLeftInBox(.handoffRequest, at: Clock.at(19))
    let looked = opened.notingBoxLook(unreadable(at: 60), terminal: terminal)
    XCTAssertTrue(looked.isBreakerOpen)
    XCTAssertTrue(holds(looked, .handoffRequest, unreadable(at: 60), at: 60).contains(.ownWriteInBox(.handoffRequest)))
  }

  /// ⟲ Mutant: `isAnswered` for Enters only. Text erased after a dud Enter, ctrl-U, an arrow: on a settled look at an idle box nothing is unsent, for the rotation's look, a handoff request and a message, and a later look that can't read doesn't bring it back.
  func testASettledLookAnswersErasedInputForGood() {
    let cases: [(String, AgentInputStateMachine)] = [
      ("text then ctrl-U", typed(typed(clean(), at: 10), at: 11, isTextEdit: false)),
      ("a dud Enter then text erased", typed(typed(clean().recordingUserInput(at: Clock.at(8), isSubmitKey: true), at: 11), at: 12)),
      ("an arrow", typed(clean(), at: 10, isTextEdit: false)),
    ]
    for (name, machine) in cases {
      XCTAssertNotNil(unsent(machine, unreadable(at: 30), at: 30), "\(name): it holds until a look answers")
      let looked = machine.notingBoxLook(idle(at: 20), terminal: terminal)
      XCTAssertNil(unsent(looked, unreadable(at: 30), at: 30), name)
      for kind in [WriteKind.handoffRequest, .message] {
        XCTAssertFalse(holds(looked, kind, unreadable(at: 30), at: 30).contains { $0 == .userTyping || $0 == .userDraft || $0 == .unseenEnter }, "\(name) \(kind)")
      }
    }
  }

  /// ⟲ A real draft holds through all of this, at the first look and with the settled look unable to read. A box that holds text never reads empty, and a look too soon after the key answers nothing.
  func testARealDraftHolds() {
    let draft = typed(clean(), at: 10)
    XCTAssertEqual(unsent(draft.notingBoxLook(unreadable(at: 60), terminal: terminal), unreadable(at: 60), at: 60), .draft, "the look can't read")
    XCTAssertEqual(unsent(draft.notingBoxLook(ClaudeBoxLook(box: .notEmpty, at: Clock.at(60)), terminal: terminal), unreadable(at: 60), at: 60), .draft, "the box holds it")
    XCTAssertEqual(unsent(draft.notingBoxLook(idle(at: 12.9), terminal: terminal), unreadable(at: 13), at: 13), .draft, "too soon after the key")
    // Typed again after an answer: that one holds.
    let answered = draft.notingBoxLook(idle(at: 20), terminal: terminal)
    XCTAssertEqual(unsent(typed(answered, at: 25), unreadable(at: 40), at: 40), .draft)
  }

  /// ⟲ Mutant: a write left in the box doesn't hold. Corc's own request in the box: the next try never pastes on top, a clean turn end doesn't change that, and neither does a look that can't read.
  func testNothingGoesOnTopOfCorcsOwnText() {
    let left = clean().notingWriteLeftInBox(.handoffRequest, at: Clock.at(20))
    for kind in [WriteKind.handoffRequest, .message, .continuePrompt] {
      XCTAssertTrue(holds(left, kind, unreadable(at: 30), at: 30).contains(.ownWriteInBox(.handoffRequest)), "\(kind)")
    }
    XCTAssertFalse(holds(left, .deliverNow, unreadable(at: 30), at: 30).contains(.ownWriteInBox(.handoffRequest)), "Deliver Now takes it, on the owner's click")
    let afterATurnEnd = left.applying(AgentSignal(generation: 1, at: Clock.at(25), kind: .turnEnded(TurnEnd(turnID: "t"))))
    XCTAssertTrue(holds(afterATurnEnd, .handoffRequest, unreadable(at: 30), at: 30).contains(.ownWriteInBox(.handoffRequest)))
    XCTAssertEqual(InjectionHold.ownWriteInBox(.handoffRequest).text, "Corc's handoff request is in this session's box. Erase it, and the rotation goes on.")
    XCTAssertEqual(InjectionHold.ownWriteInBox(.message).text, "Corc's message is in this session's box. Press Enter to send it, or clear the box.")
  }

  /// ⟲ It ends two ways: the owner's Enter sent it (a prompt went in), or he erased it and a settled look read the box empty.
  func testCorcsOwnTextEndsWithAPromptOrAnEmptyBox() {
    let left = clean().notingWriteLeftInBox(.handoffRequest, at: Clock.at(20))
    let sent = left.recordingUserInput(at: Clock.at(21), isSubmitKey: true).applying(AgentSignal(generation: 1, at: Clock.at(21.1), kind: .promptRecorded(markers: [])))
    XCTAssertFalse(holds(sent, .handoffRequest, unreadable(at: 30), at: 30).contains(.ownWriteInBox(.handoffRequest)), "sent")
    let erased = typed(left, at: 21, isTextEdit: false).notingBoxLook(idle(at: 30), terminal: terminal)
    XCTAssertFalse(holds(erased, .handoffRequest, unreadable(at: 40), at: 40).contains(.ownWriteInBox(.handoffRequest)), "erased")
    XCTAssertTrue(holds(left.notingBoxLook(idle(at: 22), terminal: terminal), .handoffRequest, unreadable(at: 22), at: 22).contains(.ownWriteInBox(.handoffRequest)), "a look too soon")
  }

  /// ⟲ Claude stays as it is: no look ends its breaker, and it keeps no such record.
  func testClaudesBreakerStaysAsItIs() {
    let claude = pane(subscription: .claudePersonal).openingBreaker(at: Clock.at(20), reason: "x").notingWriteLeftInBox(.handoffRequest, at: Clock.at(20))
    let looked = claude.notingBoxLook(idle(at: 60), terminal: terminal)
    XCTAssertTrue(looked.isBreakerOpen)
    XCTAssertFalse(holds(looked, .handoffRequest, idle(at: 60), at: 60).contains(.ownWriteInBox(.handoffRequest)))
  }

  // MARK: The look across a resize

  /// ⟲ The window a look doesn't count in: inside it across a resize, past it not, and no change at all isn't one.
  func testALookAcrossAResize() {
    let facts = { (seconds: TimeInterval?) in
      ViewFacts(
        columns: 87, rows: 66, ptyColumns: 87, ptyRows: 66, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
        focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false), secondsSinceSizeChange: seconds)
    }
    XCTAssertTrue(facts(0.01).isAcrossResize)
    XCTAssertTrue(facts(1.49).isAcrossResize)
    XCTAssertFalse(facts(1.5).isAcrossResize)
    XCTAssertFalse(facts(nil).isAcrossResize)
  }
}
