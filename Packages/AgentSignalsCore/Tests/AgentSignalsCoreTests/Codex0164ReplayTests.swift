import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// The CX1 fixtures (codex-cli 0.164.0, lane-cx1, 2026-11-02; docs/evidence/codex-0164-recheck-2026-11-02.md): the
/// real TUI against a local Responses stand-in, no real model. Each record names its `session` and its `turn`
/// (`launch`, then the turn's label); the first line is the file's own note. Ids are fake; long texts keep their head.
enum Cx1Fixture {
  static let path = "codex/cx1-0164-rollout-turns.jsonl"
  static let screensPath = "codex/cx1-0164-screens.txt"
  /// The window 0.164 reports for gpt-6-luna: 272,000 × 95 %.
  static let window = 258_400
  /// Where 0.164 compacts on its own: 272,000 × 9/10, `active_context_tokens >= limit` (session C, `compact-*` runs).
  static let autoCompactTokens = 244_800

  /// The records of `session` in file order: all of them, or those of `turns` only.
  static func records(
    session: String, turns: Set<String>? = nil, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [Data] {
    let found = try Fixture.lines(path, file: file, line: line).filter { raw in
      let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
      guard fields?["session"] as? String == session, let turn = fields?["turn"] as? String else { return false }
      return turns?.contains(turn) ?? true
    }
    if found.isEmpty { XCTFail("no CX1 records for \(session) \(turns ?? [])", file: file, line: line) }
    return found
  }

  /// Every session's records, the file's note left out.
  static func allRecords(file: StaticString = #filePath, line: UInt = #line) throws -> [Data] {
    try Fixture.lines(path, file: file, line: line).filter { raw in
      ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["session"] != nil
    }
  }
}

/// CX1 row by row: every Codex record and screen shape Corc reads, replayed from 0.164.0 at zero spend. Each test
/// states what 0.164 did and pins that Corc reads it the way the 0.161 evidence says it should.
final class Codex0164ReplayTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func parsed(_ lines: [Data]) -> [CodexRolloutLine] {
    lines.map(CodexRolloutRecordParser.parse(line:))
  }

  /// The lifecycle signals `lines` give, one short word each, in file order.
  private func words(_ lines: [Data]) -> [String] {
    parsed(lines).compactMap { line in
      line.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0)).map { Self.word($0.kind) }
    }
  }

  private static func word(_ kind: AgentSignal.Kind) -> String {
    switch kind {
    case .turnStarted(_, let isContinuation): isContinuation ? "continuation" : "started"
    case .turnEnded(let end): "ended:\(end.replyHead ?? "nil")"
    case .turnAborted: "aborted"
    case .turnFailed(let failure): "failed:\(failure.error)"
    case .promptRecorded: "prompt"
    case .goalCommand: "goalCommand"
    case .limitReported: "limit"
    case .compactionFinished: "compacted"
    case .unrecognized(let reason): "unrecognized:\(reason)"
    default: "other:\(kind)"
    }
  }

  /// A whole session followed as the App follows a rollout.
  private func pane(_ session: String, now: Date) throws -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let text = try Cx1Fixture.records(session: session).map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
    try folder.write("rollout.jsonl", text)
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "0.164.0", expectsStatusLine: false)
    )
    .followingCLIFile(folder.path("rollout.jsonl")) { _ in Clock.at(1) }
    .draining(now: now)
  }

  private func time(_ line: Data) throws -> Date {
    try XCTUnwrap(CodexRolloutRecordParser.parse(line: line).at)
  }

  // MARK: Records

  /// ⟲ Every 0.164 record parses: none malformed, and each kind Corc doesn't read is one this list names, with no
  /// signal. 0.164's new kinds (`additional_tools`, `world_state`, `token_usage_record`, `thread_goal_updated`, and so
  /// on) land here. A renamed `task_started` would land here too (A4): the list is what CX6's self-check builds on.
  func testEveryRecordParsesAndEveryOtherKindIsKnown() throws {
    let lines = parsed(try Cx1Fixture.allRecords())
    XCTAssertEqual(lines.count, 431, "the fixture moved")
    var others: Set<String> = []
    for line in lines {
      if case .malformed(let reason) = line.record { XCTFail(reason) }
      guard case .other(let type) = line.record else { continue }
      others.insert(type)
      XCTAssertNil(line.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0)), type)
    }
    XCTAssertEqual(
      others,
      [
        "world_state", "turn_context", "token_usage_record", "response_item", "response_item/message/developer",
        "event_msg/thread_settings_applied", "event_msg/item_completed", "event_msg/thread_goal_updated",
      ])
    XCTAssertEqual(
      parsed(try Cx1Fixture.records(session: "A", turns: ["launch"])).first?.record,
      .sessionMeta(cliVersion: "0.164.0", threadID: "00000000-0000-4000-8000-0000000c0001", cwd: "/private/tmp/corc-cx/turn/repo"))
  }

  /// ⟲ Session A, one turn after another: the production write's turn; a steer in one turn (one end, two prompts:
  /// 0.164's steer cuts the running answer off, and the end's reply is the steer's); an approved command; Esc,
  /// `turn_aborted` and no end; `/compact`, its own turn with a null reply.
  func testTheTurnRecordsGiveTheSameSignals() throws {
    let lines = try Cx1Fixture.records(session: "A")
    XCTAssertEqual(
      words(lines),
      [
        "started", "prompt", "ended:T1-REPLY",
        "started", "prompt", "prompt", "ended:T2-STEER-DONE",
        "started", "prompt", "ended:T3-DONE",
        "started", "prompt", "aborted",
        "started", "compacted", "ended:nil",
        "started", "prompt", "ended:T5-AFTER-DONE",
      ])
  }

  /// ⟲ Every session through the pane, as the App follows a rollout: a turn end is settling, then settled; the
  /// self-check passes; 0.164's new kinds raise no finding and no `unrecognized`. Nothing in a session is a false stop
  /// (CX6's false-positive guard starts here). K2 was killed mid-turn: its turn stays open, and the check waits for an end.
  func testEverySessionPassesThePaneAndItsSelfCheck() throws {
    for session in ["A", "G", "S", "O", "E", "L", "C", "M", "K1", "K3"] {
      let last = try XCTUnwrap(try Cx1Fixture.records(session: session).last)
      let end = try time(last)
      let (signals, events) = try pane(session, now: end.addingTimeInterval(5))
      XCTAssertEqual(signals.selfCheck.result, .passed, session)
      XCTAssertEqual(signals.machine.turnSettle(now: end.addingTimeInterval(5)), .settled, session)
      guard case .settling = signals.machine.turnSettle(now: end.addingTimeInterval(0.1)) else {
        return XCTFail("\(session): \(signals.machine.turnSettle(now: end.addingTimeInterval(0.1)))")
      }
      let unrecognized = events.compactMap { event -> AgentSignal? in
        if case .signal(let signal) = event, case .unrecognized = signal.kind { return signal }
        return nil
      }
      XCTAssertEqual(unrecognized, [], session)
    }
    let killed = try time(try XCTUnwrap(try Cx1Fixture.records(session: "K2").last))
    let (open, _) = try pane("K2", now: killed.addingTimeInterval(5))
    XCTAssertEqual(open.machine.turnSettle(now: killed.addingTimeInterval(5)), .turnRunning)
    XCTAssertEqual(open.selfCheck.result, .pending(["a Codex turn end", "a Codex token count"]))
  }

  /// ⟲ The first turn's `thread_settings_applied` (new on 0.164: it also comes inside the first turn) is the thread's
  /// own, and reads as the settings line it is. A fork's copy still ends at the fork's own line.
  func testTheFirstTurnsSettingsLineIsTheThreadsOwn() throws {
    let raw = try Cx1Fixture.records(session: "A", turns: ["T1"])
    let settings = try XCTUnwrap(raw.first { CodexRolloutRecordParser.parse(line: $0).record.isThreadSettingsApplied })
    XCTAssertEqual(CodexRolloutRecordParser.threadSettingsOwner(line: settings), "00000000-0000-4000-8000-0000000c0001")
  }

  /// ⟲ Goals. The owner's `/goal`: `user.goal` outside any turn, then a turn whose root is itself, told by its goal
  /// item. The model's `create_goal`: a chain, 2 ms after the turn end (0.161: 7 ms), root = the earlier turn. Every
  /// gap stays inside the settle window, and the machine shows a running turn once the continuation's start is read.
  func testAGoalTurnStartsWithNoInputInsideTheSettleWindow() throws {
    XCTAssertEqual(
      words(try Cx1Fixture.records(session: "G")),
      ["goalCommand", "started", "ended:G1-DONE", "started", "prompt", "ended:G2-ONE", "continuation", "ended:G2-TWO"])
    let ended = try XCTUnwrap(try Cx1Fixture.records(session: "G", turns: ["G2a"]).last)
    let next = try XCTUnwrap(try Cx1Fixture.records(session: "G", turns: ["G2b"]).first { line in
      if case .turnStarted = CodexRolloutRecordParser.parse(line: line).record { return true }
      return false
    })
    let gap = try time(next).timeIntervalSince(try time(ended))
    XCTAssertGreaterThanOrEqual(gap, 0)
    XCTAssertLessThan(gap, AgentInputStateMachine.codexTurnSettleSeconds)
    let end = try time(ended)
    let upToEnd = try Cx1Fixture.records(session: "G", turns: ["launch", "G1", "G2a"])
    let signals = parsed(upToEnd).compactMap { $0.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0)) }
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(signals)
    XCTAssertEqual(machine.injectionVerdict(for: .message, now: end.addingTimeInterval(0.001), context: openContext()).holds, [.turnSettling])
    let continued = signals + parsed([next]).compactMap { $0.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0)) }
    let running = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(continued)
    XCTAssertEqual(
      running.injectionVerdict(for: .message, now: end.addingTimeInterval(AgentInputStateMachine.codexTurnSettleSeconds), context: openContext()).holds,
      [.agentWorking])
  }

  /// ⟲ The owner's `/goal` as its first turn: the pane says the turn started on its own, so no owner prompt is
  /// expected of it (C0b3), through the whole-session path.
  func testTheOwnersFirstGoalTurnReadsAsStartedOnItsOwn() throws {
    let last = try time(try XCTUnwrap(try Cx1Fixture.records(session: "G").last))
    let (signals, events) = try pane("G", now: last.addingTimeInterval(5))
    XCTAssertEqual(signals.selfCheck.result, .passed)
    let continuations = events.filter { event in
      if case .signal(let signal) = event, case .turnStarted(_, true) = signal.kind { return true }
      return false
    }
    XCTAssertEqual(continuations.count, 2, "the owner's goal turn and the model's chain")
  }

  /// ⟲ A sub-agent: the model's `spawn_agent` (namespace `collaboration`) and its `SubAgentActivity` items each say
  /// the session has a second thread.
  func testASubAgentIsSeenInTheMainRollout() throws {
    let lines = parsed(try Cx1Fixture.records(session: "S", turns: ["S1"]))
    XCTAssertEqual(lines.filter { $0.record == .subAgentThread }.count, 3, "the call, started, completed")
    let last = try time(try XCTUnwrap(try Cx1Fixture.records(session: "S").last))
    let (signals, _) = try pane("S", now: last.addingTimeInterval(5))
    XCTAssertTrue(signals.codexThread.hasSubAgent)
  }

  /// ⟲ A limit on the stand-in (CX5 owns the reader and the real hit stays owed): `task_complete` with
  /// `codex_error_info: "usage_limit_exceeded"`, a failed turn naming the hit; no limit report, as the token count
  /// carried no `rate_limit_reached_type`; the record has no reset, though the token count before it does. The typed
  /// prompt after the reset is one new turn: 0.164 sent nothing by itself in the 30 s past the reset.
  func testAUsageLimitEndsTheTurnFailedAndNothingResumesByItself() throws {
    XCTAssertEqual(
      words(try Cx1Fixture.records(session: "L")),
      ["started", "prompt", "ended:L0-DONE", "started", "prompt", "failed:usage_limit_exceeded", "started", "prompt", "ended:L2-DONE"])
    let lines = parsed(try Cx1Fixture.records(session: "L", turns: ["L1"]))
    guard let hit = lines.compactMap({ line -> UsageLimitHit? in
      if case .turnFailed(let failure)? = line.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))?.kind,
        case .usageLimit(let hit) = failure.kind
      {
        return hit
      }
      return nil
    }).first else { return XCTFail("no limit hit") }
    XCTAssertNil(hit.resetsAt, "CX5: the reset is only in the token count before it")
    let full = lines.compactMap { line -> CodexRateWindow? in
      if case .tokenCount(let count) = line.record { return count.rateLimits?.primary }
      return nil
    }.last
    XCTAssertEqual(full?.usedPercent, 100)
    XCTAssertEqual(full?.windowMinutes, 300)
    XCTAssertNotNil(full?.resetsAt)
    // The hit holds every write, until the owner's own next turn ends clean.
    let signals = parsed(try Cx1Fixture.records(session: "L", turns: ["launch", "L0", "L1"])).compactMap {
      $0.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))
    }
    let blocked = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(signals)
    guard case .limitBlocked = blocked.state else { return XCTFail("\(blocked.state)") }
  }

  /// ⟲ Codex compacts on its own at 244,800 tokens, at the next turn's start, before its prompt record (session C), or
  /// inside a running turn, after a tool round (session M): `compacted` inside a turn that keeps running to its own
  /// end. On Corc's formula that
  /// limit reads 94 %, past the 70 and 90 marks: a session that grows bit by bit rotates first. One tool round's jump
  /// can still pass all three with no turn end between: Codex compacts first (CX8's list).
  func testCodexCompactsOnItsOwnPastCorcsMarks() throws {
    XCTAssertEqual(words(try Cx1Fixture.records(session: "C")), ["started", "prompt", "ended:C3-DONE", "started", "compacted", "prompt", "ended:N3-DONE"])
    XCTAssertEqual(words(try Cx1Fixture.records(session: "M")), ["started", "prompt", "compacted", "ended:COMPACT-SUMMARY"])
    XCTAssertEqual(CodexContextFormula.usedPercent(windowTokens: Cx1Fixture.window, lastTotalTokens: Cx1Fixture.autoCompactTokens), 94)
    XCTAssertEqual(CodexContextFormula.usedPercent(windowTokens: Cx1Fixture.window, lastTotalTokens: 232_560), 90)
    let reportedWindows = parsed(try Cx1Fixture.records(session: "C")).compactMap { line -> Int? in
      if case .tokenCount(let count) = line.record { return count.windowTokens }
      return nil
    }
    XCTAssertEqual(Set(reportedWindows), [Cx1Fixture.window])
    let lines = parsed(try Cx1Fixture.records(session: "C", turns: ["C0"]))
    let before = lines.compactMap { line -> Int? in
      if case .tokenCount(let count) = line.record { return count.lastTotalTokens }
      return nil
    }
    XCTAssertEqual(before, [Cx1Fixture.autoCompactTokens])
  }

  /// ⟲ SIGTERM: mid-turn the rollout ends with the turn open, no end record; right after a turn end it stays closed.
  func testASignalLeavesATurnOpenOnlyMidTurn() throws {
    XCTAssertEqual(words(try Cx1Fixture.records(session: "K2")), ["started", "prompt"])
    XCTAssertEqual(words(try Cx1Fixture.records(session: "K3")), ["started", "prompt", "ended:K3-DONE"])
    let open = parsed(try Cx1Fixture.records(session: "K2")).compactMap {
      $0.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))
    }
    XCTAssertEqual(AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(open).turnSettle(now: Clock.at(99)), .turnRunning)
  }

  /// ⟲ The kickoff after `--` starts its turn with no key: a first turn with an owner's prompt, like a typed one.
  func testAKickoffIsAnOrdinaryFirstTurn() throws {
    XCTAssertEqual(words(try Cx1Fixture.records(session: "K1")).prefix(2), ["started", "prompt"])
  }

  /// ⟲ Approvals write no record of their own: nothing between the `exec` call and the tool's end in T3, and Esc at an
  /// approval is a plain `turn_aborted` (O1); a patch that fails is still one turn (O2).
  func testAnApprovalWritesNoRecord() throws {
    let t3 = try Cx1Fixture.records(session: "A", turns: ["T3"])
    let kinds = t3.map { raw -> String in
      let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
      let payload = fields?["payload"] as? [String: Any]
      return [fields?["type"] as? String, payload?["type"] as? String].compactMap { $0 }.joined(separator: "/")
    }
    let call = try XCTUnwrap(kinds.firstIndex(of: "response_item/custom_tool_call"))
    XCTAssertEqual(Array(kinds[(call + 1)...(call + 2)]), ["token_usage_record", "event_msg/item_completed"])
    let gap = try time(t3[call + 2]).timeIntervalSince(try time(t3[call + 1]))
    XCTAssertGreaterThan(gap, 8, "the overlay held for 8 s with nothing written")
    XCTAssertEqual(words(try Cx1Fixture.records(session: "O", turns: ["O1"])), ["started", "prompt", "aborted"])
    XCTAssertEqual(words(try Cx1Fixture.records(session: "O", turns: ["O2"])), ["started", "prompt", "ended:O2-DONE"])
  }

  // MARK: Paste echo

  /// The T1 write of `a-T1-write-1b`: a preface, then a body of exactly `scalars` Unicode scalars once framed.
  private func injection(bodyScalars scalars: Int) throws -> PromptInjection {
    let line = try PromptLine.messagePreface(id: "c0b1a2b3c4d5e6f7", sender: "claude-peer 7Q2K").get()
    let nonce = "b0d7e1f2a3c4"
    let frame = BodyFrame.startLine(nonce, size: 2_000).unicodeScalars.count + BodyFrame.endLine(nonce).unicodeScalars.count + 3
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody(String(repeating: "x", count: scalars - frame)).get(), nonce: nonce).get()
    XCTAssertEqual(body.text.unicodeScalars.count, scalars)
    return try PromptInjection.make(line: line, body: body).get()
  }

  /// ⟲ 0.164's paste echo gets the Enter: the preface wrapped over three lines, `[Pasted Content 2033 chars]` right
  /// after it with no space, and its N the body's scalars. The preface alone gets none.
  func testThePasteEchoGetsTheEnter() throws {
    let write1b = try CodexScreenFixture.screen("a-T1-write-1b", in: Cx1Fixture.screensPath)
    let write1a = try CodexScreenFixture.screen("a-T1-write-1a", in: Cx1Fixture.screensPath)
    XCTAssertTrue(write1b.rows.contains { $0.contains("c0b1a2b3c4d5e6f7.[Pasted Content 2033 chars]") }, "the fixture moved")
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.turnStarted(), at: 1), signal(.promptRecorded(markers: []), at: 1.1),
      signal(.turnEnded(TurnEnd(replyHead: "ok", replyLength: 2)), at: 5),
    ])
    let before = TerminalModeTracker.readyForPaste()
    func decide(_ screen: PaneScreen) throws -> EnterGuard.Decision {
      let shown = screen.rows.joined(separator: "\n")
      return EnterGuard.decide(
        machine: machine, kind: .message, injection: try injection(bodyScalars: 2_033), pasteStartedAt: Clock.at(10),
        pasteMark: before.mark, now: Clock.at(10.4),
        context: openContext(terminal: before.feeding(Data(shown.utf8), at: Clock.at(10.1))))
    }
    XCTAssertEqual(try decide(write1b), .sendEnter(Data([0x0D])))
    XCTAssertEqual(try decide(write1a), .withhold("The pasted message body did not show in the session."))
  }

  /// ⟲ The threshold holds: 1,000 inline, 1,001 collapsed. N counts scalars after CRLF → LF: a combining mark and a
  /// skin tone count alone (`PromptSanitizer` makes the same text, `collapsedPasteEcho` the same words).
  func testThePasteThresholdAndItsCount() throws {
    let rows = { (name: String) throws -> [String] in
      try CodexScreenFixture.screen(name, in: Cx1Fixture.screensPath).rows
    }
    XCTAssertFalse(try rows("p-paste-1000").contains { $0.contains("Pasted Content") })
    XCTAssertTrue(try rows("p-paste-1001").contains { $0.contains("[Pasted Content 1001 chars]") })
    // Built at run time: the bytes a tool's input would decode.
    let tail = "e" + String(UnicodeScalar(0x301)!) + " " + String(UnicodeScalar(0x1F44D)!) + String(UnicodeScalar(0x1F3FD)!)
    let text = "line one\r\n" + String(repeating: "x", count: 1_190) + " · " + tail
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody(text).get(), nonce: "b0d7e1f2a3c4").get()
    let frame = BodyFrame.startLine("b0d7e1f2a3c4", size: 1_207).unicodeScalars.count + BodyFrame.endLine("b0d7e1f2a3c4").unicodeScalars.count + 3
    XCTAssertEqual(body.text.unicodeScalars.count - frame, 1_207, "the same count, frame apart")
    let echo = "[Pasted Content \(body.text.unicodeScalars.count - frame) chars]"
    XCTAssertTrue(try rows("p-paste-crlf-emoji-1215").contains { $0.contains(echo) })
  }

  // MARK: Screens

  /// What each 0.164 screen reads as, with what the pane's rollout says then.
  private struct Expected {
    let reading: CodexScreenReading
    var hasHadSubAgent = false
    var threadName: String?
  }

  private static let hidden = CodexScreenReading.cannotTell(.inputBoxHidden)
  private static let main = CodexScreenReading.mainConversation
  private static let login = "Fix the login bug"
  private static let sub = CodexScreenReading.subAgent(label: "`/root/cx1_sub`")

  private static let expectedScreens: [String: Expected] = [
    // Turns: the production write's composer, streaming, the exec overlay, Esc, /compact.
    "a-A-ready": .init(reading: main),
    "a-T1-write-1a": .init(reading: main),
    "a-T1-write-1b": .init(reading: main),
    "a-T1-after": .init(reading: main, threadName: login),
    "a-T2-streaming": .init(reading: main, threadName: login),
    "a-T3-exec-approval": .init(reading: .approval(.exec), threadName: login),
    "a-T3-after": .init(reading: main, threadName: login),
    "a-T4-streaming": .init(reading: main, threadName: login),
    "a-T4-aborted": .init(reading: main, threadName: login),
    "a-T5-compacted": .init(reading: main, threadName: login),
    // A right-hand note on the status row.
    "g-G1-goal-footer": .init(reading: main),
    "g-G2-two": .init(reading: main, threadName: "Goal test"),
    // Sub-agents: as 0.161.
    "s-main-one-conversation-idle": .init(reading: main),
    "s-main-titled-idle": .init(reading: main, threadName: login),
    "s-main-labeled-working": .init(reading: main, hasHadSubAgent: true, threadName: login),
    "s-main-slash-popup": .init(reading: main, hasHadSubAgent: true, threadName: login),
    "s-picker-open": .init(reading: hidden, hasHadSubAgent: true, threadName: login),
    "s-picker-subagent-row": .init(reading: hidden, hasHadSubAgent: true, threadName: login),
    "s-subagent-view": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-subagent-draft": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-subagent-idle": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-subagent-shortcuts": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-subagent-after-esc": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-subagent-after-esc2": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-subagent-80": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-subagent-60": .init(reading: .subAgent(label: nil), hasHadSubAgent: true, threadName: login),
    "s-subagent-40": .init(reading: .subAgent(label: nil), hasHadSubAgent: true, threadName: login),
    "s-main-after-alt-left": .init(reading: main, hasHadSubAgent: true, threadName: login),
    "s-sub-after-alt-right": .init(reading: sub, hasHadSubAgent: true, threadName: login),
    "s-main-back": .init(reading: main, hasHadSubAgent: true, threadName: login),
    "s-main-80": .init(reading: .cannotTell(.statusLineCut), hasHadSubAgent: true, threadName: login),
    "s-main-60": .init(reading: .cannotTell(.statusLineCut), hasHadSubAgent: true, threadName: login),
    "s-main-40": .init(reading: .cannotTell(.statusLineCut), hasHadSubAgent: true, threadName: login),
    "s-main-labeled-idle": .init(reading: main, hasHadSubAgent: true, threadName: login),
    // Pickers, the effort animation's frames.
    "e-main-titled-120": .init(reading: main, threadName: login),
    "e-model-picker": .init(reading: hidden, threadName: login),
    "e-effort-picker": .init(reading: hidden, threadName: login),
    "e-effort-picker-more": .init(reading: hidden, threadName: login),
    "e-main-ultra-120": .init(reading: main, threadName: login),
    "e-resume-picker": .init(reading: hidden, threadName: login),
    "e-after-resume-esc": .init(reading: main, threadName: login),
    "e-status": .init(reading: main, threadName: login),
    "e-f2-warnings": .init(reading: hidden, threadName: login),
    "e-frame-slide-first": .init(reading: main, threadName: login),
    "e-frame-slide-shifted": .init(reading: .cannotTell(.statusLineMoving), threadName: login),
    "e-frame-slide-cut": .init(reading: .cannotTell(.statusLineMoving), threadName: login),
    "e-frame-letters": .init(reading: .cannotTell(.statusLineMoving), threadName: login),
    "e-frame-fade-in": .init(reading: main, threadName: login),
    // The approval overlays: every shape holds. CX3 reads them; today they read as a covered box.
    "o-O1-exec-overlay": .init(reading: .approval(.exec)),
    "o-O2-patch-overlay": .init(reading: .approval(.patch)),
    "o-O3-mcptool-overlay": .init(reading: .approval(.mcpTool)),
    "o-O3-mcptool-after-key": .init(reading: main),
    "f-O4-elicit-form": .init(reading: .approval(.form)),
    "f-O4-elicit-typed": .init(reading: .approval(.form)),
    "f-O4-elicit-after-enter": .init(reading: main),
    // A limit: a banner over the box, a warning on the hint row. The limit's own hold decides, not this reader.
    "l-L0-after": .init(reading: main, threadName: "Limit test"),
    "l-L1-limit": .init(reading: main, threadName: "Limit test"),
    "l-L1-after-reset": .init(reading: main, threadName: "Limit test"),
    // Trust dialogs: repo, worktree, a plain folder with its own .codex; a plain one shows none.
    "t-first-repo": .init(reading: hidden),
    "t-first-worktree": .init(reading: hidden),
    "t-first-plain": .init(reading: main),
    "t-own-codex": .init(reading: hidden),
    "n-plain-launch-after-3": .init(reading: hidden),
    "r-pane-c-recap": .init(reading: main),
    "r-profile-stub-recap": .init(reading: main, threadName: "Recap test"),
    "p-paste-1000": .init(reading: main),
    "p-paste-1001": .init(reading: main),
    "p-paste-crlf-emoji-1215": .init(reading: main),
  ]

  /// ⟲ Every captured 0.164 screen reads as it should. The list is exact: a new capture needs a row here. Positive
  /// proof of the main conversation is what a Codex write needs (I2): no overlay, picker, dialog or animation frame
  /// with a moved row may read as main. A frame whose row didn't move reads as a whole row, and the key hold covers it.
  func testEveryScreenReadsAsCaptured() throws {
    let screens = try CodexScreenFixture.screens(in: Cx1Fixture.screensPath)
    XCTAssertEqual(Set(screens.keys).symmetricDifference(Self.expectedScreens.keys), [])
    for (name, screen) in screens {
      let expected = try XCTUnwrap(Self.expectedScreens[name], name)
      XCTAssertEqual(
        CodexScreenReader.read(screen, hasHadSubAgent: expected.hasHadSubAgent, threadName: expected.threadName),
        expected.reading, name)
    }
  }

  /// ⟲ The elicitation form is the one overlay with a visible cursor, in a row that looks like input. It must still not
  /// read as the main conversation, with or without the `•` row above it that stops the prompt search today: a form
  /// drawn right under the owner's prompt row reads as no status line.
  func testAnElicitationFormNeverReadsAsMain() throws {
    let form = try CodexScreenFixture.screen("f-O4-elicit-form", in: Cx1Fixture.screensPath)
    XCTAssertTrue(form.isCursorVisible, "the fixture moved")
    XCTAssertEqual(CodexScreenReader.read(form, hasHadSubAgent: false, threadName: nil), .approval(.form))
    var rows = form.rows
    for index in rows.indices where rows[index].hasPrefix("• ") || rows[index].hasPrefix("    + ") { rows[index] = "" }
    let promptRow = 5
    rows[promptRow] = "› O4-PROMPT ask"
    // CX3 reads the form as itself. The same screen with its `Field` row gone is a form Corc has never seen: still not main.
    let fieldRow = rows.firstIndex { $0.hasPrefix("  Field ") } ?? 0
    rows[fieldRow] = ""
    let withNoCell = PaneScreen(
      rows: rows, cursorRow: form.cursorRow, cursorColumn: form.cursorColumn, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(CodexScreenReader.read(withNoCell, hasHadSubAgent: false, threadName: nil), .cannotTell(.noStatusLine))
  }
}
