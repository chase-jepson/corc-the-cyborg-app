@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// CX8's review, F2 and F3: when a Codex reading can't say what is in the session, nothing fires on it. Real parser, signals, fold, verdict, maker and policy.
final class CodexReadingPauseTests: XCTestCase {
  private let agent = AgentRef(agentID: AgentID(), generation: .first)
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-cx8rp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  private static var formatter: ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }

  private var clock = Date(timeIntervalSince1970: 1_800_000_000)

  private func line(_ body: String) -> Data {
    clock = clock.addingTimeInterval(0.01)
    return Data(#"{"timestamp":"\#(Self.formatter.string(from: clock))",\#(body)}"#.utf8 + [0x0A])
  }

  private func meta() -> Data { line(#""type":"session_meta","payload":{"id":"thread-1","cli_version":"0.164.0"}"#) }

  private func count(_ tokens: Int) -> Data {
    line(#""type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":258400,"last_token_usage":{"total_tokens":\#(tokens)}},"rate_limits":null}"#)
  }

  /// A plain prompt's whole turn, as CodexPlay's.
  private func turn(tokens: Int, reply: String = "ok", trigger: String = "user") -> [Data] {
    let id = UUID().uuidString.lowercased()
    return [
      line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"\#(trigger)"},"model_context_window":258400}"#),
      line(#""type":"turn_context","payload":{"turn_id":"\#(id)","model":"gpt-6-luna","effort":"high"}"#),
      line(#""type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"go on"}],"internal_chat_message_metadata_passthrough":{"context":"user"}}"#),
      count(tokens),
      line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":"\#(reply)"}"#),
    ]
  }

  /// 0.164's `/compact`, by the fixture's session O: no turn_attribution, a compaction, no reply.
  private func ownersCompact(tokens: Int) -> [Data] {
    let id = UUID().uuidString.lowercased()
    return [
      line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","model_context_window":258400}"#),
      count(tokens),
      count(15000),
      line(#""type":"compacted","payload":{"message":"summary"}"#),
      line(#""type":"turn_context","payload":{"turn_id":"\#(id)","model":"gpt-6-luna","effort":"high"}"#),
      count(13509),
      line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":null}"#),
    ]
  }

  private func signals(rollout: URL) throws -> AgentPaneSignals {
    let spool = folder.appendingPathComponent("\(UUID().uuidString)-signals.jsonl")
    try Data().write(to: spool)
    return AgentPaneSignals(
      .init(
        agent: "agent-rcx8", generation: 1, subscription: .codexPersonal, spoolPath: spool.path, launchedAt: .distantPast,
        launchVersion: "0.164.0", expectsStatusLine: false)
    ).followingCLIFile(rollout.path).feedingOutput(Data("\u{1B}[?2004h".utf8), at: clock.addingTimeInterval(-60))
  }

  private func observation(_ signals: AgentPaneSignals, _ fold: RotationPaneFold, now: Date, settings: RotationTrigger) -> RotationObservation {
    let context = VerdictContext(
      writeGate: signals.writeGate(SignalSupport(isCodexWriteEnabled: true)), terminal: signals.terminal, codexScreen: .mainConversation)
    let holds = signals.machine.injectionVerdict(for: .handoffRequest, now: now, context: context).holds
    let pane = RotationPaneReading(
      agent: agent, provider: .codex, state: signals.machine.state, holds: holds, reading: signals.reading(now: now),
      lastCleanTurnEndAt: signals.machine.lastCleanTurnEndAt, isTurnOpen: signals.machine.isTurnOpen,
      dependents: signals.machine.dependents, codexSession: signals.codexSession, isGoalDriven: signals.isCodexGoalDriven(now: now),
      isEnterAwaitingCount: signals.isCodexEnterAwaitingCount)
    return RotationObservationMaker.observation(
      pane, work: fold.work(now: now), protectedOperations: [], owner: nil, settings: settings, isOptedOut: false)
  }

  private func play(_ lines: [Data], name: String = "rollout") throws -> (AgentPaneSignals, RotationPaneFold, Date) {
    let rollout = folder.appendingPathComponent("\(name).jsonl")
    try lines.reduce(Data(), +).write(to: rollout)
    let now = clock.addingTimeInterval(5)
    let drained = try signals(rollout: rollout).draining(now: now)
    let fold = RotationPaneFold(provider: .codex).applying(drained.events, lastPromptInputAt: nil).fold
    let thread = drained.signals.codexThread
    return (drained.signals.withCodexThread(thread.withHistory(ofFollow: thread.follow, hasSubAgent: false)), fold, now)
  }

  /// ⟲ F2, Q117: the owner's /compact at 35 %, in a session of 40 turns. Fold: the owner's, not counted. Policy: must stay nominal.
  func testTheOwnersCompactInALongSessionFiresNoBudget() throws {
    var lines = [meta()]
    for _ in 0..<40 { lines += turn(tokens: 90_000) }
    let before = try play(lines)
    let idle = observation(before.0, before.1, now: before.2, settings: RotationTrigger(minimumNotice: 120))
    XCTAssertEqual(RotationTriggerPolicy().decide(PolicyInput(observation: idle, now: before.2)), .nominal)

    lines += ownersCompact(tokens: 90_000)
    let after = try play(lines, name: "rollout2")
    let seen = observation(after.0, after.1, now: after.2, settings: RotationTrigger(minimumNotice: 120))
    XCTAssertFalse(seen.work.compacted, "the fold counted the owner's /compact")
    let decision = RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: after.2))
    XCTAssertEqual(decision, .nominal, "Q117: the owner's /compact made a rotation pending")
  }

  /// ⟲ F2: the same with 2 hours of Working time and a handful of turns: 3 long turns.
  func testTheOwnersCompactAfterTwoHoursFiresNoBudget() throws {
    var lines = [meta()]
    for _ in 0..<3 {
      let id = UUID().uuidString.lowercased()
      lines.append(line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"user"},"model_context_window":258400}"#))
      lines.append(line(#""type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"go on"}],"internal_chat_message_metadata_passthrough":{"context":"user"}}"#))
      clock = clock.addingTimeInterval(41 * 60)
      lines.append(count(60_000))
      lines.append(line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":"ok"}"#))
    }
    lines += ownersCompact(tokens: 60_000)
    let after = try play(lines)
    let seen = observation(after.0, after.1, now: after.2, settings: RotationTrigger(minimumNotice: 120))
    let decision = RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: after.2))
    XCTAssertEqual(decision, .nominal, "Q117: the owner's /compact made a rotation pending (2 h)")
  }

  /// ⟲ /new in the same process, once its rollout is found: the fold starts over with the thread. A new empty thread at 40+ turns.
  func testANewThreadCarriesNoBudgetFromTheOld() throws {
    var lines = [meta()]
    for _ in 0..<40 { lines += turn(tokens: 90_000) }
    let before = try play(lines)
    let fresh = folder.appendingPathComponent("rollout-new.jsonl")
    try ([meta()] + turn(tokens: 14_000, reply: "first").prefix(0)).reduce(Data(), +).write(to: fresh)
    let drained = before.0.followingCLIFile(fresh.path).draining(now: before.2.addingTimeInterval(6))
    let thread = drained.signals.codexThread
    let moved = drained.signals.withCodexThread(thread.withHistory(ofFollow: thread.follow, hasSubAgent: false))
    let fold = before.1.applying(drained.events, lastPromptInputAt: nil).fold
    let seen = observation(moved, fold, now: before.2.addingTimeInterval(6), settings: RotationTrigger(minimumNotice: 120))
    let decision = RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: before.2.addingTimeInterval(6)))
    XCTAssertEqual(decision, .nominal, "a thread started with /new is pending a rotation at once")
  }

  /// Q115's way out: at a full context, the owner's /compact clears the ask.
  func testAFullContextThenTheOwnersCompactClearsTheAsk() throws {
    let id = UUID().uuidString.lowercased()
    var lines = [meta()]
    lines += turn(tokens: 200_000)
    lines.append(line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"user"},"model_context_window":258400}"#))
    lines.append(line(#""type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"go on"}],"internal_chat_message_metadata_passthrough":{"context":"user"}}"#))
    lines.append(count(258_400))
    lines.append(line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":null,"error":{"message":"Codex ran out of room in the model's context window.","codex_error_info":"context_window_exceeded"}}"#))
    let full = try play(lines)
    let fullSeen = observation(full.0, full.1, now: full.2, settings: RotationTrigger(minimumNotice: 0))
    XCTAssertEqual(fullSeen.input, .contextExhausted)
    lines += ownersCompact(tokens: 258_400)
    let after = try play(lines, name: "rollout2")
    let seen = observation(after.0, after.1, now: after.2, settings: RotationTrigger(minimumNotice: 0))
    let decision = RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: after.2))
    XCTAssertEqual(decision, .nominal)
  }


  /// ⟲ F3: /new or /resume at 85 %: Codex writes no record, the pane still follows the old rollout, and the Enter lapses on the idle box (#87).
  func testAnEnterWithNoRecordHoldsTheOldCount() throws {
    let read = try play([meta()] + turn(tokens: 219_000))
    var signals = read.0
    for offset in 1...4 {
      signals = signals.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: read.2.addingTimeInterval(Double(offset) * 0.05))
    }
    let enter = read.2.addingTimeInterval(0.3)
    signals = signals.recordingUserInput(isSubmitKey: true, at: enter)
    signals = signals.feedingOutput(Data("x".utf8), at: enter.addingTimeInterval(0.1))
    let now = enter.addingTimeInterval(10)
    let context = VerdictContext(
      writeGate: signals.writeGate(SignalSupport(isCodexWriteEnabled: true)), terminal: signals.terminal,
      claudeBox: ClaudeBoxLook(box: .empty, at: now), codexScreen: .mainConversation)
    let holds = signals.machine.injectionVerdict(for: .handoffRequest, checkpoint: .beforePaste, now: now, context: context).holds
    let pane = RotationPaneReading(
      agent: agent, provider: .codex, state: signals.machine.state, holds: holds, reading: signals.reading(now: now),
      lastCleanTurnEndAt: signals.machine.lastCleanTurnEndAt, isTurnOpen: signals.machine.isTurnOpen,
      dependents: signals.machine.dependents, codexSession: signals.codexSession, isEnterAwaitingCount: signals.isCodexEnterAwaitingCount)
    let seen = RotationObservationMaker.observation(
      pane, work: read.1.work(now: now), protectedOperations: [], owner: nil, settings: RotationTrigger(minimumNotice: 0), isOptedOut: false)
    let decision = RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: now))
    XCTAssertEqual(decision, .nominal, "a request goes into the new thread on the old thread's count")
  }

  /// ⟲ F2: the turn after a `/compact` shows the size again, and from then on it is an ordinary reading: at 90 % a rotation fires.
  func testTheNextTurnsCountEndsThePause() throws {
    var lines = [meta()]
    for _ in 0..<3 { lines += turn(tokens: 90_000) }
    lines += ownersCompact(tokens: 90_000)
    let paused = try play(lines)
    XCTAssertEqual(observation(paused.0, paused.1, now: paused.2, settings: RotationTrigger(minimumNotice: 0)).readingPause, .compactedNoNumberYet)
    lines += turn(tokens: 232_560)
    let after = try play(lines, name: "rollout2")
    let seen = observation(after.0, after.1, now: after.2, settings: RotationTrigger(minimumNotice: 0))
    XCTAssertNil(seen.readingPause)
    let plan = RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .automatic)
    XCTAssertEqual(RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: after.2)), .start(plan, isForced: true))
  }

  /// ⟲ F2: the pause holds the budget only: a compaction Codex started by itself still rotates at its turn's end, with no number yet.
  func testASelfCompactStillRotatesWithNoNumberYet() throws {
    var lines = [meta()]
    lines += turn(tokens: 90_000)
    let id = UUID().uuidString.lowercased()
    lines.append(line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"user"},"model_context_window":258400}"#))
    lines.append(line(#""type":"compacted","payload":{"message":"summary"}"#))
    lines.append(count(15_000))
    lines.append(line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":"done"}"#))
    let read = try play(lines)
    let seen = observation(read.0, read.1, now: read.2, settings: RotationTrigger(minimumNotice: 0))
    XCTAssertEqual(seen.readingPause, .compactedNoNumberYet)
    let plan = RotationPlan(reason: .compaction, origin: .agentWritten, target: nil, initiator: .automatic)
    XCTAssertEqual(RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: read.2)), .start(plan, isForced: false))
  }

  /// ⟲ F3: an Enter's pause ends only with a count stamped after it: one read late, from before it, says nothing of the thread that came. A turn's count ends it, and the mark fires.
  func testACountAfterTheEnterEndsItsPause() throws {
    let lines = [meta()] + turn(tokens: 219_000)
    let rollout = folder.appendingPathComponent("enter.jsonl")
    try lines.reduce(Data(), +).write(to: rollout)
    let enter = clock.addingTimeInterval(1)
    var signals = try signals(rollout: rollout).recordingUserInput(isSubmitKey: true, at: enter)
    XCTAssertTrue(signals.isCodexEnterAwaitingCount)
    signals = signals.draining(now: enter.addingTimeInterval(1)).signals
    XCTAssertTrue(signals.isCodexEnterAwaitingCount, "a count from before the Enter ended it")
    clock = enter
    let handle = try FileHandle(forWritingTo: rollout)
    try handle.seekToEnd()
    for raw in turn(tokens: 232_560) { try handle.write(contentsOf: raw) }
    try handle.close()
    signals = signals.draining(now: clock.addingTimeInterval(1)).signals
    XCTAssertFalse(signals.isCodexEnterAwaitingCount)
  }

  /// ⟲ N22, mutant: any key starting the pause. Only an Enter can change the thread under the reading: a typed letter leaves the reading live.
  func testOnlyAnEnterStartsThePause() throws {
    let read = try play([meta()] + turn(tokens: 219_000))
    let typed = read.0.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: read.2)
    XCTAssertFalse(typed.isCodexEnterAwaitingCount)
    XCTAssertTrue(typed.recordingUserInput(isSubmitKey: true, at: read.2.addingTimeInterval(0.1)).isCodexEnterAwaitingCount)
  }

  /// ⟲ N23, mutant: any count ending the pause. A count with no window says nothing of the thread's size, so it leaves the pause. The next one with a window ends it.
  func testACountWithNoWindowLeavesThePause() throws {
    let rollout = folder.appendingPathComponent("enter-no-window.jsonl")
    try ([meta()] + turn(tokens: 219_000)).reduce(Data(), +).write(to: rollout)
    let enter = clock.addingTimeInterval(1)
    var signals = try signals(rollout: rollout).recordingUserInput(isSubmitKey: true, at: enter)
    clock = enter
    let noWindow = line(#""type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":100}},"rate_limits":null}"#)
    let handle = try FileHandle(forWritingTo: rollout)
    try handle.seekToEnd()
    try handle.write(contentsOf: noWindow)
    signals = signals.draining(now: clock.addingTimeInterval(1)).signals
    XCTAssertTrue(signals.isCodexEnterAwaitingCount, "a count with no window ended it")
    try handle.write(contentsOf: count(100))
    try handle.close()
    signals = signals.draining(now: clock.addingTimeInterval(2)).signals
    XCTAssertFalse(signals.isCodexEnterAwaitingCount)
  }

  /// ⟲ F3: an Enter holds a counted compaction too: `/new` writes nothing, and the fold can't know yet that it speaks of the old thread.
  func testAnEnterHoldsACountedCompactionToo() throws {
    var lines = [meta()]
    let id = UUID().uuidString.lowercased()
    lines.append(line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"user"},"model_context_window":258400}"#))
    lines.append(line(#""type":"compacted","payload":{"message":"summary"}"#))
    lines.append(count(15_000))
    lines.append(line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":"done"}"#))
    let read = try play(lines)
    XCTAssertTrue(read.1.compacted)
    let entered = read.0.recordingUserInput(isSubmitKey: true, at: read.2)
    let seen = observation(entered, read.1, now: read.2.addingTimeInterval(5), settings: RotationTrigger(minimumNotice: 0))
    XCTAssertEqual(seen.readingPause, .enterSinceLastCount)
    XCTAssertEqual(RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: read.2.addingTimeInterval(5))), .nominal)
  }

  /// A turn with a compaction in it, by the fixture's sessions M and G.
  private func compactingTurn(trigger: String, tokens: Int, reply: String = "done") -> [Data] {
    let id = UUID().uuidString.lowercased()
    return [
      line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"\#(trigger)"},"model_context_window":258400}"#),
      count(244_800),
      line(#""type":"compacted","payload":{"message":"summary"}"#),
      count(tokens),
      line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":"\#(reply)"}"#),
    ]
  }

  /// ⟲ Chase's G3 refinement (2026-11-04, "No, wait for 70 %"). Mutant: a compaction during a goal still counts. Codex compacts inside a goal, and the goal ends at about 30 %:
  /// nothing is due and nothing shows. Later at 70 it goes pending as any session does. Mutant: nothing counts. A compaction after the goal still does.
  func testACompactionDuringAGoalWaitsForTheMarks() throws {
    var lines = [meta()]
    lines += turn(tokens: 240_000, trigger: "goal")
    lines += compactingTurn(trigger: "goal", tokens: 40_000)
    lines += turn(tokens: 86_000, reply: "goal done", trigger: "goal")
    let ended = try play(lines)
    let seen = observation(ended.0, ended.1, now: ended.2, settings: RotationTrigger(minimumNotice: 120))
    XCTAssertFalse(seen.isGoalDriven, "the goal is over")
    XCTAssertFalse(seen.work.compacted, "a compaction during the goal counted")
    XCTAssertEqual(ended.0.reading(now: ended.2).usedPercent, 30)
    XCTAssertEqual(RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: ended.2)), .nominal)
    XCTAssertFalse(RotationTriggerPolicy().isGoalCompacting(seen))

    lines += turn(tokens: 184_480)
    let at70 = try play(lines, name: "rollout70")
    let pending = observation(at70.0, at70.1, now: at70.2, settings: RotationTrigger(minimumNotice: 120))
    guard case .waiting(.pending, let plan, .notice, false) = RotationTriggerPolicy().decide(PolicyInput(observation: pending, now: at70.2)) else {
      return XCTFail("\(RotationTriggerPolicy().decide(PolicyInput(observation: pending, now: at70.2)))")
    }
    XCTAssertEqual(plan.reason, .context)
  }

  /// ⟲ A compaction after the goal ended still counts, also in a turn that started while the goal drove, once `/goal pause` took it back.
  func testACompactionAfterTheGoalStillCounts() throws {
    var lines = [meta()]
    lines += turn(tokens: 90_000, trigger: "goal")
    lines += compactingTurn(trigger: "user", tokens: 40_000)
    let read = try play(lines)
    let seen = observation(read.0, read.1, now: read.2, settings: RotationTrigger(minimumNotice: 0))
    XCTAssertTrue(seen.work.compacted)
    let plan = RotationPlan(reason: .compaction, origin: .agentWritten, target: nil, initiator: .automatic)
    XCTAssertEqual(RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: read.2)), .start(plan, isForced: false))

    let id = UUID().uuidString.lowercased()
    var paused = [meta()]
    paused.append(line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"goal"},"model_context_window":258400}"#))
    paused.append(line(#""type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<codex_internal_context source=\"user_goal\">x</codex_internal_context>"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.goal"]}}"#))
    paused.append(line(#""type":"compacted","payload":{"message":"summary"}"#))
    paused.append(count(40_000))
    paused.append(line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","last_agent_message":"done"}"#))
    let afterPause = try play(paused, name: "rollout-paused")
    XCTAssertTrue(afterPause.1.compacted, "the owner took the goal back mid-turn, and Codex compacted after that")
  }

  /// ⟲ G3's edge, mutants: the fold not hearing a goal's turn, and each way one is told not saying so. Chase's ruling: a compaction during a goal doesn't count once the goal ends. A prompt's turn
  /// can compact inside a running goal, and it looks like any other until the goal's next turn starts. That start clears it. With no later goal turn it still counts: `testACompactionAfterTheGoalStillCounts`.
  func testALaterGoalTurnClearsACountedCompaction() throws {
    func goalTurns() -> [(String, [Data])] {
      let (continuation, opening) = (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
      let root = UUID().uuidString.lowercased()
      return [
        ("its trigger", turn(tokens: 60_000, reply: "goal done", trigger: "goal")),
        (
          "its root", [
            line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(continuation)","root_turn_id":"\#(root)","model_context_window":258400}"#),
            count(60_000),
            line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(continuation)","last_agent_message":"goal done"}"#),
          ]
        ),
        (
          "its opening item", [
            line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(opening)","root_turn_id":"\#(opening)","model_context_window":258400}"#),
            line(#""type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<codex_internal_context source=\"goal\">\nContinue\n</codex_internal_context>"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["contextual_user_fragment.goal_context"]}}"#),
            count(60_000),
            line(#""type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(opening)","last_agent_message":"goal done"}"#),
          ]
        ),
      ]
    }
    for (how, goalTurn) in goalTurns() {
      var lines = [meta()]
      lines += turn(tokens: 100_000, trigger: "goal")
      lines += compactingTurn(trigger: "user", tokens: 40_000)
      let name = UUID().uuidString
      XCTAssertTrue(try play(lines, name: name).1.compacted, "\(how): no later goal turn yet, so it counts")
      XCTAssertTrue(try play(lines + turn(tokens: 50_000), name: name + "-plain").1.compacted, "\(how): a plain prompt's turn clears nothing")
      lines += goalTurn
      let ended = try play(lines, name: name + "-2")
      XCTAssertFalse(ended.1.compacted, how)
      let seen = observation(ended.0, ended.1, now: ended.2, settings: RotationTrigger(minimumNotice: 0))
      XCTAssertEqual(RotationTriggerPolicy().decide(PolicyInput(observation: seen, now: ended.2)), .nominal, how)
    }
  }

  /// ⟲ G3's edge, mutant: only what is already counted cleared. A prompt's turn with no end on record, its compaction still undecided, when a goal's turn starts: that goal turn's end must not count it.
  func testAGoalTurnClearsAnUndecidedCompactionToo() throws {
    let id = UUID().uuidString.lowercased()
    var lines = [meta()]
    lines.append(line(#""type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)","root_turn_id":"\#(id)","turn_attribution":{"turn_id":"\#(id)","turn_trigger":"user"},"model_context_window":258400}"#))
    lines.append(line(#""type":"compacted","payload":{"message":"summary"}"#))
    lines += turn(tokens: 60_000, reply: "goal done", trigger: "goal")
    XCTAssertFalse(try play(lines).1.compacted)
  }

  /// ⟲ G3's edge, the gap, mutants: the notice not holding it, and the settle not holding it with no notice. A prompt's turn ends inside a running goal, with the compaction counted, before the goal's
  /// next turn. At the default notice it only goes pending. With a notice of 0 the settle holds it, and a goal's next turn comes in milliseconds. Past the settle, nothing says a goal still runs: the session
  /// is a non-goal session whose compaction counts, and it rotates.
  func testAPromptsTurnInsideAGoalStartsNoRotationInTheGap() throws {
    var lines = [meta()]
    lines += turn(tokens: 100_000, trigger: "goal")
    lines += compactingTurn(trigger: "user", tokens: 40_000)
    let read = try play(lines)
    let ended = clock
    XCTAssertTrue(read.1.compacted)
    func decided(after seconds: TimeInterval, notice: TimeInterval) -> PolicyDecision {
      let now = ended.addingTimeInterval(seconds)
      return RotationTriggerPolicy().decide(PolicyInput(observation: observation(read.0, read.1, now: now, settings: RotationTrigger(minimumNotice: notice)), now: now))
    }
    guard case .waiting(.pending, let plan, .notice, false) = decided(after: 0.1, notice: 120) else { return XCTFail("\(decided(after: 0.1, notice: 120))") }
    XCTAssertEqual(plan.reason, .compaction)
    guard case .waiting(.awaitingSafePoint, _, .idleHold(RotationObservationMaker.rotatingInAMoment), false) = decided(after: 0.1, notice: 0) else { return XCTFail("\(decided(after: 0.1, notice: 0))") }
    guard case .start(let started, false) = decided(after: 1, notice: 0) else { return XCTFail("\(decided(after: 1, notice: 0))") }
    XCTAssertEqual(started.reason, .compaction)
  }

  /// ⟲ An Enter that answered an overlay says nothing of the thread, and a Claude pane never says so.
  func testAnOverlaysEnterAndAClaudePaneHoldNothing() throws {
    let spool = folder.appendingPathComponent("claude-signals.jsonl")
    try Data().write(to: spool)
    let claude = AgentPaneSignals(
      .init(
        agent: "agent-rcx8", generation: 1, subscription: .claudePersonal, spoolPath: spool.path, launchedAt: .distantPast,
        launchVersion: "2.1.310", expectsStatusLine: true)
    ).recordingUserInput(isSubmitKey: true, at: clock)
    XCTAssertFalse(claude.isCodexEnterAwaitingCount)
    let reading = ContextReading(
      provider: .claude, generation: 1, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil, observedAt: nil, source: .none,
      caveats: [.provisionalParser], reason: "x")
    let pane = RotationPaneReading(
      agent: agent, provider: .claude, state: .atPrompt(since: clock), holds: [], reading: reading, lastCleanTurnEndAt: nil, isTurnOpen: false,
      dependents: .none, isEnterAwaitingCount: true)
    XCTAssertNil(RotationObservationMaker.readingPause(of: pane), "Claude's budget is as before")
  }

  /// ⟲ N20, mutant: the reset forgetting the input it told of. The next drain would report the same key again: a false "You typed", and a false end to the wait after Plan mode.
  func testAThreadSwitchDoesNotReportAKeyAgain() {
    let key = clock
    let told = RotationPaneFold(provider: .codex).applying([], lastPromptInputAt: key)
    XCTAssertEqual(told.activity, [.userInput])
    let switched = told.fold.applying([.codexThreadSwitched], lastPromptInputAt: key)
    XCTAssertEqual(switched.activity, [])
    XCTAssertEqual(switched.fold.applying([], lastPromptInputAt: key).activity, [], "the next drain")
  }

  /// ⟲ Thread switch: the fold starts over, and the old thread's model goes with its reading.
  func testAThreadSwitchResetsTheFoldAndTheReading() throws {
    var lines = [meta()]
    for _ in 0..<3 { lines += turn(tokens: 219_000) }
    let before = try play(lines)
    XCTAssertEqual(before.1.turns, 3)
    XCTAssertNotNil(before.0.reading(now: before.2).usedPercent)
    XCTAssertEqual(before.0.codexSession.model, "gpt-6-luna")
    let fresh = folder.appendingPathComponent("rollout-switched.jsonl")
    try meta().write(to: fresh)
    let drained = before.0.followingCLIFile(fresh.path).draining(now: before.2.addingTimeInterval(6))
    XCTAssertEqual(drained.events.filter { $0 == .codexThreadSwitched }.count, 1)
    XCTAssertNil(drained.signals.reading(now: before.2.addingTimeInterval(6)).usedPercent)
    XCTAssertNil(drained.signals.codexSession.model)
    let fold = before.1.applying(drained.events, lastPromptInputAt: nil).fold
    XCTAssertEqual(fold.work(now: before.2), GenerationWork(turns: 0, workingTime: 0, compacted: false))
    XCTAssertEqual(drained.signals.draining(now: before.2.addingTimeInterval(7)).events.filter { $0 == .codexThreadSwitched }.count, 0, "once")
  }
}
