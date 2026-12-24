import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// V1h delta 1 end to end (Claude Code 2.1.295, `docs/evidence/v1-headless-claude-2026-10-08.md` V2): a
/// background task's completion turn — Claude's own `UserPromptSubmit` with a `<task-notification>`
/// prompt, no key pressed — reaches the rotation as a turn Claude started on its own: through the pane's
/// signals and the fold to the coordinator, which sends the run back to the safe point before its
/// cutover — never "You typed", never a retire. The handoff capture never takes that turn's reply.
final class ClaudeBackgroundTaskRotationTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private let agent = AgentRef(agentID: AgentID(), generation: Generation(rawValue: 2)!)
  private var folders: [URL] = []

  override func tearDown() {
    folders.forEach { try? FileManager.default.removeItem(at: $0) }
    folders = []
    super.tearDown()
  }

  private func event(_ kind: AgentSignal.Kind, at seconds: TimeInterval) -> PaneSignalEvent {
    .signal(AgentSignal(generation: agent.generation.rawValue, at: Self.t0.addingTimeInterval(seconds), kind: kind))
  }

  // MARK: The fold (A9)

  /// ⟲ The completion turn is a turn Claude started on its own — not a prompt someone typed — and its
  /// working time counts.
  func testTheFoldReportsTheCompletionTurnAsStartedOnItsOwn() {
    let step = RotationPaneFold(provider: .claude).applying(
      [
        event(.automaticPrompt(promptID: "p-tn"), at: 0),
        event(.toolStarted(name: "Read"), at: 1),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p-tn", replyHead: "done", replyLength: 4)), at: 2),
      ], lastPromptInputAt: nil)

    XCTAssertEqual(step.activity, [.backgroundTaskTurnStarted])
    XCTAssertEqual(step.fold.work(now: Self.t0.addingTimeInterval(10)).workingTime, 2, accuracy: 0.001)
  }

  /// ⟲ review-cl1b LOW-2: the completion turn's `UserPromptSubmit` line was lost, and its transcript record
  /// stands in: the fold still reports a turn Claude started on its own, and its working time counts.
  func testTheFoldReportsARecordedCompletionTurn() {
    let step = RotationPaneFold(provider: .claude).applying(
      [
        event(.automaticPromptRecorded(promptID: "p-tn"), at: 0),
        event(.toolStarted(name: "Read"), at: 1),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p-tn", replyHead: "done", replyLength: 4)), at: 2),
      ], lastPromptInputAt: nil)

    XCTAssertEqual(step.activity, [.backgroundTaskTurnStarted])
    XCTAssertEqual(step.fold.work(now: Self.t0.addingTimeInterval(10)).workingTime, 2, accuracy: 0.001)
  }

  /// ⟲ The record is read only after that turn's `Stop`: A9 still hears the turn started on its own, but
  /// stamped with the record's time — a run that began after it ignores it (review-cl1b LOW-f) — and no
  /// turn stays open: the working time is the owner's turn alone, however long after.
  func testALateRecordedCompletionTurnLeavesNoTurnOpen() {
    let step = RotationPaneFold(provider: .claude).applying(
      [
        event(.promptSubmitted(promptID: "p0", markers: []), at: 0),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p0", replyHead: "started", replyLength: 7)), at: 3),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p-tn", replyHead: "done", replyLength: 4)), at: 8),
        event(.automaticPromptRecorded(promptID: "p-tn"), at: 5),
      ], lastPromptInputAt: nil)

    XCTAssertEqual(
      step.activity, [.turnStarted(prompt: ""), .recorded(.backgroundTaskTurnStarted, at: Self.t0.addingTimeInterval(5))])
    XCTAssertEqual(step.fold.work(now: Self.t0.addingTimeInterval(60)).workingTime, 3, accuracy: 0.001)
  }

  /// ⟲ review-cl1b LOW-iii: a prompt folded into a running turn whose own `UserPromptSubmit` line was lost
  /// still reaches A9 from its transcript record: a background task's notification as a turn Claude
  /// started on its own, the owner's prompt as his input. Neither starts a turn or adds working time.
  /// (Before, the capture refused that turn's reply and the run failed at its deadline.) Each comes stamped
  /// with its record's time: the tail can lag past that turn's end, and a run that began after the record
  /// ignores it (review-cl1b final LOW-2).
  func testTheFoldReportsAFoldedInPrompt() {
    let step = RotationPaneFold(provider: .claude).applying(
      [
        event(.promptSubmitted(promptID: "p0", markers: []), at: 0),
        event(.promptAbsorbed(isAutomatic: true), at: 2),
        event(.promptAbsorbed(isAutomatic: false), at: 3),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p0", replyHead: "ok", replyLength: 2)), at: 4),
      ], lastPromptInputAt: nil)

    XCTAssertEqual(
      step.activity,
      [
        .turnStarted(prompt: ""), .recorded(.backgroundTaskTurnStarted, at: Self.t0.addingTimeInterval(2)),
        .recorded(.userInput, at: Self.t0.addingTimeInterval(3)),
      ])
    XCTAssertEqual(step.fold.work(now: Self.t0.addingTimeInterval(60)).workingTime, 4, accuracy: 0.001)
    XCTAssertEqual(step.fold.turns, 1)
  }

  /// ⟲ review-cl1b final INFO: a folded-in prompt's record with no time of its own can't be placed — its `at`
  /// is when it was read — so it is news to no run: A9 never hears it, and the fold reports nothing. The
  /// capture still reads it (`SuccessorFirstTurnTests`).
  func testTheFoldReportsNoFoldedInPromptWithNoTimeOfItsOwn() {
    let step = RotationPaneFold(provider: .claude).applying(
      [
        event(.promptSubmitted(promptID: "p0", markers: []), at: 0),
        event(.promptAbsorbed(isAutomatic: true, isStamped: false), at: 2),
        event(.promptAbsorbed(isAutomatic: false, isStamped: false), at: 3),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p0", replyHead: "ok", replyLength: 2)), at: 4),
      ], lastPromptInputAt: nil)

    XCTAssertEqual(step.activity, [.turnStarted(prompt: "")])
    XCTAssertEqual(step.fold.turns, 1)
  }

  // MARK: The capture (§3.8)

  /// ⟲ The handoff request's own `Stop` line lost, then a completion turn: its reply — whatever it says,
  /// with or without a prompt id — is never the handoff. The transcript's turn for the request answers: its
  /// text as it is here; a handoff in it would be stale, for a turn began after it (`RotationCaptureJoinTests`).
  func testTheCaptureNeverTakesACompletionTurnsReply() async throws {
    let nonce = "0123456789abcdef"
    for completionID in ["p-tn", nil] as [String?] {
      let watch = RotationTurnWatch()
      watch.feed(
        [
          event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
          event(.automaticPrompt(promptID: completionID), at: 5),
          event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: completionID, replyHead: "task done", replyLength: 9)), at: 6),
        ], of: agent)
      let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) }
      try await Task.sleep(nanoseconds: 50_000_000)
      watch.feed(
        [.turn(try RotationSignalsTests.claudeTurn(prompt: "Corc rotation \(nonce): hand off", promptID: "req", reply: "the handoff"))],
        of: agent)

      let end = try await waiting.value
      XCTAssertEqual(end, .finished("the handoff"), "\(String(describing: completionID))")
    }
  }

  /// ⟲ The same when the completion turn's hook line was lost and its transcript record stands in.
  func testTheCaptureNeverTakesARecordedCompletionTurnsReply() async throws {
    let nonce = "0123456789abcdef"
    for completionID in ["p-tn", nil] as [String?] {
      let watch = RotationTurnWatch()
      watch.feed(
        [
          event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
          event(.automaticPromptRecorded(promptID: completionID), at: 5),
          event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: completionID, replyHead: "task done", replyLength: 9)), at: 6),
        ], of: agent)
      let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding(nonce)) }
      try await Task.sleep(nanoseconds: 50_000_000)
      watch.feed(
        [.turn(try RotationSignalsTests.claudeTurn(prompt: "Corc rotation \(nonce): hand off", promptID: "req", reply: "the handoff"))],
        of: agent)

      let end = try await waiting.value
      XCTAssertEqual(end, .finished("the handoff"), "\(String(describing: completionID))")
    }
  }

  // MARK: Prompts folded into the request's turn (V1i N(b))

  /// The transcript's turn for the handoff request, `absorbing` a prompt typed while it ran or not.
  private func requestTurn(_ nonce: String, reply: String, absorbing: Bool) throws -> ClaudeTurn {
    var lines = [
      #"{"type": "user", "promptId": "req", "message": {"role": "user", "content": "Corc rotation \#(nonce): hand off"}}"#
    ]
    if absorbing {
      lines.append(#"{"type": "attachment", "attachment": {"type": "queued_command", "prompt": "what next?", "commandMode": "prompt", "origin": {"kind": "human"}}}"#)
    }
    lines += [
      #"{"type": "assistant", "message": {"id": "m1", "content": [{"type": "text", "text": "\#(reply)"}]}}"#,
      // Stamped, as Claude's is, and after every `Stop` these tests stamp: a transcript turn counts as its
      // prompt's end only when its `turn_duration` comes at or after a `Stop` of the prompt.
      #"{"type": "system", "subtype": "turn_duration", "timestamp": "2027-06-01T12:00:00.000Z"}"#,
    ]
    var assembler = ClaudeTurnAssembler()
    var turn: ClaudeTurn?
    for line in lines {
      let step = assembler.adding(ClaudeTranscriptParser.parse(line: Data(line.utf8)))
      assembler = step.assembler
      turn = step.turn ?? turn
    }
    return try XCTUnwrap(turn)
  }

  /// ⟲ V1i delta 3: another `UserPromptSubmit` — the owner's prompt typed while the handoff request's
  /// turn ran, which Claude 2.1.295 fires at once and folds into that turn — before the request's `Stop`:
  /// that `Stop`'s reply may answer the owner, so it is never the handoff. Nor is the transcript's turn,
  /// which took the prompt in.
  func testTheHandoffIsNeverAStopThatFollowsAnotherPrompt() throws {
    let nonce = "0123456789abcdef"
    let events: [PaneSignalEvent] = [
      event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
      event(.promptSubmitted(promptID: "p1", markers: []), at: 2),
      event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "owner-ok", replyLength: 8)), at: 6),
    ]
    let history = RotationTurnHistory().adding(events)
    XCTAssertNil(history.end(of: .promptHolding(nonce)))
    let absorbing = history.adding([.turn(try requestTurn(nonce, reply: "owner-ok", absorbing: true))])
    XCTAssertNil(absorbing.end(of: .promptHolding(nonce)))
  }

  /// ⟲ The transcript's record of a prompt folded into the request's turn, read after its `Stop` (one
  /// drain reads the spool first): the `Stop` is not the handoff, whatever its hook lines said.
  func testTheHandoffIsNeverAStopWhoseTurnTookInAPrompt() throws {
    let nonce = "0123456789abcdef"
    let events: [PaneSignalEvent] = [
      event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
      event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "task done", replyLength: 9)), at: 6),
      event(.promptAbsorbed(isAutomatic: true), at: 3),
    ]
    let history = RotationTurnHistory().adding(events)
    XCTAssertNil(history.end(of: .promptHolding(nonce)))
    XCTAssertNil(history.adding([.turn(try requestTurn(nonce, reply: "task done", absorbing: true))]).end(of: .promptHolding(nonce)))
  }

  /// The request's turn that took nothing in still ends at its `Stop`, the owner's next prompt after it
  /// changing nothing; and its transcript turn is the handoff when the `Stop` reply was cut.
  func testARequestTurnThatTookNothingInEndsAsAlways() throws {
    let nonce = "0123456789abcdef"
    let whole = RotationTurnHistory().adding([
      event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
      event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "the handoff", replyLength: 11)), at: 6),
      event(.promptSubmitted(promptID: "p2", markers: []), at: 8),
    ])
    XCTAssertEqual(whole.end(of: .promptHolding(nonce)), .finished("the handoff"))
    let cut = RotationTurnHistory().adding([
      event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
      event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "the hand", replyLength: 11)), at: 6),
      .turn(try requestTurn(nonce, reply: "the handoff", absorbing: false)),
    ])
    XCTAssertEqual(cut.end(of: .promptHolding(nonce)), .finished("the handoff"))
  }

  /// The request's own `Stop` read before the completion turn: that is the handoff, as always.
  func testTheRequestsOwnEndBeforeACompletionTurnIsTheHandoff() async throws {
    let nonce = "0123456789abcdef"
    let watch = RotationTurnWatch()
    watch.feed(
      [
        event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "the handoff", replyLength: 11)), at: 3),
        event(.automaticPrompt(promptID: "p-tn"), at: 5),
        event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p-tn", replyHead: "task done", replyLength: 9)), at: 6),
      ], of: agent)

    let end = try await watch.turnEnd(of: agent, .promptHolding(nonce))

    XCTAssertEqual(end, .finished("the handoff"))
  }

  // MARK: End to end

  /// The live 2.1.295 completion `UserPromptSubmit` stdin (`docs/evidence/v1-headless-claude/
  /// hook-stdin-2.1.295.jsonl`), its paths shortened.
  private static let completionStdin = #"{"session_id": "00000000-0000-4000-8000-000000000001", "transcript_path": "/private/tmp/claude-bg-transcript.jsonl", "cwd": "/private/tmp/work", "prompt_id": "00000000-0000-4000-8000-000000000004", "permission_mode": "auto", "hook_event_name": "UserPromptSubmit", "prompt": "<task-notification>\n<task-id>taskFAKE1</task-id>\n<tool-use-id>toolu_FAKE01</tool-use-id>\n<output-file>/private/tmp/tasks/taskFAKE1.output</output-file>\n<status>completed</status>\n<summary>Background command \"Run sleep then echo in background\" completed (exit code 0)</summary>\n</task-notification>"}"#

  private func spoolLine(_ stdin: String, event: String, at seconds: TimeInterval) -> String {
    let line = ClaudeHookProjection.line(
      stdin: Data(stdin.utf8), event: event, agent: "agent-bg", generation: 1, at: Self.t0.addingTimeInterval(seconds))
    return String(decoding: line, as: UTF8.self)
  }

  private func hook(_ event: String, at seconds: TimeInterval, _ fields: [String: Any]) throws -> String {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    stdin["transcript_path"] = "/private/tmp/claude-bg-transcript.jsonl"
    return spoolLine(String(decoding: try JSONSerialization.data(withJSONObject: stdin), as: UTF8.self), event: event, at: seconds)
  }

  /// ⟲ The run waits for its successor's readiness when the predecessor's background task finishes and
  /// Claude starts its completion turn: the fold reports it, the coordinator goes back to the safe point
  /// with its own reason, and no cutover is ever written — even once the successor confirms.
  func testACompletionTurnInThePredecessorStopsTheRunBeforeItsCutover() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-bg-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let spool = folder.appendingPathComponent("signals.jsonl")
    let before = [
      try hook("SessionStart", at: 1, ["source": "startup"]),
      try hook("UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "run the tests in the background"]),
      try hook("Stop", at: 6, ["prompt_id": "p0", "last_assistant_message": "started", "background_tasks": [["id": "taskFAKE1"]]]),
    ]
    try Data(before.joined().utf8).write(to: spool)

    let agentID = AgentID()
    let predecessor = AgentRef(agentID: agentID, generation: .first)
    var signals = AgentPaneSignals(
      .init(
        agent: "agent-bg", generation: 1, subscription: .claudePersonal, spoolPath: spool.path,
        launchedAt: Self.t0, launchVersion: "2.1.295", expectsStatusLine: false))
    let drained = signals.draining(now: Self.t0.addingTimeInterval(7))
    signals = drained.signals
    var fold = RotationPaneFold(provider: .claude).applying(drained.events, lastPromptInputAt: nil).fold

    let rotation = try await ClaudeRotation.make(agent: agentID)
    await rotation.coordinator.observe(rotation.observation(of: predecessor))
    let isWaitingForReady = await rotation.turnEnds.firstAsked.wait(seconds: 10)
    XCTAssertTrue(isWaitingForReady, "the run never reached its successor's readiness")

    let handle = try FileHandle(forWritingTo: spool)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(spoolLine(Self.completionStdin, event: "UserPromptSubmit", at: 30).utf8))
    try handle.close()
    let after = signals.draining(now: Self.t0.addingTimeInterval(31))
    let step = fold.applying(after.events, lastPromptInputAt: after.signals.machine.lastPromptInputAt)
    fold = step.fold
    XCTAssertEqual(step.activity, [.backgroundTaskTurnStarted])
    for found in step.activity { await rotation.coordinator.activity(found, of: predecessor) }
    rotation.turnEnds.releaseFirst.signal()
    let status = await rotation.coordinator.waitForRun()

    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .notAtPrompt(RotationRollback.backgroundTaskTurn.description))
    XCTAssertNotEqual(status.wait, .stoppedByYourInput, "no one typed")
    // What the pane shows: the safe point's own banner, never "Rotation held" or "you cancelled it".
    let shown = RotationBanners.display(status, facts: RotationBannerFacts(percent: 95, mode: .automatic)) { _ in "" }
    XCTAssertEqual(shown.banner?.text, "Rotating when the agent pauses.")
    XCTAssertNil(shown.badge)
    XCTAssertNil(status.lastRollback, "a hold, not a banner")
    let loaded = await rotation.store.load()
    XCTAssertEqual(loaded.lineage?.activeGeneration, .first, "the cutover was written")
    XCTAssertEqual(rotation.control.ended, [AgentRef(agentID: agentID, generation: Generation(rawValue: 2)!)])
  }

  /// ⟲ review-cl1b final LOW-2 end to end: the transcript's record of a prompt the owner folded into an
  /// earlier turn, read only after a new run began, reaches the coordinator with its own time and never
  /// stops that run — no sticky "You typed". The same record from after the run began still does. One with
  /// no time of its own, stamped when it was read during the run, never does (review-cl1b final INFO).
  func testALaggingFoldedInPromptOfAnEarlierTurnNeverStopsANewRun() async throws {
    for (offset, isStamped, isNews) in [(-60.0, true, false), (1, true, true), (1, false, false)] {
      let agentID = AgentID()
      let predecessor = AgentRef(agentID: agentID, generation: .first)
      let rotation = try await ClaudeRotation.make(agent: agentID)
      await rotation.coordinator.observe(rotation.observation(of: predecessor))
      let isWaitingForReady = await rotation.turnEnds.firstAsked.wait(seconds: 10)
      XCTAssertTrue(isWaitingForReady, "the run never reached its successor's readiness")

      let record = AgentSignal(
        generation: 1, at: Date().addingTimeInterval(offset), kind: .promptAbsorbed(isAutomatic: false, isStamped: isStamped))
      let step = RotationPaneFold(provider: .claude).applying([.signal(record)], lastPromptInputAt: nil)
      for found in step.activity { await rotation.coordinator.activity(found, of: predecessor) }
      rotation.turnEnds.releaseFirst.signal()
      let status = await rotation.coordinator.waitForRun()

      if isNews {
        XCTAssertEqual(status.lastRollback, .youTyped, "a record from the run's own time")
      } else {
        XCTAssertEqual(status.phase, .rotated, "a record older than the run, or with no time, stopped it (\(isStamped))")
        XCTAssertNil(status.lastRollback)
      }
    }
  }
}

// MARK: A scheduled turn (review-cl3b SHOULD-2)

/// V1j delta 1 end to end (Claude Code 2.1.296, `docs/evidence/v1j-claude-self-started-2026-10-09.md` C1): a cron
/// fire's `UserPromptSubmit` looks typed, and its transcript user record (`turnOrigin` "scheduled", `isMeta`, no
/// `origin`) lands about 0.1 s later. Through the pane's signals and the fold to the coordinator: the run stops
/// at the line, and the record makes the stop Claude's own turn — never "You typed", never a stop that waits for
/// Try Again. Before, the line's "You typed" won and stuck (review-cl3b's probe: one drain gives A9
/// `[.turnStarted(prompt: ""), .backgroundTaskTurnStarted]`).
final class ClaudeScheduledTurnRotationTests: XCTestCase {
  private var folders: [URL] = []

  override func tearDown() {
    folders.forEach { try? FileManager.default.removeItem(at: $0) }
    folders = []
    super.tearDown()
  }

  private struct LivePane {
    let spool: URL
    let transcript: URL
    var signals: AgentPaneSignals
    var fold = RotationPaneFold(provider: .claude)
  }

  private static func stamp(_ date: Date) -> String {
    date.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }

  private func append(_ text: String, to file: URL) throws {
    if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
    try handle.close()
  }

  private func hook(_ pane: LivePane, _ event: String, at date: Date, _ fields: [String: Any]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    stdin["transcript_path"] = pane.transcript.path
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: "agent-cron", generation: 1, at: date)
    try append(String(decoding: line, as: UTF8.self), to: pane.spool)
  }

  /// A user record, as 2.1.296 writes it: a cron fire's (`scheduled`) or a typed prompt's (`human`).
  private func record(_ pane: LivePane, promptID: String, at date: Date, isScheduled: Bool) throws {
    var fields: [String: Any] = [
      "type": "user", "promptId": promptID, "timestamp": Self.stamp(date),
      "message": ["role": "user", "content": "v1j cron fired. Reply with exactly: cron-ok"],
    ]
    if isScheduled {
      fields.merge(
        ["promptSource": "system", "isMeta": true, "turnOrigin": "scheduled", "scheduledTaskId": "cronFAKE1",
         "queuePriority": "later"]) { $1 }
    } else {
      fields.merge(["promptSource": "typed", "origin": ["kind": "human"], "turnOrigin": "human"]) { $1 }
    }
    let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    try append(String(decoding: data, as: UTF8.self) + "\n", to: pane.transcript)
  }

  /// An idle Claude pane: one typed turn, over. Its files live under /private/tmp.
  private func idlePane(launchedAt: Date) throws -> LivePane {
    let folder = URL(fileURLWithPath: "/private/tmp/claude-cron-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let spool = folder.appendingPathComponent("signals.jsonl")
    var pane = LivePane(
      spool: spool, transcript: folder.appendingPathComponent("transcript.jsonl"),
      signals: AgentPaneSignals(
        .init(
          agent: "agent-cron", generation: 1, subscription: .claudePersonal, spoolPath: spool.path,
          launchedAt: launchedAt, launchVersion: "2.1.296", expectsStatusLine: false)))
    try hook(pane, "SessionStart", at: launchedAt.addingTimeInterval(1), ["source": "startup"])
    try hook(pane, "UserPromptSubmit", at: launchedAt.addingTimeInterval(10), ["prompt_id": "p1", "prompt": "first"])
    try hook(pane, "Stop", at: launchedAt.addingTimeInterval(15), ["prompt_id": "p1", "last_assistant_message": "ok"])
    _ = drain(&pane, at: launchedAt.addingTimeInterval(16))
    return pane
  }

  private func drain(_ pane: inout LivePane, at date: Date) -> [AgentActivity] {
    let step = pane.signals.draining(now: date)
    pane.signals = step.signals
    let folded = pane.fold.applying(step.events, lastPromptInputAt: step.signals.machine.lastPromptInputAt)
    pane.fold = folded.fold
    return folded.activity
  }

  /// A run waiting for its successor's readiness when the cron fires: the line, then its record (`recordAt`: in
  /// the same drain, a poll later, or never — a typed prompt's record instead).
  private func cronFire(record recordAt: TimeInterval?) async throws -> (status: RotationStatus, activity: [AgentActivity]) {
    var pane = try idlePane(launchedAt: Date().addingTimeInterval(-60))
    let agentID = AgentID()
    let predecessor = AgentRef(agentID: agentID, generation: .first)
    let rotation = try await ClaudeRotation.make(agent: agentID)
    await rotation.coordinator.observe(rotation.observation(of: predecessor))
    let isWaitingForReady = await rotation.turnEnds.firstAsked.wait(seconds: 10)
    XCTAssertTrue(isWaitingForReady, "the run never reached its successor's readiness")

    let fire = Date()
    try hook(pane, "UserPromptSubmit", at: fire, ["prompt_id": "c1", "prompt": "v1j cron fired. Reply with exactly: cron-ok"])
    // The user record's own stamp comes about 20 ms before the hook's (V1j C1, steps 3 and 4).
    if recordAt == 0 { try record(pane, promptID: "c1", at: fire.addingTimeInterval(-0.02), isScheduled: true) }
    var activity = drain(&pane, at: fire.addingTimeInterval(0.05))
    for found in activity { await rotation.coordinator.activity(found, of: predecessor) }
    if let recordAt, recordAt > 0 {
      try record(pane, promptID: "c1", at: fire.addingTimeInterval(-0.02), isScheduled: true)
      let later = drain(&pane, at: fire.addingTimeInterval(recordAt))
      activity += later
      for found in later { await rotation.coordinator.activity(found, of: predecessor) }
    } else if recordAt == nil {
      try record(pane, promptID: "c1", at: fire.addingTimeInterval(-0.02), isScheduled: false)
      let later = drain(&pane, at: fire.addingTimeInterval(0.3))
      activity += later
      for found in later { await rotation.coordinator.activity(found, of: predecessor) }
    }
    rotation.turnEnds.releaseFirst.signal()
    let status = await rotation.coordinator.waitForRun()
    let loaded = await rotation.store.load()
    XCTAssertEqual(loaded.lineage?.activeGeneration, .first, "the cutover was written")
    return (status, activity)
  }

  /// ⟲ The record in the same drain as the line, or a poll later: Claude's own turn. The pane shows the safe
  /// point's own banner, the rotation waits for the agent to pause, and nothing waits for Try Again.
  func testACronFireDuringARunIsClaudesOwnTurn() async throws {
    for recordAt in [0, 0.3] as [TimeInterval] {
      let (status, activity) = try await cronFire(record: recordAt)

      XCTAssertEqual(activity, [.turnStarted(prompt: ""), .backgroundTaskTurnStarted], "+\(recordAt) s")
      XCTAssertEqual(status.phase, .awaitingSafePoint, "+\(recordAt) s")
      XCTAssertEqual(status.wait, .notAtPrompt(RotationRollback.backgroundTaskTurn.description), "+\(recordAt) s")
      XCTAssertNil(status.lastRollback, "a hold, not a banner (+\(recordAt) s)")
      let shown = RotationBanners.display(status, facts: RotationBannerFacts(percent: 95, mode: .automatic)) { _ in "" }
      XCTAssertEqual(shown.banner?.text, "Rotating when the agent pauses.", "+\(recordAt) s")
      XCTAssertNil(shown.badge, "+\(recordAt) s")
    }
  }

  /// ⟲ A line no Claude record follows — a prompt whose record says a person typed it — stays the owner's: "You
  /// typed", as before, once the record wait is over.
  func testALineWithAHumanRecordIsYourInput() async throws {
    let (status, activity) = try await cronFire(record: nil)

    XCTAssertEqual(activity, [.turnStarted(prompt: "")])
    XCTAssertEqual(status.lastRollback, .youTyped)
    let shown = RotationBanners.display(status, facts: RotationBannerFacts(percent: 95, mode: .automatic)) { _ in "" }
    XCTAssertEqual(shown.banner?.text, "You typed in this session — rotation stopped.")
  }
}

/// One Claude agent's rotation over fakes: a first generation in an in-memory journal, a pane control
/// that records every write as recorded, a launcher that starts and adopts, and turn ends that answer
/// the handoff at once and the successor's readiness only once released.
private struct ClaudeRotation {
  let store: LineageStore
  let control: ClaudeControl
  let turnEnds: ClaudeTurnEnds
  let coordinator: RotationCoordinator

  static let nonces = ["1111111111111111", "2222222222222222"]

  static func make(agent: AgentID) async throws -> ClaudeRotation {
    let store = LineageStore(journal: InMemoryEventJournal())
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "opus", conversation: ConversationID("s-1"))
    _ = try await store.append(
      [LineageEvent(at: Date(), change: .generationStarted(start))], onto: .empty, commandID: UUID())
    let control = ClaudeControl()
    let turnEnds = ClaudeTurnEnds()
    let nonce = Nonces(Self.nonces)
    let environment = RotationEnvironment(
      store: store, arbiter: AgentAutomationArbiter(agent: agent), control: control, launcher: ClaudeLauncher(),
      turnEnds: turnEnds, archive: ClaudeArchive(), collector: RotationFakeCLIHarness.NoCollector(),
      messages: RotationFakeCLIHarness.NoMessages(), makeNonce: { nonce.next() })
    let coordinator = RotationCoordinator(agent: agent, environment: environment)
    await coordinator.load()
    return ClaudeRotation(store: store, control: control, turnEnds: turnEnds, coordinator: coordinator)
  }

  func observation(of agent: AgentRef) -> RotationObservation {
    RotationObservation(
      agent: agent,
      reading: RotationReading(
        generation: agent.generation, fraction: 0.95, usedTokens: 950_000, windowTokens: 1_000_000, confidence: .exact,
        source: .statusLine, isAfterLastTurnEnd: true),
      work: .none, input: .atPrompt, protectedOperations: [], owner: nil, usagePressure: nil,
      settings: RotationTrigger(minimumNotice: 0))
  }
}

private final class Nonces: @unchecked Sendable {
  private let lock = NSLock()
  private var nonces: [String]

  init(_ nonces: [String]) { self.nonces = nonces }

  func next() -> String { lock.withLock { nonces.isEmpty ? "3333333333333333" : nonces.removeFirst() } }
}

private final class ClaudeControl: RotationSessionControl, @unchecked Sendable {
  private let lock = NSLock()
  private var _ended: [AgentRef] = []
  var ended: [AgentRef] { lock.withLock { _ended } }

  func write(_ line: String, to agent: AgentRef, lease: AutomationLease) async -> RotationWriteOutcome { .recorded }
  func hold(_ agent: AgentRef) async {}
  func release(_ agent: AgentRef) async {}
  func setPlanModeWait(_ isWaiting: Bool, of agent: AgentRef) async {}
  func lockInput(_ agent: AgentRef) async {}
  func unlockInput(_ agent: AgentRef) async {}
  func unsentInput(_ agent: AgentRef) async -> UnsentInput? { nil }
  func backgroundProcesses(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func helpersInFlight(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func stopPhaseProcesses(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func turnSettle(of agent: AgentRef, since handoff: HandoffMark) async -> TurnSettle { .settled }
  func dependents(of agent: AgentRef) async -> SessionDependents { .none }

  func end(_ agent: AgentRef) async -> Bool {
    lock.withLock { _ended.append(agent) }
    return true
  }

  func end(process: AgentProcessIdentity) async -> Bool { true }
}

private final class ClaudeLauncher: SuccessorLauncher, @unchecked Sendable {
  func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle {
    SuccessorHandle(
      agent: request.successor, paneID: UUID(), process: AgentProcessIdentity(pid: 4_242, startMicroseconds: 2),
      conversation: ConversationID("s-2"))
  }

  func boundConversation(of successor: SuccessorHandle) async -> ConversationID? { successor.conversation }
  func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome { .adopted(warning: nil) }
  func discard(_ paneID: UUID) async -> Bool { true }
  func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String? { nil }
  func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool { false }
  func launchFolder(replacing predecessor: AgentRef) async -> String? { nil }
}

/// The handoff at once; the successor's readiness only after `releaseFirst`.
private final class ClaudeTurnEnds: TurnEndSource, @unchecked Sendable {
  let firstAsked = Beacon()
  let releaseFirst = Beacon()

  func turnEnd(of agent: AgentRef, _ turn: TurnSelector) async throws -> SessionRotation.TurnEnd {
    switch turn {
    case .promptHolding(let nonce):
      return .finished(
        "\(RotationTemplates.handoffBegin(nonce))\nGoal: ship it.\nSTATUS: working\n\(RotationTemplates.handoffEnd(nonce))")
    case .first:
      firstAsked.signal()
      _ = await releaseFirst.wait(seconds: 10)
      return .finished(RotationTemplates.readyLine(ClaudeRotation.nonces[1]))
    }
  }
}

private struct ClaudeArchive: HandoffArchive {
  func save(_ text: String, of agent: AgentRef, kind: HandoffKind) async throws -> URL {
    URL(fileURLWithPath: "/private/tmp/claude-bg-handoff.md")
  }
}

/// A one-way signal a test waits on, bounded.
private final class Beacon: @unchecked Sendable {
  private let lock = NSLock()
  private var isSet = false

  func signal() { lock.withLock { isSet = true } }

  func wait(seconds: TimeInterval) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if lock.withLock({ isSet }) { return true }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return lock.withLock { isSet }
  }
}

/// V1h delta 6: `/clear` = `SessionEnd(clear)`, then `SessionStart(clear)` 56 ms later. A drain between
/// the two must never tell the rotation the CLI exited: the App feeds `WatchedPanes` the pane's state, and
/// an "exited" generation's turn waits fail for good (`RotationTurnWatch.ended`) — every later handoff
/// request would read "this session ended during its handoff turn".
final class ClaudeClearRotationTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  private func hook(_ event: String, at seconds: TimeInterval, _ fields: [String: Any]) throws -> String {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    stdin["transcript_path"] = "/private/tmp/claude-clear-transcript.jsonl"
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: "agent-clear", generation: 1,
      at: Self.t0.addingTimeInterval(seconds))
    return String(decoding: line, as: UTF8.self)
  }

  /// ⟲ The pane drained right after `SessionEnd(clear)`: the App's "exited" test is false, the watched
  /// panes report no exit, and the generation's handoff turn is still found afterwards.
  func testAClearDrainedHalfwayNeverEndsTheGeneration() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-clear-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let spool = folder.appendingPathComponent("signals.jsonl")
    let lines = [
      try hook("SessionStart", at: 1, ["source": "startup"]),
      try hook("UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "hi"]),
      try hook("Stop", at: 3, ["prompt_id": "p0", "last_assistant_message": "ok"]),
      try hook("SessionEnd", at: 48.401, ["reason": "clear"]),
    ]
    try Data(lines.joined().utf8).write(to: spool)
    let agent = AgentRef(agentID: AgentID(), generation: .first)
    let paneID = UUID()
    let signals = AgentPaneSignals(
      .init(
        agent: "agent-clear", generation: 1, subscription: .claudePersonal, spoolPath: spool.path, launchedAt: Self.t0,
        launchVersion: "2.1.295", expectsStatusLine: false)
    ).draining(now: Self.t0.addingTimeInterval(48.42)).signals

    var watched = WatchedPanes()
    let changes = watched.update([.init(id: paneID, agent: agent, hasExited: signals.machine.state == .exited)])
    XCTAssertEqual(changes.exited, [], "a /clear is no exit")

    let watch = RotationTurnWatch()
    for ended in changes.exited { watch.ended(ended) }
    let nonce = "0123456789abcdef"
    let waiting = Task { try await watch.turnEnd(of: agent, .promptHolding(nonce)) }
    try await Task.sleep(nanoseconds: 50_000_000)
    let at = { (seconds: TimeInterval) in Self.t0.addingTimeInterval(seconds) }
    watch.feed(
      [
        .signal(AgentSignal(generation: 1, at: at(60), kind: .promptSubmitted(promptID: "req", markers: [nonce]))),
        .signal(AgentSignal(generation: 1, at: at(61), kind: .turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "handoff", replyLength: 7)))),
      ], of: agent)
    let end = try await waiting.value
    XCTAssertEqual(end, .finished("handoff"))
  }
}
