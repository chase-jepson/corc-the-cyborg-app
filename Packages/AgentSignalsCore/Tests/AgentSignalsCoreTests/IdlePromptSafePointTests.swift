import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-rsafe (headed QA 2026-10-14, Claude 2.1.300, haiku): Rotate Now on an idle Claude pane sat at "Rotating
/// when the agent pauses." and typed nothing until the owner prompted the pane. Twice after a Relaunch from
/// Previous sessions — a new generation whose signals held only `SessionStart(resume)` and status lines, so its
/// handoff verdict held `firstTurnPending` (corc4's rule: a session start alone never allows a write) — and once
/// after "You typed in this session — rotation stopped.", once the owner had erased the `x` they typed: the draft
/// held `userTyping` until a prompt took it. A look at Claude's input box that finds it empty answers both, for
/// the rotation's handoff request — and, by Chase's ruling of 2026-10-15, for a message from another agent; every
/// other hold, and "Continue" and Deliver Now, stay as they were.
///
/// The spool lines below are the QA pane's own (`evidence/r0`, pane B, generations 3 and 9), with made-up ids
/// and paths and seconds from the test clock's origin; the keys are where the QA notes put them.
final class IdlePromptSafePointTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: Recorded sequences

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    return folder
  }

  private func pane(_ folder: TempFolder, generation: UInt64) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: generation, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.300", expectsStatusLine: true))
  }

  /// One hook line as the App's hook writes it on 2.1.300 (`src` "hook").
  private func hook(
    _ folder: TempFolder, _ event: String, generation: UInt64, at seconds: TimeInterval, _ fields: String = ""
  ) throws {
    let at = Clock.at(seconds).timeIntervalSince1970
    let line =
      #"{"agent":"\#(testAgent)","at":\#(at),"event":"\#(event)","gen":\#(generation),"#
      + #""session_id":"s\#(generation)","src":"hook","transcript_path":"\#(folder.path("transcript.jsonl"))","v":1\#(fields)}"#
    try folder.append("signals.jsonl", line + "\n")
  }

  /// One status line as 2.1.300's status line writes it.
  private func statusLine(_ folder: TempFolder, generation: UInt64, at seconds: TimeInterval) throws {
    let at = Clock.at(seconds).timeIntervalSince1970
    let line =
      #"{"agent":"\#(testAgent)","at":\#(at),"gen":\#(generation),"model":"claude-haiku-5-5","session_id":"s\#(generation)","#
      + #""src":"statusline","usage":{"cache_creation":303,"cache_read":68276,"input":2,"output":670},"used_pct":7,"#
      + #""v":1,"version":"2.1.300","window":1000000}"#
    try folder.append("signals.jsonl", line + "\n")
  }

  private func turn(_ folder: TempFolder, generation: UInt64, prompt: TimeInterval, stop: TimeInterval, id: String) throws {
    try hook(folder, "UserPromptSubmit", generation: generation, at: prompt, #","prompt_id":"\#(id)","prompt_markers":[]"#)
    try hook(
      folder, "Stop", generation: generation, at: stop,
      #","background_tasks":0,"prompt_id":"\#(id)","reply_head":"ok","reply_length":2,"reply_markers":[],"stop_hook_active":false"#)
    try statusLine(folder, generation: generation, at: stop + 0.3)
  }

  private func drained(_ signals: AgentPaneSignals, at seconds: TimeInterval) -> AgentPaneSignals {
    signals.draining(now: Clock.at(seconds)).signals
  }

  /// Asserts the verdict for the handoff request AND for a message from another agent (Chase 2026-10-15: the same
  /// rule) — the kinds that stand on a look (`AgentInputStateMachine.emptyBoxKinds`) — is `expected`.
  private func assertHolds(
    _ machine: AgentInputStateMachine, at seconds: TimeInterval, box: ScreenEcho.Before?, lookAge: TimeInterval = 0.05,
    _ expected: [InjectionHold], _ message: String = "", file: StaticString = #filePath, line: UInt = #line
  ) {
    for kind in [WriteKind.handoffRequest, .message] {
      let holds = handoffVerdict(machine, at: seconds, box: box, lookAge: lookAge, kind: kind).holds
      XCTAssertEqual(holds, expected, "\(kind) \(message)", file: file, line: line)
    }
  }

  /// The verdict for `kind` (the handoff request by default) at `seconds`, quiet since 2 s before it, with a look at
  /// the box `box` that began `lookAge` seconds before (no look when nil).
  private func handoffVerdict(
    _ machine: AgentInputStateMachine, at seconds: TimeInterval, box: ScreenEcho.Before?, lookAge: TimeInterval = 0.05,
    kind: WriteKind = .handoffRequest
  ) -> InjectionVerdict {
    let look = box.map { ClaudeBoxLook(box: $0, at: Clock.at(seconds - lookAge)) }
    return machine.injectionVerdict(
      for: kind, now: Clock.at(seconds),
      context: openContext(terminal: .readyForPaste(lastOutput: seconds - 2), claudeBox: look))
  }

  /// Pane B after its Relaunch at 300 s (generation 3): the earlier generations' turns, then only the resume's
  /// `SessionStart` and its status line. QA waited 60 s and more.
  private func relaunchedPane() throws -> AgentPaneSignals {
    let folder = try folder()
    try hook(folder, "SessionStart", generation: 1, at: 0, #","source":"startup""#)
    try turn(folder, generation: 1, prompt: 38.6, stop: 40.8, id: "p-g1")
    try hook(folder, "SessionStart", generation: 2, at: 84.3, #","source":"startup""#)
    try turn(folder, generation: 2, prompt: 89.2, stop: 98.3, id: "p-g2")
    try hook(folder, "SessionEnd", generation: 2, at: 200, #","reason":"other""#)
    try hook(folder, "SessionStart", generation: 3, at: 300, #","source":"resume""#)
    try statusLine(folder, generation: 3, at: 300.1)
    return drained(pane(folder, generation: 3), at: 360)
  }

  /// ⟲ The recorded relaunch: the resume is the generation's fresh start, at the prompt with nothing since — and
  /// its handoff request held "Waiting for this session's first turn." for good. A look at the empty box answers
  /// it; with no look, or a box that is not empty or not seen, it holds as before.
  func testARelaunchedPaneAtAnEmptyPromptTakesTheHandoffRequestAndAMessage() throws {
    let machine = try relaunchedPane().machine
    XCTAssertEqual(machine.state, .atPrompt(since: Clock.at(300)))
    XCTAssertEqual(machine.turnActivitySinceStart, false, "the resume's own generation has had no turn")
    assertHolds(machine, at: 360, box: nil, [.firstTurnPending], "no look")
    assertHolds(machine, at: 360, box: .empty, [])
    assertHolds(machine, at: 360, box: .notEmpty, [.firstTurnPending])
    assertHolds(machine, at: 360, box: .notSeen, [.firstTurnPending])
  }

  /// ⟲ The look must be of the session that started: one that began before its `SessionStart` vouches for
  /// nothing (a screen drawn before the start line, read in the same drain).
  func testALookFromBeforeTheSessionStartAnswersNothing() throws {
    let machine = try relaunchedPane().machine
    for kind in [WriteKind.handoffRequest, .message] {
      // The start at 300; a message's look must begin its settle after it too (`boxSettle(for:)`).
      let edge = 300 + AgentInputStateMachine.boxSettle(for: kind).afterStart
      let early = handoffVerdict(machine, at: edge + 0.5, box: .empty, lookAge: 0.6, kind: kind).holds
      XCTAssertEqual(early, [.firstTurnPending], "\(kind)")
      XCTAssertEqual(handoffVerdict(machine, at: edge + 0.5, box: .empty, lookAge: 0.5, kind: kind).holds, [], "\(kind)")
    }
  }

  /// ⟲ The relaunched pane before any session start (the hook line not read yet), or only on the earlier
  /// generations' lines: nothing says a session runs, whatever the screen shows.
  func testNoSessionStartIsNoSafePoint() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", generation: 1, at: 0, #","source":"startup""#)
    try turn(folder, generation: 1, prompt: 38.6, stop: 40.8, id: "p-g1")
    let machine = drained(pane(folder, generation: 3), at: 360).machine
    XCTAssertEqual(machine.state, .starting)
    assertHolds(machine, at: 360, box: .empty, [.firstTurnPending])
  }

  /// Pane B's generation 9 (22:08:17 = 0 s): resumed, the owner's "Say ok." turn (its Enter typed at 42), the
  /// handoff request CommandOS typed at 51.2 (its CR never passes the tap), the owner's `x` at 52 — "You typed in
  /// this session — rotation stopped." — the request turn's end at 54.55, and the owner's Backspace at 60.
  private func youTypedPane() throws -> AgentPaneSignals {
    let folder = try folder()
    try hook(folder, "SessionStart", generation: 9, at: 0, #","source":"resume""#)
    try statusLine(folder, generation: 9, at: 0.1)
    var signals = drained(pane(folder, generation: 9), at: 41)
    for key in stride(from: 41.0, through: 41.6, by: 0.1) {
      signals = signals.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: Clock.at(key))
    }
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(42))
    try turn(folder, generation: 9, prompt: 42.155, stop: 43.27, id: "p-ok")
    signals = drained(signals, at: 50)
    try hook(folder, "UserPromptSubmit", generation: 9, at: 51.2, #","prompt_id":"p-req","prompt_markers":["a409294a190c1607"]"#)
    signals = drained(signals, at: 51.5)
    signals = signals.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: Clock.at(52))
    try hook(
      folder, "Stop", generation: 9, at: 54.55,
      #","background_tasks":0,"prompt_id":"p-req","reply_head":"CORC-HANDOFF-BEGIN","reply_length":900,"#
        + #""reply_markers":["a409294a190c1607"],"stop_hook_active":false"#)
    try statusLine(folder, generation: 9, at: 54.85)
    signals = drained(signals, at: 55)
    signals = signals.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: Clock.at(60))
    return drained(signals, at: 90)
  }

  /// ⟲ The recorded "You typed" stop: the `x` typed during the handoff turn and erased after it held the next
  /// Rotate Now until the owner's next prompt (90+ s in QA). The box seen empty answers it — and the rotation's
  /// own draft check before it launches anything (CT-76) — but only a look that began a settle after the last
  /// key: the key may not be drawn yet.
  func testAnErasedDraftAtAnEmptyPromptTakesTheHandoffRequestAndAMessage() throws {
    let machine = try youTypedPane().machine
    XCTAssertEqual(machine.state, .userDrafting(since: Clock.at(60)))
    assertHolds(machine, at: 90, box: nil, [.userTyping], "no look")
    assertHolds(machine, at: 90, box: .empty, [])
    assertHolds(machine, at: 90, box: .notEmpty, [.userTyping])
    assertHolds(machine, at: 90, box: .notSeen, [.userTyping])
    XCTAssertEqual(machine.unsentInput(now: Clock.at(90)), .draft, "no look")
    XCTAssertNil(machine.unsentInput(now: Clock.at(90), seen: ClaudeBoxLook(box: .empty, at: Clock.at(89.9))))
    XCTAssertEqual(machine.unsentInput(now: Clock.at(90), seen: ClaudeBoxLook(box: .notEmpty, at: Clock.at(89.9))), .draft)
    XCTAssertEqual(machine.unsentInput(now: Clock.at(90), seen: ClaudeBoxLook(box: .notSeen, at: Clock.at(89.9))), .draft)
  }

  /// ⟲ A look that began less than `DraftTracker.boxSettleSeconds` after the newest key answers nothing: that key
  /// may not be on the screen yet.
  func testALookRightAfterAKeyAnswersNothing() throws {
    let machine = try youTypedPane().machine
    for kind in [WriteKind.handoffRequest, .message] {
      let settle = AgentInputStateMachine.boxSettle(for: kind).afterKey
      let early = handoffVerdict(machine, at: 70, box: .empty, lookAge: 10 - settle + 0.01, kind: kind).holds
      XCTAssertEqual(early, [.userTyping], "\(kind)")
      XCTAssertEqual(handoffVerdict(machine, at: 70, box: .empty, lookAge: 10 - settle, kind: kind).holds, [], "\(kind)")
    }
    let early = ClaudeBoxLook(box: .empty, at: Clock.at(60 + DraftTracker.boxSettleSeconds - 0.01))
    XCTAssertEqual(machine.unsentInput(now: Clock.at(70), seen: early), .draft)
  }

  /// ⟲ corc's call (2026-10-18): a message waits longer than the handoff request — 3 s after the owner's last key,
  /// and 3 s after a fresh start (a relaunched box that just drew), against the request's 1 s and none. After the
  /// recorded erase (the Backspace at 60): the request goes at 61.1; a message holds at 62 and goes at 63.1. After
  /// the recorded relaunch (the start at 300): the request goes at 300.5; a message holds at 302 and goes at 303.1.
  func testAMessageWaitsLongerThanTheHandoffRequest() throws {
    XCTAssertEqual(DraftTracker.boxSettleSeconds, 1)
    XCTAssertEqual(AgentInputStateMachine.messageBoxSettleSeconds, 3)
    let erased = try youTypedPane().machine
    let atErase = { (look: TimeInterval, kind: WriteKind) in
      self.handoffVerdict(erased, at: look + 0.05, box: .empty, kind: kind).holds
    }
    XCTAssertEqual(atErase(61.1, .handoffRequest), [])
    XCTAssertEqual(atErase(61.1, .message), [.userTyping])
    XCTAssertEqual(atErase(62, .message), [.userTyping])
    XCTAssertEqual(atErase(63.1, .message), [])
    let relaunched = try relaunchedPane().machine
    let atStart = { (look: TimeInterval, kind: WriteKind) in
      self.handoffVerdict(relaunched, at: look + 0.05, box: .empty, kind: kind).holds
    }
    XCTAssertEqual(atStart(300.5, .handoffRequest), [])
    XCTAssertEqual(atStart(300.5, .message), [.firstTurnPending])
    XCTAssertEqual(atStart(302, .message), [.firstTurnPending])
    XCTAssertEqual(atStart(303.1, .message), [])
  }

  // MARK: Fail closed

  /// ⟲ review-rsafe MUST-1: a key that is no text edit — ← or ↓ to pick an agent in Claude's list, Esc (the rewind
  /// picker, vim mode), Tab, Shift-Tab, Ctrl-S, any key the tap can't place — may have done what no input box shows.
  /// After the owner's `x` and its Backspace, one such key holds the handoff request and the cutover's draft check
  /// until the owner's next prompt, empty box or not, long after the settle. The same key alone on a fresh resume
  /// holds too. One the owner's own prompt took with it holds no more.
  func testAnyOtherKeyAfterAnEraseKeepsTheDraft() throws {
    let erased = try youTypedPane().machine
    let other = erased.recordingUserInput(at: Clock.at(61), isSubmitKey: false)
    for seconds: TimeInterval in [63, 90, 600] {
      assertHolds(other, at: seconds, box: .empty, [.userTyping], "+\(seconds) s")
      let look = ClaudeBoxLook(box: .empty, at: Clock.at(seconds - 0.05))
      XCTAssertEqual(other.unsentInput(now: Clock.at(seconds), seen: look), .draft, "+\(seconds) s")
    }
    let fresh = freshResume().recordingUserInput(at: Clock.at(12), isSubmitKey: false)
    assertHolds(fresh, at: 20, box: .empty, [.userTyping])
    XCTAssertEqual(fresh.unsentInput(now: Clock.at(20), seen: ClaudeBoxLook(box: .empty, at: Clock.at(19.9))), .draft)
    // ← at 12, then the owner's own prompt (its Enter at 14, its submission and turn end): the key went with it. Then
    // `x` and its Backspace: an empty box answers them.
    let sent = fresh.recordingUserInput(at: Clock.at(13), isSubmitKey: false, isTextEdit: true)
      .recordingUserInput(at: Clock.at(14), isSubmitKey: true)
      .applying([signal(promptIn, at: 14.05, generation: 3), signal(cleanStop, at: 16, generation: 3)])
      .recordingUserInput(at: Clock.at(17), isSubmitKey: false, isTextEdit: true)
      .recordingUserInput(at: Clock.at(18), isSubmitKey: false, isTextEdit: true)
    assertHolds(sent, at: 25, box: .empty, [])
    XCTAssertNil(sent.unsentInput(now: Clock.at(25), seen: ClaudeBoxLook(box: .empty, at: Clock.at(24.9))))
  }

  /// A Claude pane at a fresh start (resume at launch) at 10 s, nothing since.
  private func freshResume() -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: testAccount, generation: 3).applying([signal(.sessionStarted(.resume), at: 10, generation: 3)])
  }

  /// ⟲ The handoff request and a message from another agent stand on the look (Chase 2026-10-15). "Continue" holds
  /// for the first turn and for an erased draft as before; Deliver Now holds for the first turn as before (it skips
  /// the typing rule anyway).
  func testTheHandoffRequestAndAMessageStandOnTheLook() throws {
    XCTAssertEqual(AgentInputStateMachine.emptyBoxKinds, [.handoffRequest, .message])
    let fresh = freshResume()
    let erased = try youTypedPane().machine
    for kind in WriteKind.allCases {
      let freshHolds = handoffVerdict(fresh, at: 20, box: .empty, kind: kind).holds
      let erasedHolds = handoffVerdict(erased, at: 90, box: .empty, kind: kind).holds
      switch kind {
      case .handoffRequest, .message:
        XCTAssertEqual(freshHolds, [], "\(kind)")
        XCTAssertEqual(erasedHolds, [], "\(kind)")
      case .continuePrompt:
        XCTAssertEqual(freshHolds, [.firstTurnPending], "\(kind)")
        XCTAssertEqual(erasedHolds, [.userTyping], "\(kind)")
      case .limitContinue:
        XCTAssertEqual(freshHolds, [.firstTurnPending, .noUsageLimit], "\(kind)")
        XCTAssertEqual(erasedHolds, [.userTyping, .noUsageLimit], "\(kind)")
      case .deliverNow:
        XCTAssertEqual(freshHolds, [.firstTurnPending], "\(kind)")
        XCTAssertEqual(erasedHolds, [], "\(kind): it skips the typing rule anyway")
      }
    }
  }

  /// ⟲ A draft the owner may still have in the box holds, empty look or not: text typed after the look, an Enter
  /// whose prompt may still come, an Enter no prompt took (a `/` command, a `!` shell line).
  func testADraftThatMayStillBeThereHolds() {
    let fresh = freshResume()
    let typedAfter = fresh.recordingUserInput(at: Clock.at(19.97), isSubmitKey: false, isTextEdit: true)
    assertHolds(typedAfter, at: 20, box: .empty, [.userTyping], "typed after the look began")
    let enter = fresh.recordingUserInput(at: Clock.at(12), isSubmitKey: false, isTextEdit: true)
      .recordingUserInput(at: Clock.at(13), isSubmitKey: true)
    assertHolds(enter, at: 14, box: .empty, [.userTyping], "its prompt may still come")
    assertHolds(enter, at: 30, box: .empty, [.unseenEnter], "no prompt took it")
    XCTAssertEqual(enter.unsentInput(now: Clock.at(30), seen: ClaudeBoxLook(box: .empty, at: Clock.at(29.9))), .unseenEnter)
    // Text typed after an Enter no prompt took: the Enter may have sent anything.
    let afterDud = enter.recordingUserInput(at: Clock.at(20), isSubmitKey: false, isTextEdit: true)
    assertHolds(afterDud, at: 30, box: .empty, [.userTyping])
    XCTAssertEqual(afterDud.unsentInput(now: Clock.at(30), seen: ClaudeBoxLook(box: .empty, at: Clock.at(29.9))), .draft)
  }

  /// ⟲ A running turn, a dialog, a compaction, a restart, a failed turn, a signal CommandOS could not read and a
  /// sub-agent's permission prompt each hold, empty box or not: Claude's box shows empty while a turn runs.
  func testEveryOtherHoldStandsOverAnEmptyBox() {
    let fresh = freshResume()
    let cases: [(String, AgentInputStateMachine, InjectionHold)] = [
      ("a turn runs", fresh.applying([signal(promptIn, at: 15, generation: 3)]), .agentWorking),
      ("a tool runs", fresh.applying([signal(.toolStarted(name: "Bash"), at: 15, generation: 3)]), .agentWorking),
      ("a permission prompt", fresh.applying([signal(.permissionRequested(tool: "Bash"), at: 15, generation: 3)]), .permissionPrompt),
      ("a compaction", fresh.applying([signal(.compactionStarted, at: 15, generation: 3)]), .compacting),
      ("a /clear", fresh.applying([signal(.sessionStarted(.clear), at: 15, generation: 3)]), .sessionRestarted),
      ("an unread line", fresh.applying([signal(.unrecognized("lost"), at: 15, generation: 3)]), .unrecognizedSignal("lost")),
      (
        "a sub-agent's prompt",
        fresh.applying([
          signal(.subAgent(SubAgentSignal(agentID: "a1", event: .permissionRequested(tool: "Bash"))), at: 15, generation: 3)
        ]),
        .permissionPrompt
      ),
    ]
    for (name, machine, hold) in cases {
      for kind in [WriteKind.handoffRequest, .message] {
        XCTAssertTrue(handoffVerdict(machine, at: 20, box: .empty, kind: kind).holds.contains(hold), "\(kind) \(name)")
      }
    }
    let failed = fresh.applying([
      signal(promptIn, at: 12, generation: 3), signal(.turnFailed(TurnFailure(error: "server_error", kind: .other)), at: 14, generation: 3),
    ])
    assertHolds(failed, at: 20, box: .empty, [.turnFailed(error: "server_error")])
    let exited = fresh.applying([signal(.sessionEnded(reason: "other"), at: 15, generation: 3)])
    assertHolds(exited, at: 20, box: .empty, [.sessionEnded])
  }

  /// ⟲ The other rules still speak: output that is not quiet, paste mode off, a breaker, the input lock.
  func testTheOtherRulesStillSpeak() {
    let fresh = freshResume()
    let look = ClaudeBoxLook(box: .empty, at: Clock.at(19.9))
    for kind in [WriteKind.handoffRequest, .message] {
      let printing = fresh.injectionVerdict(
        for: kind, now: Clock.at(20), context: openContext(terminal: .readyForPaste(lastOutput: 19.5), claudeBox: look))
      XCTAssertEqual(printing.holds, [.recentOutput], "\(kind)")
      let noPaste = fresh.injectionVerdict(
        for: kind, now: Clock.at(20),
        context: openContext(terminal: TerminalModeTracker().feeding(Data("❯ ".utf8), at: Clock.at(15)), claudeBox: look))
      XCTAssertEqual(noPaste.holds, [.pasteModeOff], "\(kind)")
    }
    let broken = fresh.openingBreaker(at: Clock.at(18), reason: "no echo")
    assertHolds(broken, at: 20, box: .empty, [.breakerOpen("no echo")])
  }

  /// ⟲ CX7 ("same rule"; providers interchangeable): a Codex pane stands on a look at its empty box as a Claude pane does: a first turn's
  /// hold, and a draft the owner erased before the look. A look that isn't empty holds (`CodexEmptyBoxTests` has what makes one empty).
  func testCodexPanesStandOnTheLookAsClaudePanesDo() {
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 2)
      .applying([signal(.sessionStarted(.resume), at: 10, generation: 2)])
    // No start line to stand after, so the look is all it has: a message waits until the box stood 3 s, the handoff request doesn't.
    XCTAssertEqual(handoffVerdict(codex, at: 20, box: .empty, kind: .handoffRequest).holds, [])
    XCTAssertEqual(handoffVerdict(codex, at: 20, box: .empty, kind: .message).holds, [.firstTurnPending])
    assertHolds(codex, at: 20, box: .notSeen, [.firstTurnPending])
    let drafted = codex.applying([
      signal(.turnStarted(turnID: "t1"), at: 11, generation: 2),
      signal(.turnEnded(TurnEnd(turnID: "t1", replyHead: "ok", replyLength: 2)), at: 12, generation: 2),
    ]).recordingUserInput(at: Clock.at(13), isSubmitKey: false, isTextEdit: true)
    assertHolds(drafted, at: 20, box: .empty, [])
    assertHolds(drafted, at: 20, box: .notSeen, [.userTyping])
    // CX8's review, F1: the rotation's last look asks the verdict's own rule. Before, it held what the verdict let go, and the rotation stopped there.
    XCTAssertNil(drafted.unsentInput(now: Clock.at(20), seen: ClaudeBoxLook(box: .empty, at: Clock.at(19.9))))
    XCTAssertEqual(drafted.unsentInput(now: Clock.at(20), seen: ClaudeBoxLook(box: .notSeen, at: Clock.at(19.9))), .draft)
  }
}
