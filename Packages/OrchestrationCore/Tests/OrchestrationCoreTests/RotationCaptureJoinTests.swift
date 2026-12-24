import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// The join of two lanes that each closed an install blocker, tested together (lane-rot4b's matrix). Lane-rot4
/// keeps a `Stop`'s whole reply and takes the handoff at the request's CONFIRMED turn end, never an earlier one at
/// a later end (`RotationTurnWatch`). Lane-cl4 reads a line with an `agent_id` as a sub-agent's, holds a rotation
/// while the session has teammates, and looks before it retires the lead: anything its main chain did after the
/// answered turn end rolls the run back (`AgentPaneSignals.turnSettle(now:since:)`).
///
/// One lead's pane, on a clock the test moves. Each hook line goes through the helper's own projection and the
/// kept-reply store; the pane's real fold decides which `Stop` passes on and when; the real turn watch answers;
/// the real look judges. The transcript is there, and gets a `turn_duration` only when the test writes one.
final class RotationCaptureJoinTests: XCTestCase {
  private static let nonce = "0123456789abcdef"
  private static var teammate: [String: Any] { ["id": "t00000001", "type": "teammate", "status": "running", "description": "lane 2"] }
  private static let teammateAgent = "fake-teammate-0002"
  /// What a teammate's idle notice leaves in the lead's transcript (V1n 9c): a user record with the running
  /// prompt's id, and no hook line.
  private static let idleNotice =
    "Another Claude session sent a message:\n<teammate-message teammate_id=\"lane-2\">{\"type\":\"idle_notification\"}</teammate-message>"

  private var panes: [JoinPane] = []

  override func tearDown() {
    panes.forEach { $0.remove() }
    panes = []
    super.tearDown()
  }

  // MARK: Fixtures

  /// A handoff of about 2.6 KB, each line numbered: one that is whole holds its last numbered line.
  private static func handoff(_ goal: String) -> String {
    ([RotationTemplates.handoffBegin(nonce), goal]
      + (1...40).map { "Next \($0): a line of the handoff that is long enough to matter." }
      + ["STATUS: working", RotationTemplates.handoffEnd(nonce)]).joined(separator: "\n")
  }

  private static let first = handoff("Goal: the plan before the teammate's report.")
  private static let updated = handoff("Goal: the plan with the teammate's report.")

  private final class JoinPane {
    let folder: URL
    let layout: AgentDataLayout
    let agentID = AgentID()
    /// The past: the pane reads a transcript made after its launch from the start.
    let base = Date().addingTimeInterval(-600)
    let watch: RotationTurnWatch
    private let spool: URL
    private let transcript: URL
    private var signals: AgentPaneSignals

    var agent: AgentRef { AgentRef(agentID: agentID, generation: .first) }

    init() throws {
      folder = URL(fileURLWithPath: "/private/tmp/commandos-rot4b-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      layout = try AgentDataLayout(dataFolder: folder.appendingPathComponent("data", isDirectory: true))
      try layout.makeAgentFolders(agentID)
      spool = folder.appendingPathComponent("signals.jsonl")
      transcript = folder.appendingPathComponent("transcript.jsonl")
      try Data().write(to: spool)
      try Data("{\"type\":\"summary\"}\n".utf8).write(to: transcript)
      watch = RotationTurnWatch(replies: LayoutCapturedReplies(layout: layout))
      signals = AgentPaneSignals(
        AgentPaneSignals.Configuration(
          agent: agentID.description, generation: 1, subscription: .claudePersonal, spoolPath: spool.path,
          launchedAt: base.addingTimeInterval(-1), launchVersion: "2.1.296", expectsStatusLine: false))
    }

    func remove() {
      try? FileManager.default.removeItem(at: folder)
    }

    var keptFiles: [String] {
      ((try? FileManager.default.contentsOfDirectory(atPath: layout.repliesFolder(agentID).path)) ?? []).sorted()
    }

    private func append(_ bytes: Data, to file: URL) throws {
      let handle = try FileHandle(forWritingTo: file)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: bytes)
    }

    /// One spool line exactly as `commandos-agent hook` writes it from this stdin: the same projection, and the
    /// same store keeping the reply it asks to keep.
    func hook(_ fields: [String: Any], at seconds: TimeInterval) throws {
      var stdin = fields
      stdin["session_id"] = "s1"
      stdin["transcript_path"] = transcript.path
      let replies = ReplyCaptureStore(layout: layout, agent: agentID)
      let line = ClaudeHookProjection.line(
        stdin: try JSONSerialization.data(withJSONObject: stdin), event: fields["hook_event_name"] as? String ?? "",
        agent: agentID.description, generation: 1, at: base.addingTimeInterval(seconds),
        keepReply: { replies.keep($0, generation: .first) })
      try append(line, to: spool)
    }

    /// One main-chain transcript record, stamped as Claude stamps one.
    func record(_ fields: [String: Any], at seconds: TimeInterval) throws {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      var record = fields
      record["isSidechain"] = false
      record["timestamp"] = formatter.string(from: base.addingTimeInterval(seconds))
      try append(try JSONSerialization.data(withJSONObject: record) + Data("\n".utf8), to: transcript)
    }

    func userRecord(_ text: String, at seconds: TimeInterval) throws {
      try record(["type": "user", "promptId": "req", "message": ["role": "user", "content": text]], at: seconds)
    }

    /// The session's start and the handoff request: its `UserPromptSubmit` and its transcript record.
    func request(nonce: String) throws {
      let prompt = RotationTemplates.handoffRequest(nonce: nonce)
      try hook(["hook_event_name": "SessionStart", "source": "startup"], at: 0)
      try hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": prompt], at: 1)
      try userRecord(prompt, at: 1)
    }

    /// A `Stop` of the request's prompt (or of `promptID`) with `reply`, listing `tasks`.
    func stop(_ reply: String, promptID: String = "req", tasks: [[String: Any]], at seconds: TimeInterval) throws {
      try hook(
        ["hook_event_name": "Stop", "prompt_id": promptID, "last_assistant_message": reply, "stop_hook_active": false,
         "background_tasks": tasks], at: seconds)
    }

    /// The transcript's side of a turn end: its last assistant text, then `turn_duration` 80 ms after `seconds`.
    func transcriptTurnEnd(_ text: String, id: String, at seconds: TimeInterval) throws {
      try record(["type": "assistant", "message": ["id": id, "content": [["type": "text", "text": text]]]], at: seconds - 0.05)
      try record(["type": "system", "subtype": "turn_duration"], at: seconds + 0.08)
    }

    /// One drain at `seconds`, handed to the turn watch as the App hands it on.
    @discardableResult
    func drain(at seconds: TimeInterval) -> [PaneSignalEvent] {
      let step = signals.draining(now: base.addingTimeInterval(seconds))
      signals = step.signals
      watch.feed(step.events, of: agent)
      return step.events
    }

    /// Lane-cl4's look for a written handoff, at `seconds`.
    func look(at seconds: TimeInterval, nonce: String) -> TurnSettle {
      signals.turnSettle(now: base.addingTimeInterval(seconds), since: .reply(nonce: nonce))
    }
  }

  private func pane() throws -> JoinPane {
    let pane = try JoinPane()
    panes.append(pane)
    return pane
  }

  /// A team lead at the handoff request.
  private func paneAtTheRequest() throws -> JoinPane {
    let pane = try pane()
    try pane.request(nonce: Self.nonce)
    return pane
  }

  /// Lane-rot4's answer for the request, or nil when the wait is still open after `seconds` (it is then
  /// cancelled). The kept-reply reads queued so far are done first.
  private func answer(_ pane: JoinPane, within seconds: TimeInterval = 10) async -> SessionRotation.TurnEnd? {
    pane.watch.waitForReplyReads()
    return await Self.end(of: .promptHolding(Self.nonce), pane.watch, agent: pane.agent, within: seconds)
  }

  private nonisolated static func end(
    of turn: TurnSelector, _ watch: RotationTurnWatch, agent: AgentRef, within seconds: TimeInterval
  ) async -> SessionRotation.TurnEnd? {
    let waiting = Task { try await watch.turnEnd(of: agent, turn) }
    let lapse = Task {
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      waiting.cancel()
    }
    defer { lapse.cancel() }
    return try? await waiting.value
  }

  private func turnEnds(in events: [PaneSignalEvent]) -> Int {
    events.filter { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } }.count
  }

  private func stopReplies(in events: [PaneSignalEvent]) -> Int {
    events.filter { if case .stopReply = $0 { true } else { false } }.count
  }

  /// The look's wait, when it says `settling`.
  private func settling(_ settle: TurnSettle) -> TimeInterval? {
    if case .settling(let remaining) = settle { return remaining }
    return nil
  }

  // MARK: J1 — a plain session

  /// ⟲ J1. No teammate; the transcript gets its `turn_duration` 80 ms after the `Stop`, as live. The handoff is
  /// taken once, whole, and the look settles at once — also a minute later, after Claude's idle notice, and a
  /// second ask gets the same handoff. End to end, with no transcript:
  /// `RotationFakeCLITests.testRotateNowHandsOffToAFreshSessionAndRetiresThePredecessor`.
  func testAPlainSessionsHandoffIsTakenOnceAndTheLookSettles() async throws {
    let pane = try paneAtTheRequest()
    try pane.record(["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": Self.first]]]], at: 19.9)
    try pane.stop(Self.first, tasks: [], at: 20)
    try pane.record(["type": "system", "subtype": "turn_duration"], at: 20.08)
    let events = pane.drain(at: 20.3)

    XCTAssertEqual(turnEnds(in: events), 1, "turn_duration confirmed the Stop")
    XCTAssertEqual(pane.look(at: 20.3, nonce: Self.nonce), .settled)
    let taken = await answer(pane)
    XCTAssertEqual(taken, .finished(Self.first))
    XCTAssertEqual(pane.keptFiles, [], "the kept reply was read and removed")

    try pane.hook(["hook_event_name": "Notification", "notification_type": "idle_prompt", "prompt_id": "req"], at: 80)
    pane.drain(at: 80.3)
    XCTAssertEqual(pane.look(at: 80.3, nonce: Self.nonce), .settled, "Claude's idle notice is no activity")
    let again = await answer(pane)
    XCTAssertEqual(again, .finished(Self.first), "one request, one answer")
  }

  // MARK: J6 — read at the Stop line, looked at once the Stop is applied

  /// ⟲ J6. A team session: no `turn_duration` ever, so the handoff's `Stop` waits its 10 s. Lane-rot4 reads the
  /// kept reply at the `Stop` LINE — and does not answer; lane-cl4's look reads that waiting `Stop` as the
  /// answered one still settling, never as activity. A teammate's tool line inside the wait changes neither. Once
  /// the `Stop` is applied the watch answers and the look settles: a normal written rotation does not roll back
  /// at its first look.
  func testTheLookWaitsOutAHandoffStopWhoseReplyIsAlreadyRead() async throws {
    let pane = try paneAtTheRequest()
    try pane.stop(Self.first, tasks: [Self.teammate], at: 20)
    let atTheLine = pane.drain(at: 20.3)
    pane.watch.waitForReplyReads()

    XCTAssertEqual(pane.keptFiles, [], "read at its Stop line")
    XCTAssertEqual(stopReplies(in: atTheLine), 1)
    XCTAssertEqual(turnEnds(in: atTheLine), 0, "the Stop still waits")
    let early = await answer(pane, within: 0.3)
    XCTAssertNil(early, "never answered before the Stop is applied")
    let remaining = try XCTUnwrap(settling(pane.look(at: 20.3, nonce: Self.nonce)), "\(pane.look(at: 20.3, nonce: Self.nonce))")
    XCTAssertEqual(remaining, 9.7, accuracy: 0.01)

    try pane.hook(
      ["hook_event_name": "PreToolUse", "prompt_id": "req", "tool_name": "Bash", "agent_id": Self.teammateAgent, "agent_type": "lane-x"],
      at: 21)
    XCTAssertEqual(turnEnds(in: pane.drain(at: 21.3)), 0)
    XCTAssertNotNil(settling(pane.look(at: 21.3, nonce: Self.nonce)), "a teammate's line is no activity of the lead")

    let afterTheWait = pane.drain(at: 30.5)
    XCTAssertEqual(turnEnds(in: afterTheWait), 1)
    let taken = await answer(pane)
    XCTAssertEqual(taken, .finished(Self.first))
    XCTAssertEqual(pane.look(at: 30.5, nonce: Self.nonce), .settled)
  }

  // MARK: J3 — an idle-notice turn inside the wait

  /// ⟲ J3 (V1n 9c). The handoff's `Stop`; the teammate's idle notice lands — a user record with the same prompt
  /// id, no `UserPromptSubmit` — and the lead's second `Stop` comes 2.83 s after the first, with a plain reply.
  /// Both lanes refuse the earlier handoff: the watch answers `wentOnAfterItsReply` at the turn's one confirmed
  /// end (the run goes back as for a turn Claude started on its own), and the look says activity before and after
  /// it. Neither "peer-ok" nor the stale handoff is handed over. The two-in-a-row hold:
  /// `TeamLeadHandoffRetryTests.testATeamLeadThatGoesOnAfterItsHandoffTwiceHoldsUntilTryAgain` (SessionRotation).
  func testAnIdleNoticeTurnInsideTheWaitIsNoHandoffForTheWatchAndActivityForTheLook() async throws {
    let pane = try paneAtTheRequest()
    try pane.stop(Self.first, tasks: [Self.teammate], at: 20)
    pane.drain(at: 20.3)
    try pane.userRecord(Self.idleNotice, at: 22.5)
    try pane.stop("peer-ok", tasks: [Self.teammate], at: 22.83)
    let atTheSecondStop = pane.drain(at: 23)

    XCTAssertEqual(turnEnds(in: atTheSecondStop), 0, "the second Stop waits in the first one's place")
    let early = await answer(pane, within: 0.3)
    XCTAssertNil(early, "no turn end is confirmed yet")
    XCTAssertEqual(pane.look(at: 23, nonce: Self.nonce), .activitySinceHandoff, "a Stop waits that is not the answered one")

    let afterTheWait = pane.drain(at: 33)
    XCTAssertEqual(turnEnds(in: afterTheWait), 1, "the prompt's one turn end: its last Stop")
    let end = await answer(pane)
    XCTAssertEqual(end, .wentOnAfterItsReply)
    XCTAssertEqual(pane.look(at: 33, nonce: Self.nonce), .activitySinceHandoff, "no applied turn end holds the handoff")
    XCTAssertEqual(pane.keptFiles, [], "the stale handoff's file is gone")
  }

  // MARK: J4 — the lead's main chain goes on after the answered end

  /// ⟲ J4, on the pane. The idle notice's record lands INSIDE the answered `Stop`'s 10 s, and the lead's reply to
  /// it takes longer than what is left of them. Since cl5a (V1n delta 5) the record says the turn goes on: the
  /// notice turn runs under the request's own prompt id, so the handoff's `Stop` never lapses into a turn end, and
  /// no stale handoff is ever taken. The look says activity while the lead writes, while its second `Stop` waits, and
  /// after that one passed; the watch answers at that one confirmed end, `wentOnAfterItsReply` — the same words for
  /// the run ("This session kept working after its handoff.") as the look's. Before cl5a the handoff was taken at the
  /// lapse and only the look rolled the run back. End to end:
  /// `RotationCaptureJoinFakeCLITests.testATurnThatCameAndWentAfterALongHandoffIsNeverRetired`.
  func testAnIdleNoticeAfterTheAnsweredEndIsCaughtByTheLookNotTheWatch() async throws {
    let pane = try paneAtTheRequest()
    try pane.stop(Self.first, tasks: [Self.teammate], at: 20)
    pane.drain(at: 20.3)
    try pane.userRecord(Self.idleNotice, at: 26.53)
    XCTAssertEqual(turnEnds(in: pane.drain(at: 27)), 0, "the record says the waiting Stop's turn goes on")
    XCTAssertEqual(turnEnds(in: pane.drain(at: 30.5)), 0, "so the handoff's Stop never lapses into a turn end")

    let early = await answer(pane, within: 0.3)
    XCTAssertNil(early, "no stale handoff is taken")
    XCTAssertEqual(pane.look(at: 30.5, nonce: Self.nonce), .activitySinceHandoff, "the lead is writing its reply to the notice")

    try pane.stop("peer-ok", tasks: [Self.teammate], at: 41)
    pane.drain(at: 41.3)
    XCTAssertEqual(pane.look(at: 41.3, nonce: Self.nonce), .activitySinceHandoff, "its second Stop waits")
    XCTAssertEqual(turnEnds(in: pane.drain(at: 51.5)), 1, "the prompt's one turn end: its last Stop")
    XCTAssertEqual(pane.look(at: 51.5, nonce: Self.nonce), .activitySinceHandoff, "the notice's turn came and went")
    let end = await answer(pane)
    XCTAssertEqual(end, .wentOnAfterItsReply, "neither the stale handoff nor \"peer-ok\" is handed over")
  }

  // MARK: J5 — an updated handoff under the same nonce

  /// ⟲ J5 (a): the lead writes its handoff, takes in the teammate's report inside the wait, and ends the turn with
  /// an UPDATED handoff under the same nonce. The first `Stop` is dropped (the prompt went on) and never applied,
  /// so both lanes name the same end: lane-rot4 takes the end's OWN reply — the newer handoff — and lane-cl4's
  /// first applied end that holds the nonce is that same end. The look waits it out, then settles. The NEWER
  /// handoff is used.
  func testAnUpdatedHandoffInsideTheWaitIsTheOneTakenAndTheLookSettlesOnIt() async throws {
    let pane = try paneAtTheRequest()
    try pane.stop(Self.first, tasks: [Self.teammate], at: 20)
    pane.drain(at: 20.3)
    try pane.userRecord(Self.idleNotice, at: 22.5)
    try pane.stop(Self.updated, tasks: [Self.teammate], at: 22.83)
    XCTAssertEqual(turnEnds(in: pane.drain(at: 23)), 0)

    let early = await answer(pane, within: 0.3)
    XCTAssertNil(early)
    let remaining = try XCTUnwrap(settling(pane.look(at: 23, nonce: Self.nonce)), "\(pane.look(at: 23, nonce: Self.nonce))")
    XCTAssertEqual(remaining, 9.83, accuracy: 0.01, "the waiting Stop holds the nonce, and no applied end does")

    XCTAssertEqual(turnEnds(in: pane.drain(at: 33)), 1)
    let taken = await answer(pane)
    XCTAssertEqual(taken, .finished(Self.updated), "the end's own handoff, never the earlier one")
    XCTAssertEqual(pane.look(at: 33, nonce: Self.nonce), .settled)
    XCTAssertEqual(pane.keptFiles, [], "both kept replies were read")
  }

  /// ⟲ J5 (b): the same updated handoff, but AFTER the first `Stop` passed and its handoff was taken. Lane-rot4
  /// keeps its one answer (the older handoff); lane-cl4's look reads the second end as activity — the FIRST end
  /// with the nonce is the answered one — while that `Stop` waits and after it passed. So the run rolls back
  /// before the cutover (`keptWorkingAfterHandoff`, bounded by the own-turn hold), and the older handoff is never used
  /// for one. End to end: `RotationCaptureJoinFakeCLITests.testAnUpdatedHandoffAfterTheAnsweredEndRollsTheRunBack`.
  func testAnUpdatedHandoffAfterTheAnsweredEndIsActivityAndNeverReplacesTheAnswer() async throws {
    let pane = try paneAtTheRequest()
    try pane.stop(Self.first, tasks: [Self.teammate], at: 20)
    pane.drain(at: 20.3)
    pane.drain(at: 30.5)
    let taken = await answer(pane)
    XCTAssertEqual(taken, .finished(Self.first))
    XCTAssertEqual(pane.look(at: 30.5, nonce: Self.nonce), .settled, "the first look passes")

    try pane.userRecord(Self.idleNotice, at: 34)
    try pane.stop(Self.updated, tasks: [Self.teammate], at: 35)
    XCTAssertEqual(turnEnds(in: pane.drain(at: 35.3)), 0)
    XCTAssertEqual(pane.look(at: 35.3, nonce: Self.nonce), .activitySinceHandoff, "a waiting Stop that repeats the nonce is not the answered one")
    XCTAssertEqual(turnEnds(in: pane.drain(at: 45.5)), 1)
    XCTAssertEqual(pane.look(at: 45.5, nonce: Self.nonce), .activitySinceHandoff, "a later end that repeats the nonce is activity")

    let again = await answer(pane)
    XCTAssertEqual(again, .finished(Self.first), "the watch never swaps an answer it gave")
    XCTAssertEqual(pane.keptFiles, [], "the updated handoff's file was read too, and removed")
  }

  // MARK: The handoff's Stop line lost (review-rot4b LOW-1)

  /// ⟲ review-rot4b's probe, turned right. A plain session whose handoff `Stop` LINE was lost (the helper's
  /// deadline): its turn is in the transcript, `turn_duration` and all, and no `Stop` of its prompt is known. The
  /// transcript's turn counts as over only once a later turn has begun — a finished background task's, or a typed
  /// prompt's — and by then the agent went on: that handoff is stale and is NEVER taken (`wentOnAfterItsReply`;
  /// the run goes back to the safe point). The look could not have stopped the run: when the later turn ends on
  /// an UPDATED handoff under the same nonce, the look takes THAT end for the answered one and says settled.
  func testAHandoffWhoseStopLineWasLostIsNeverTakenOnceALaterTurnBegan() async throws {
    let notice = "<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n<summary>done</summary>\n</task-notification>"
    for isTaskNotification in [true, false] {
      let pane = try paneAtTheRequest()
      try pane.transcriptTurnEnd(Self.first, id: "m1", at: 20)
      XCTAssertEqual(turnEnds(in: pane.drain(at: 20.3)), 0, "no Stop line was ever written")
      let before = await answer(pane, within: 0.3)
      XCTAssertNil(before, "no Stop of the prompt is known, and no later turn began")

      let prompt = isTaskNotification ? notice : "what is left to do?"
      try pane.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "n1", "prompt": prompt], at: 20.7)
      var record: [String: Any] = ["type": "user", "promptId": "n1", "message": ["role": "user", "content": prompt]]
      if isTaskNotification { record.merge(["turnOrigin": "task_notification", "origin": ["kind": "task-notification"]]) { $1 } }
      try pane.record(record, at: 20.72)
      pane.drain(at: 20.9)
      let taken = await answer(pane)
      XCTAssertEqual(taken, .wentOnAfterItsReply, "a later turn began (a task notification: \(isTaskNotification)): the handoff is stale")
      XCTAssertNotEqual(pane.look(at: 20.9, nonce: Self.nonce), .settled, "the later turn runs")

      // The later turn ends on an updated handoff under the same nonce: the look places THAT end.
      try pane.stop(Self.updated, promptID: "n1", tasks: [], at: 23.1)
      try pane.transcriptTurnEnd(Self.updated, id: "m2", at: 23.1)
      XCTAssertEqual(turnEnds(in: pane.drain(at: 23.4)), 1)
      XCTAssertEqual(
        pane.look(at: 23.4, nonce: Self.nonce), .settled,
        "the look alone would pass: the first end that holds the nonce is the later turn's")
      let again = await answer(pane)
      XCTAssertEqual(again, .wentOnAfterItsReply, "neither handoff is handed over for this request")
    }
  }

  /// ⟲ The plain case: the handoff's `Stop` line lost, and NO later turn. Nothing says the request's turn is over
  /// but a `turn_duration` that may be a deferred one, so the watch gives no answer — not at once, and not after
  /// Claude's idle notice a minute later, which starts no turn. The wait stays open for the coordinator's own
  /// deadline ("no handoff"); nothing is ever taken on a guess.
  func testAPlainSessionWhoseStopLineWasLostGetsNoAnswerWithoutALaterTurn() async throws {
    let pane = try paneAtTheRequest()
    try pane.transcriptTurnEnd(Self.first, id: "m1", at: 20)
    let events = pane.drain(at: 20.3)
    XCTAssertTrue(events.contains { if case .turn = $0 { true } else { false } }, "the transcript's turn is there")
    XCTAssertEqual(turnEnds(in: events), 0, "no Stop line was ever written")
    let early = await answer(pane, within: 0.3)
    XCTAssertNil(early)

    try pane.hook(["hook_event_name": "Notification", "notification_type": "idle_prompt", "prompt_id": "req"], at: 80)
    pane.drain(at: 80.3)
    let later = await answer(pane, within: 0.3)
    XCTAssertNil(later, "an idle notice is no later turn")
  }

  // MARK: A Stop line with an agent id

  /// ⟲ The order of the two lanes' lines in the pane's fold. Claude 2.1.296 sends no `Stop` for a sub-agent; if a
  /// line with an `agent_id` ever comes, it is never handed on as a rotation reply — though it quotes the lead's
  /// handoff, markers and all — and the helper keeps no reply for it (review-rot4b). The watch answers nothing
  /// for it, and it is no turn end for the look. The lead's own `Stop` then answers with the lead's handoff.
  func testAStopLineWithAnAgentIDThatQuotesTheHandoffIsNeverTheLeadsReply() async throws {
    let pane = try paneAtTheRequest()
    let quoted = Self.handoff("Goal: what the teammate thinks the lead should hand over.")
    try pane.hook(
      ["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": quoted, "stop_hook_active": false,
       "background_tasks": [], "agent_id": Self.teammateAgent, "agent_type": "lane-x"], at: 10)
    XCTAssertEqual(pane.keptFiles, [], "the helper keeps no reply of a line with an agent id: no one would read it")
    // And one whose reply is whole on its line: a rotation reply by its text alone, for a line of the pane's own.
    let short = [RotationTemplates.handoffBegin(Self.nonce), "Next: one step.", "STATUS: working", RotationTemplates.handoffEnd(Self.nonce)]
      .joined(separator: "\n")
    try pane.hook(
      ["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": short, "stop_hook_active": false,
       "background_tasks": [], "agent_id": Self.teammateAgent, "agent_type": "lane-x"], at: 10.1)
    let atTheTeammatesStop = pane.drain(at: 10.3)

    XCTAssertEqual(stopReplies(in: atTheTeammatesStop), 0, "a line with an agent id is no reply of the pane")
    XCTAssertEqual(turnEnds(in: atTheTeammatesStop), 0)
    let early = await answer(pane, within: 0.3)
    XCTAssertNil(early)

    try pane.stop(Self.first, tasks: [Self.teammate], at: 20)
    pane.drain(at: 20.3)
    XCTAssertNotNil(settling(pane.look(at: 20.3, nonce: Self.nonce)), "the line with an agent id was no turn end of the lead")
    pane.drain(at: 30.5)
    let taken = await answer(pane)
    XCTAssertEqual(taken, .finished(Self.first))
    XCTAssertEqual(pane.look(at: 30.5, nonce: Self.nonce), .settled)
  }
}

/// The same join end to end over fake CLIs on real PTYs (the F3 harness): a lead whose `Stop`s list one teammate,
/// whose handoff runs past 1 KB, and whose rotation the owner lets through with Rotate Anyway.
final class RotationCaptureJoinFakeCLITests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private var handoffNonce: String { RotationFakeCLIHarness.nonces[0] }
  private var readinessNonce: String { RotationFakeCLIHarness.nonces[1] }
  private let live = SessionDependents(teammates: 1)
  private static var teammate: [String: Any] { ["id": "t00000001", "type": "teammate", "status": "running", "description": "lane 2"] }
  private static let teammateAgent = "fake-teammate-0002"

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  // MARK: Fixtures

  private var keptFiles: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: harness.layout.repliesFolder(harness.agentID).path)) ?? []
  }

  /// A handoff of about 2.6 KB, each line numbered: a kickoff that got it whole holds its last numbered line.
  private func handoff(_ goal: String) -> String {
    ([RotationTemplates.handoffBegin(handoffNonce), goal]
      + (1...40).map { "Next \($0): a line of the handoff that is long enough to matter." }
      + ["STATUS: done", RotationTemplates.handoffEnd(handoffNonce)]).joined(separator: "\n")
  }

  private func stop(_ promptID: String, _ reply: String, generation: UInt64 = 1, tasks: [[String: Any]]) throws -> String {
    try harness.hook(
      ["hook_event_name": "Stop", "prompt_id": promptID, "last_assistant_message": reply, "stop_hook_active": false,
       "background_tasks": tasks], generation: generation)
  }

  /// The lead: its first turn started a teammate, whose first tool line comes inside that turn (an agent first
  /// seen after the `Stop` that lists it would count on top of the list); the handoff request's turn ends with
  /// `reply`, the teammate still listed.
  private func writeLead(handoff reply: String) throws {
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 1),
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "start lane 2"], generation: 1),
        try harness.hook(
          ["hook_event_name": "PreToolUse", "prompt_id": "p1", "tool_name": "Read", "agent_id": Self.teammateAgent, "agent_type": "lane-x"],
          generation: 1),
        try stop("p1", "Lane 2 started.", tasks: [Self.teammate]),
      ].joined(), to: "a-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: handoffNonce)],
        generation: 1),
      to: "a-enter1.lines")
    try harness.write(try stop("req", reply, tasks: [Self.teammate]), to: "a-enter1-reply.lines")
  }

  private func writeSuccessorStart() throws {
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
  }

  private func readyStop() throws -> String {
    try stop("kick", RotationTemplates.readyLine(readinessNonce), generation: 2, tasks: [])
  }

  /// Starts the lead and waits until its first `Stop` listed the teammate.
  private func startLead() async throws {
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let isListed = await harness.tick(
      until: { self.harness.pane(of: self.harness.predecessor)?.monitor.current.signals.machine.dependents == self.live }, within: 20)
    XCTAssertTrue(isListed, "the lead's Stop listed its teammate")
  }

  /// Ticks with `settings` every 50 ms until `condition` holds, up to `seconds`.
  private func tick(settings: RotationTrigger, until condition: () async -> Bool, within seconds: TimeInterval) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      await harness.tick(settings: settings)
      if await condition() { return true }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return await condition()
  }

  /// One line as the helper writes it now, appended to a spool the fake CLI already writes.
  private func append(_ line: String, to name: String) throws {
    let stamp = String(format: "%.3f", Date().timeIntervalSince1970)
    let handle = try FileHandle(forWritingTo: harness.file(name))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(line.replacingOccurrences(of: "\"at\":1,", with: "\"at\":\(stamp),").utf8))
  }

  /// The lead's spool lines of `event` for prompt `promptID`, as JSON objects.
  private func spoolLines(_ event: String, promptID: String) -> [[String: Any]] {
    harness.read("a.jsonl").split(separator: "\n").compactMap { line in
      guard let fields = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        fields["event"] as? String == event, fields["prompt_id"] as? String == promptID
      else { return nil }
      return fields
    }
  }

  // MARK: J2 — the path install blocker 2 is about

  /// ⟲ J2. A team lead: its `Stop`s list one teammate, and its transcript never gets a `turn_duration`. An
  /// AUTOMATIC trigger (the turn budget) holds on the banner and types nothing. Rotate Anyway is the owner's word.
  /// The lead writes a handoff longer than 1 KB: the helper keeps the reply and names the file on the same `Stop`
  /// line that lists the teammate; that `Stop` waits its 10 s and passes; the handoff is taken at that confirmed
  /// end; both looks pass (the teammate is the one the owner passed, and nothing came after the handoff); the
  /// fresh session starts with the WHOLE handoff, and the lead is retired.
  func testAHeldTeamLeadRotatesAfterRotateAnywayWithItsWholeLongHandoff() async throws {
    let handoff = handoff("Goal: run the lanes.")
    XCTAssertGreaterThan(handoff.utf8.count, 2 * SignalSpool.replyHeadBytes)
    try writeLead(handoff: handoff)
    try writeSuccessorStart()
    try harness.write(try readyStop(), to: "b-after-start.lines")
    XCTAssertEqual(keptFiles.count, 1, "the helper kept the long handoff")
    try await startLead()
    // The session's first turn ended before its transcript is there, so only the request's Stop waits.
    try harness.write("{\"type\":\"summary\"}\n", to: "transcript-1.jsonl")

    let budget = RotationTrigger(budgetTurns: 1, minimumNotice: 0)
    let didHold = await tick(settings: budget, until: { self.harness.statuses.last?.wait == .subAgentsRunning(self.live) }, within: 20)
    XCTAssertTrue(didHold, "status: \(String(describing: harness.statuses.last))")
    XCTAssertEqual(harness.statuses.last?.phase, .pending)
    XCTAssertEqual(harness.statuses.last?.reason, .budget, "an automatic trigger")
    let didStart = await tick(settings: budget, until: { await self.harness.hasPhase(.requestingHandoff) }, within: 1.5)
    XCTAssertFalse(didStart, "an automatic rotation started over a live teammate")
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing is typed before the owner's word")

    let asked = Date()
    await harness.tick(owner: .rotateAnyway, settings: budget)
    // The trigger's own settings until the run has begun; the plain ones after, so the fresh session's first
    // turn is no budget of its own.
    let didBegin = await tick(settings: budget, until: { await self.harness.hasPhase(.requestingHandoff) }, within: 20)
    XCTAssertTrue(didBegin, "status: \(String(describing: harness.statuses.last))")
    let didRotate = await harness.tick(until: { self.harness.statuses.contains { $0.phase == .rotated } }, within: 60)

    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRotate, "phases: \(phases); writes: \(harness.writeOutcomes); status: \(String(describing: harness.statuses.last))")
    XCTAssertEqual(
      phases.filter { $0 != .awaitingSafePoint && $0 != .pending },
      [.requestingHandoff, .spinningUp, .seeding, .awaitingReady, .paused, .cutover, .retiring, .rotated],
      "one try, no rollback: both looks passed")
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, [])
    XCTAssertEqual(harness.writeOutcomes.count, 1, "\(harness.writeOutcomes)")
    XCTAssertGreaterThan(Date().timeIntervalSince(asked), 10, "the handoff's Stop waited for word of its turn's end: none came")
    XCTAssertEqual(harness.read("transcript-1.jsonl"), "{\"type\":\"summary\"}\n", "no turn_duration, ever")

    // The joined Stop line: the kept reply's file and the teammate, both.
    let handoffStop = try XCTUnwrap(spoolLines("Stop", promptID: "req").first)
    XCTAssertNotNil(handoffStop["reply_file"], "\(handoffStop.keys.sorted())")
    XCTAssertEqual(handoffStop["background_teammates"] as? Int, 1, "\(handoffStop.keys.sorted())")
    XCTAssertEqual(handoffStop["reply_length"] as? Int, handoff.utf8.count)

    XCTAssertEqual(harness.kickoffs.count, 1)
    let kickoff = try XCTUnwrap(harness.kickoffs.first)
    XCTAssertTrue(kickoff.contains("Goal: run the lanes."), kickoff)
    XCTAssertTrue(kickoff.contains("Next 40: a line of the handoff that is long enough to matter."), "the whole handoff, past its first 1 KB")
    XCTAssertTrue(kickoff.contains("STATUS: done"), "the handoff's end is in the kickoff too")
    XCTAssertEqual(harness.adopted, 1)
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, harness.successor.generation)
    XCTAssertNotNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit, "the lead was retired")
    harness.turnWatch.waitForReplyReads()
    XCTAssertEqual(keptFiles, [], "the kept handoff was taken")
    let request = RotationTemplates.handoffRequest(nonce: handoffNonce)
    XCTAssertEqual(harness.read("a-stdin.log"), "\u{1B}[200~" + request + "\u{1B}[201~" + "\r", "the request was typed once")
  }

  // MARK: J4 and J5 (b) — the lead goes on after its handoff was taken

  /// Rotate Now on the team lead (the banner asks; Rotate Anyway), up to the fresh session's start. Then `line`
  /// lands in the lead's spool, and the fresh session confirms the handoff. No transcript here: a `Stop` passes as
  /// it is read.
  private func rotateNow(handoff: String, thenLine line: String) async throws {
    try writeLead(handoff: handoff)
    try writeSuccessorStart()
    try await startLead()
    await harness.tick(owner: .rotateNow)
    XCTAssertEqual(harness.statuses.last?.wait, .subAgentsRunning(live), "Rotate Now asks first")
    await harness.tick(owner: .rotateAnyway)
    let didStart = await harness.tick(until: { await self.harness.hasPhase(.awaitingReady) }, within: 40)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didStart, "phases: \(phases); writes: \(harness.writeOutcomes); status: \(String(describing: harness.statuses.last))")
    XCTAssertEqual(harness.kickoffs.count, 1, "the long handoff was taken, and a fresh session started with it")
    XCTAssertTrue(harness.kickoffs.first?.contains("Next 40: a line of the handoff") ?? false, "whole")

    try append(line, to: "a.jsonl")
    try append(try readyStop(), to: "b.jsonl")
  }

  /// The run went back before its cutover: the lead lives and keeps its cell, the fresh session that got the
  /// handoff is ended, and the journal names an own-turn rollback — no failure, and no one typed.
  private func assertRolledBackWithTheLeadAlive(file: StaticString = #filePath, line: UInt = #line) async throws {
    let didRollBack = await harness.tickUntilRolledBack()
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRollBack, "phases: \(phases); status: \(String(describing: harness.statuses.last))", file: file, line: line)
    XCTAssertTrue(phases.contains(.paused), "the run reached its last look: \(phases)", file: file, line: line)
    XCTAssertFalse(phases.contains(.cutover) || phases.contains(.rotated), "\(phases)", file: file, line: line)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, [RotationRollback.keptWorkingAfterHandoff.description], file: file, line: line)
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, harness.predecessor.generation, "the handoff was not used", file: file, line: line)
    XCTAssertEqual(harness.adopted, 0, file: file, line: line)
    let lead = try XCTUnwrap(harness.pane(of: harness.predecessor), file: file, line: line)
    XCTAssertNil(lead.pane.activity.snapshot().exit, "the lead's process lives", file: file, line: line)
    let fresh = try XCTUnwrap(harness.pane(of: harness.successor), file: file, line: line)
    for _ in 0..<100 where fresh.pane.activity.snapshot().exit == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
    XCTAssertNotNil(fresh.pane.activity.snapshot().exit, "the fresh session was ended", file: file, line: line)
    harness.turnWatch.waitForReplyReads()
    XCTAssertEqual(keptFiles, [], "no kept reply is left behind", file: file, line: line)
  }

  /// ⟲ J4. The long handoff is taken at its `Stop` (its kept file) and a fresh session starts. Before the cutover
  /// a teammate's idle notice starts a short turn of the lead that also ENDS: a second `Stop` of the same prompt,
  /// no `UserPromptSubmit`, a plain reply. No turn is open at the last look, yet what the teammate reported is in
  /// no handoff: the look rolls the run back, the lead is not retired, and the old handoff is not used.
  func testATurnThatCameAndWentAfterALongHandoffIsNeverRetired() async throws {
    try await rotateNow(
      handoff: handoff("Goal: the plan before the teammate's report."),
      thenLine: try stop("req", "Noted: lane 2 is idle.", tasks: [Self.teammate]))

    try await assertRolledBackWithTheLeadAlive()
    let lead = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertEqual(lead.monitor.current.signals.machine.turnSettle(now: Date()), .settled, "no turn is open")
  }

  /// ⟲ J5 (b). The same, but the later turn ends with an UPDATED handoff under the same nonce. The run already
  /// holds the older one; the look reads the later end as activity (the first end with the nonce is the answered
  /// one), so the run rolls back and the older handoff is never used for a cutover. The updated reply's kept file
  /// is read and removed, never handed over.
  func testAnUpdatedHandoffAfterTheAnsweredEndRollsTheRunBack() async throws {
    try await rotateNow(
      handoff: handoff("Goal: the plan before the teammate's report."),
      thenLine: try stop("req", handoff("Goal: the plan with the teammate's report."), tasks: [Self.teammate]))

    try await assertRolledBackWithTheLeadAlive()
    XCTAssertEqual(harness.kickoffs.count, 1, "no second fresh session")
    XCTAssertFalse(harness.kickoffs.first?.contains("the plan with the teammate's report") ?? true)
  }
}
