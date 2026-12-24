import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// review-rot4 (addendum H, extended) — the rotation's look at a Claude predecessor. Once a handoff is taken,
/// anything the pane's own main chain does or learns after it makes that handoff stale, and at the rotation its
/// teammates die. A turn can start with NO `UserPromptSubmit` (a teammate's idle notice, V1n rows 72–75: a user
/// record with the previous prompt id, then a second `Stop` of the same prompt) and END again before the look,
/// so no turn is open to see. `AgentPaneSignals.turnSettle(now:since:)` answers `activitySinceHandoff` for any
/// main-chain signal newer than the handoff's answered turn end. A sub-agent's hook lines are none.
final class ClaudeHandoffStalenessTests: XCTestCase {
  private static let nonce = "0123456789abcdef"
  private static let teammate = "fake-teammate-0002"
  private var mark: HandoffMark { .reply(nonce: Self.nonce) }
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: Support

  private struct Session {
    let folder: TempFolder
    var signals: AgentPaneSignals
    var transcript: String { folder.path("transcript.jsonl") }

    /// One hook line, as the helper writes it.
    func hook(_ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
      var stdin = fields
      stdin["hook_event_name"] = event
      stdin["session_id"] = "s1"
      stdin["transcript_path"] = transcript
      let line = ClaudeHookProjection.line(
        stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
        at: Clock.at(seconds))
      try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
    }

    /// A main-chain user record with prompt id `req` and no `turnOrigin`: the handoff request's own, or what a
    /// teammate's idle notice leaves (V1n).
    func userRecord(at seconds: TimeInterval, _ text: String) throws {
      try folder.append(
        "transcript.jsonl",
        #"{"type":"user","isSidechain":false,"promptId":"req","timestamp":"\#(transcriptStamp(Clock.at(seconds)))","message":{"role":"user","content":"\#(text)"}}"# + "\n")
    }

    func turnDuration(at seconds: TimeInterval) throws {
      try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(seconds)))
    }

    mutating func drain(at seconds: TimeInterval) {
      signals = signals.draining(now: Clock.at(seconds)).signals
    }

    func look(at seconds: TimeInterval, since handoff: HandoffMark) -> TurnSettle {
      signals.turnSettle(now: Clock.at(seconds), since: handoff)
    }
  }

  private static let handoff = "Corc handoff begin \(nonce)\nNext: wait for lane 2.\nSTATUS: done\nCorc handoff end \(nonce)"

  /// A session whose handoff request was answered at 5 s: its prompt, its `Stop` with the handoff. `isConfirmed`:
  /// the transcript's `turn_duration` came, and the `Stop` was applied.
  private func answered(isConfirmed: Bool = true, provider: Provider = .claude) throws -> Session {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    let subscription = provider == .claude ? Subscription.claudePersonal : Subscription.codexPersonal
    var session = Session(
      folder: folder,
      signals: AgentPaneSignals(
        .init(
          agent: testAgent, generation: 1, subscription: subscription, spoolPath: folder.path("signals.jsonl"),
          launchedAt: Clock.at(0), launchVersion: "2.1.296", expectsStatusLine: false)))
    try session.userRecord(at: 1, "write the handoff")
    try session.hook("SessionStart", at: 0, ["source": "startup"])
    try session.hook("UserPromptSubmit", at: 1, ["prompt_id": "req", "prompt": "write the handoff \(Self.nonce)"])
    try session.hook("Stop", at: 5, ["prompt_id": "req", "last_assistant_message": Self.handoff, "background_tasks": []])
    if isConfirmed { try session.turnDuration(at: 5.1) }
    session.drain(at: 6)
    return session
  }

  // MARK: The pins

  /// ⟲ A plain session with nothing after the handoff's end passes — also a minute later, after Claude's idle
  /// notice. (No regression for the path V1 proved live.)
  func testNothingAfterTheHandoffsEndSettles() throws {
    var session = try answered()
    XCTAssertEqual(session.signals.machine.lastTurnEnd?.replyMarkers, [Self.nonce], "the answered end holds the nonce")
    XCTAssertEqual(session.look(at: 6, since: mark), .settled)

    try session.hook("Notification", at: 65, ["notification_type": "idle_prompt", "prompt_id": "req"])
    session.drain(at: 66)
    XCTAssertEqual(session.look(at: 66, since: mark), .settled)
  }

  /// ⟲ The live shape: an idle-notice turn that starts and ends after the handoff — a user record with the same
  /// prompt id, then a second `Stop` of that prompt, read and passed. No turn is open, so the machine alone
  /// says "settled"; the look rolls back.
  func testAnIdleNoticeTurnThatCameAndWentIsActivity() throws {
    var session = try answered()
    try session.userRecord(at: 7, "the teammate is idle")
    try session.hook("Stop", at: 9.8, ["prompt_id": "req", "last_assistant_message": "Noted: lane 2 is idle.", "background_tasks": []])
    try session.turnDuration(at: 9.9)
    session.drain(at: 10.5)

    XCTAssertEqual(session.signals.machine.lastCleanTurnEndAt, Clock.at(9.8), "the second Stop was read and passed")
    XCTAssertEqual(session.signals.machine.turnSettle(now: Clock.at(10.5)), .settled, "no turn is open")
    XCTAssertEqual(session.look(at: 10.5, since: mark), .activitySinceHandoff)
  }

  /// ⟲ review-H E3, exactly the live shape (V1n 9c: a reply with NO tool): after the handoff's end the idle
  /// notice's user record lands — the same prompt id, no `turnOrigin` — and the lead writes its reply. No hook
  /// line of the lead shows that turn; its record does (cl5a, V1n delta 5): the machine reads the turn open, as the
  /// session's own (`turnRunning`). The record is main-chain activity newer than the handoff's end: the look rolls
  /// back. So it does while that turn's `Stop` waits.
  func testAnIdleNoticesRecordAloneIsActivityWhileTheLeadWritesItsReply() throws {
    var session = try answered()
    try session.folder.append(
      "transcript.jsonl",
      #"{"type":"user","isSidechain":false,"promptId":"req","timestamp":"\#(transcriptStamp(Clock.at(20)))","turnPosition":{"promptIndex":1,"turnIndex":4},"message":{"role":"user","content":"Another Claude session sent a message:\n<teammate-message teammate_id=\"lane-2\">{\"type\":\"idle_notification\"}</teammate-message>"}}"#
        + "\n")
    session.drain(at: 21)

    XCTAssertEqual(session.signals.machine.turnSettle(now: Clock.at(21)), .turnRunning, "its record opens the notice turn")
    XCTAssertTrue(session.signals.machine.isTurnOpen)
    XCTAssertEqual(session.signals.machine.lastCleanTurnEndAt, Clock.at(5), "the handoff's end is still the newest")
    XCTAssertEqual(session.look(at: 21, since: mark), .activitySinceHandoff)

    try session.hook("Stop", at: 22.83, ["prompt_id": "req", "last_assistant_message": "peer-ok", "background_tasks": []])
    session.drain(at: 23)
    XCTAssertEqual(session.signals.machine.lastCleanTurnEndAt, Clock.at(5), "the notice turn's Stop waits")
    XCTAssertEqual(session.look(at: 23, since: mark), .activitySinceHandoff)
  }

  /// ⟲ The same with the second `Stop` still waiting for word of its turn's end: read, not yet applied. The look
  /// rolls back.
  func testASecondStopStillWaitingIsActivity() throws {
    var session = try answered()
    try session.userRecord(at: 7, "the teammate is idle")
    try session.hook("Stop", at: 9.8, ["prompt_id": "req", "last_assistant_message": "Noted: lane 2 is idle.", "background_tasks": []])
    session.drain(at: 10.5)

    XCTAssertEqual(session.signals.machine.lastCleanTurnEndAt, Clock.at(5), "the second Stop still waits")
    XCTAssertEqual(session.signals.machine.turnSettle(now: Clock.at(10.5)), .settled)
    XCTAssertEqual(session.look(at: 10.5, since: mark), .activitySinceHandoff)
  }

  /// ⟲ The control: only a sub-agent's lines after the handoff's end (its tool calls, its failure). They are no
  /// part of the pane's main chain: the look passes.
  func testOnlySubAgentLinesAfterTheHandoffsEndSettle() throws {
    var session = try answered()
    for (event, at) in [("PreToolUse", 7.0), ("PostToolUse", 8.0)] {
      try session.hook(event, at: at, ["prompt_id": "req", "tool_name": "Read", "agent_id": Self.teammate, "agent_type": "lane-x"])
    }
    try session.hook("StopFailure", at: 9, ["prompt_id": "req", "error": "overloaded", "agent_id": Self.teammate])
    session.drain(at: 10)

    XCTAssertEqual(session.signals.machine.subAgents.lastSignalAt, Clock.at(9))
    XCTAssertEqual(session.look(at: 10, since: mark), .settled)
  }

  /// ⟲ A turn in progress after the handoff — the lead's own tool line, no prompt before it — is activity since
  /// the handoff too: the rollback is the own-turn one, which is bounded.
  func testATurnInProgressAfterTheHandoffIsActivity() throws {
    var session = try answered()
    try session.userRecord(at: 7, "the teammate is idle")
    try session.hook("PreToolUse", at: 8, ["prompt_id": "req", "tool_name": "Bash"])
    session.drain(at: 9)

    XCTAssertEqual(session.signals.machine.turnSettle(now: Clock.at(9)), .turnRunning)
    XCTAssertEqual(session.look(at: 9, since: mark), .activitySinceHandoff)
  }

  /// ⟲ A prompt after the handoff's end is activity as well (A9 says "You typed" when it hears the key first).
  func testAPromptAfterTheHandoffsEndIsActivity() throws {
    var session = try answered()
    try session.hook("UserPromptSubmit", at: 8, ["prompt_id": "p9", "prompt": "one more thing"])
    session.drain(at: 9)
    XCTAssertEqual(session.look(at: 9, since: mark), .activitySinceHandoff)
  }

  /// ⟲ A record of the answered turn itself that is read late — stamped before that turn's end — is no news.
  func testALateRecordOfTheAnsweredTurnIsNoActivity() throws {
    var session = try answered()
    try session.userRecord(at: 3, "a record of the handoff turn, read late")
    session.drain(at: 7)
    XCTAssertEqual(session.look(at: 7, since: mark), .settled)
  }

  /// ⟲ The answered `Stop` itself, still waiting for word of its turn's end, is no activity: the look waits it
  /// out, and settles once it lapsed into a clean turn end.
  func testTheAnsweredStopStillWaitingIsWaitedOut() throws {
    var session = try answered(isConfirmed: false)
    XCTAssertEqual(session.signals.machine.state, .working, "the answered Stop still waits")
    guard case .settling(let remaining) = session.look(at: 6, since: mark) else {
      return XCTFail("\(session.look(at: 6, since: mark))")
    }
    XCTAssertEqual(remaining, ClaudeStopConfirmation.confirmSeconds - 1, accuracy: 0.01)

    session.drain(at: 5 + ClaudeStopConfirmation.confirmSeconds + 1)
    XCTAssertEqual(session.look(at: 5 + ClaudeStopConfirmation.confirmSeconds + 1, since: mark), .settled)
  }

  /// ⟲ review-cl4b hole A: in a team session no `turn_duration` comes, so the answered `Stop` waits its 10 s. A
  /// teammate's idle-notice record that lands INSIDE that wait is applied before the `Stop`. It is stamped after
  /// the handoff's end, so it is activity while the `Stop` waits and still activity once the `Stop` passed.
  func testARecordThatLandsInsideTheAnsweredStopsWaitIsActivityOnceThatStopPasses() throws {
    var session = try answered(isConfirmed: false)
    try session.userRecord(at: 6.53, "Another Claude session sent a message: the teammate is idle")
    session.drain(at: 7)
    XCTAssertEqual(session.look(at: 7, since: mark), .activitySinceHandoff, "while the Stop waits")

    let lapsed = 5 + ClaudeStopConfirmation.confirmSeconds + 0.5
    session.drain(at: lapsed)
    XCTAssertEqual(session.signals.machine.lastCleanTurnEndAt, Clock.at(5), "the answered Stop passed, after the record")
    XCTAssertEqual(session.look(at: lapsed, since: mark), .activitySinceHandoff, "the record is newer than the handoff's end")
  }

  /// ⟲ review-cl4b hole B: after the handoff a teammate's report starts a turn, and the lead answers it with an
  /// UPDATED handoff inside the same markers. The answered turn end is the first that holds the nonce: the turn
  /// after it is activity, while its `Stop` waits and once it passed. The run holds the OLD handoff.
  func testALaterTurnEndThatRepeatsTheNonceIsActivity() throws {
    var session = try answered()
    try session.userRecord(at: 7, "the teammate is idle")
    try session.hook("PreToolUse", at: 8, ["prompt_id": "req", "tool_name": "Bash"])
    try session.hook("PostToolUse", at: 9, ["prompt_id": "req", "tool_name": "Bash"])
    let updated = "Corc handoff begin \(Self.nonce)\nNext: lane 2 is DONE, merge it.\nSTATUS: done\nCorc handoff end \(Self.nonce)"
    try session.hook("Stop", at: 9.8, ["prompt_id": "req", "last_assistant_message": updated, "background_tasks": []])
    session.drain(at: 10.5)
    XCTAssertEqual(session.look(at: 10.5, since: mark), .activitySinceHandoff, "the second Stop waits")

    try session.turnDuration(at: 9.9)
    session.drain(at: 11)
    XCTAssertEqual(session.signals.machine.lastCleanTurnEndAt, Clock.at(9.8), "the second Stop passed")
    XCTAssertEqual(session.look(at: 11, since: mark), .activitySinceHandoff, "a whole turn after the captured handoff")
  }

  /// ⟲ The control for hole B: the second `Stop` alone — no record, no tool line between — repeats the nonce and
  /// waits. An applied turn end already holds the nonce, so the one that waits is not the answered one.
  func testAWaitingStopThatRepeatsTheNonceIsNotTheAnsweredOne() throws {
    var session = try answered()
    try session.hook("Stop", at: 9.8, ["prompt_id": "req", "last_assistant_message": Self.handoff, "background_tasks": []])
    session.drain(at: 10.5)
    XCTAssertEqual(session.look(at: 10.5, since: mark), .activitySinceHandoff)
  }

  /// ⟲ A written handoff whose answered turn end can't be found can't be placed: activity (fail closed).
  func testAnAnsweredTurnEndThatCantBeFoundIsActivity() throws {
    let session = try answered()
    XCTAssertEqual(session.look(at: 6, since: .reply(nonce: "fedcba9876543210")), .activitySinceHandoff)
  }

  /// ⟲ A handoff CommandOS built: what the main chain did after it was built is activity; a turn that was open
  /// before it was built only runs (the session's own turn, `turnStillRunning`); nothing since settles.
  func testABuiltHandoffsMarkIsItsTime() throws {
    var session = try answered()
    XCTAssertEqual(session.look(at: 7, since: .built(at: Clock.at(6))), .settled)

    try session.hook("PreToolUse", at: 8, ["prompt_id": "req", "tool_name": "Bash"])
    session.drain(at: 9)
    XCTAssertEqual(session.look(at: 9, since: .built(at: Clock.at(6))), .activitySinceHandoff)
    XCTAssertEqual(session.look(at: 9, since: .built(at: Clock.at(8.5))), .turnRunning, "open before the handoff was built")

    var waiting = try answered()
    try waiting.hook("Stop", at: 9.8, ["prompt_id": "req", "last_assistant_message": "noted", "background_tasks": []])
    waiting.drain(at: 10.5)
    XCTAssertEqual(waiting.look(at: 10.5, since: .built(at: Clock.at(6))), .activitySinceHandoff, "a Stop that still waits")
  }

  /// ⟲ A Codex pane keeps the machine's own answer, whatever the mark.
  func testACodexPaneKeepsTheMachinesAnswer() throws {
    let session = try answered(provider: .codex)
    XCTAssertEqual(session.look(at: 6, since: .reply(nonce: "fedcba9876543210")), session.signals.machine.turnSettle(now: Clock.at(6)))
  }
}
