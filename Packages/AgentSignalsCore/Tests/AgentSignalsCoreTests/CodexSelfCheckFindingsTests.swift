import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX6 round B (A4): unknown rollout types parse to `.other` with no note, so a renamed record is invisible. A Codex pane's
/// self-check now finds what such a rename leaves behind, in a generation's live lines only, and a `.pending` Codex pane takes
/// one write at most. Replays of the CX1 and CX5 fixtures at zero spend, with records changed the way an update would.
final class CodexSelfCheckFindingsTests: XCTestCase {
  private var folders: [TempFolder] = []
  private let writesOn = SignalSupport(isCodexWriteEnabled: true)

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func text(_ lines: [Data]) -> String {
    lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
  }

  /// A pane that follows `lines`, launched at `launchedAt`.
  private func pane(_ lines: [Data], launchedAt: Date = Clock.at(0)) throws -> AgentPaneSignals {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("rollout.jsonl", text(lines))
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: launchedAt, launchVersion: "0.164.0", expectsStatusLine: false)
    )
    .followingCLIFile(folder.path("rollout.jsonl"), recordsFrom: launchedAt) { _ in Clock.at(1) }
    .draining(now: Clock.at(1_000_000)).signals
  }

  /// `lines` with each `event_msg` of `kind` renamed to `name`.
  private func renaming(_ kind: String, to name: String, in lines: [Data]) -> [Data] {
    lines.map { Data(String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\"\(kind)\"", with: "\"\(name)\"").utf8) }
  }

  /// `lines` with `field` gone from the payload of each record of `kind`.
  private func dropping(_ field: String, of kind: String, in lines: [Data]) throws -> [Data] {
    try lines.map { line in
      var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
      guard var payload = fields["payload"] as? [String: Any],
        fields["type"] as? String == kind || payload["type"] as? String == kind
      else { return line }
      if field.hasPrefix("info."), var info = payload["info"] as? [String: Any] {
        info[String(field.dropFirst(5))] = nil
        payload["info"] = info
      } else {
        payload[field] = nil
      }
      fields["payload"] = payload
      return try JSONSerialization.data(withJSONObject: fields)
    }
  }

  private func findings(_ signals: AgentPaneSignals) -> [String] {
    if case .failed(let findings) = signals.selfCheck.result { return findings }
    return []
  }

  // MARK: A renamed `task_started`

  private func renamedStart(_ turns: Set<String>) throws -> [Data] {
    renaming("task_started", to: "turn_began", in: try Cx1Fixture.records(session: "A", turns: turns))
  }

  /// ⟲ A4, mutant "the renamed-`task_started` replay passing": the first turn's token count comes with no turn open: a finding,
  /// and the write after that first one holds in its words, whichever write it is.
  func testARenamedTaskStartedHoldsTheSecondWrite() throws {
    let launch = try pane(try renamedStart(["launch"]))
    XCTAssertEqual(launch.writeGate(writesOn), .allowed, "the first write starts the first turn")
    let signals = try pane(try renamedStart(["launch", "T1"]))
    XCTAssertEqual(findings(signals), [CodexTurnShape.countOutsideATurn])
    XCTAssertEqual(
      signals.writeGate(writesOn),
      .paused(.contractChanged(.codex, version: "0.164.0", findings: [CodexTurnShape.countOutsideATurn])))
    XCTAssertEqual(signals.reading(now: Clock.at(1_000_000)).caveats, [.signalsChanged])
  }

  /// ⟲ Mutant "no end finding": from the second turn on, an end closes nothing. Only that end finds it here: this replay's token
  /// counts are renamed too, so the first finding can't stand in.
  func testATurnEndThatClosesNoTurnIsAFindingAfterTheFirstTurn() throws {
    let lines = renaming("token_count", to: "tokens_counted", in: try renamedStart(["launch", "T1", "T2"]))
    XCTAssertEqual(findings(try pane(lines)), [CodexTurnShape.closesNothing])
    let first = renaming("token_count", to: "tokens_counted", in: try renamedStart(["launch", "T1"]))
    XCTAssertEqual(findings(try pane(first)), [], "the first end may close a turn begun before the reading")
  }

  // MARK: What is normal

  /// ⟲ The false-positive guard, mutant "a record outside a turn counts": every CX1 session and every CX5 limit session, its
  /// live lines all read: no finding. `session_meta`, `thread_settings_applied`, `user.goal`, `thread_goal_updated` and an
  /// `item_completed McpToolCall` right after an end are outside a turn and normal; a limit's own counts have a null `info`.
  func testNoRealRolloutRaisesAFinding() throws {
    for session in ["A", "G", "S", "O", "E", "L", "C", "M", "K1", "K2", "K3"] {
      XCTAssertEqual(findings(try pane(try Cx1Fixture.records(session: session))), [], session)
    }
    let limits = try Fixture.lines("codex/cx5-0164-limit-records.jsonl").filter { raw in
      ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["type"] != nil
    }
    XCTAssertGreaterThan(limits.count, 10)
    let sessions = Dictionary(grouping: limits) { raw in
      ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["session"] as? String ?? ""
    }
    for (name, lines) in sessions {
      XCTAssertEqual(findings(try pane(lines)), [], name)
    }
    let older = try Fixture.lines("codex/c0b2-rollout-turns.jsonl").filter { raw in
      ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["type"] != nil
    }
    let olderSessions = Dictionary(grouping: older) { raw in
      ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["session"] as? String ?? ""
    }
    XCTAssertGreaterThan(olderSessions.count, 1)
    for (name, lines) in olderSessions {
      XCTAssertEqual(findings(try pane(lines)), [], "0.161 \(name)")
    }
  }

  /// ⟲ Mutant "a count that only brings limits speaks": a count with no window, as a limit writes, reads as nothing of a turn:
  /// a first hit is the worst moment for a stop with no override.
  func testACountThatOnlyBringsLimitsRaisesNothingOutsideATurn() {
    let limits = CodexRolloutRecord.tokenCount(CodexTokenCount(windowTokens: nil, lastTotalTokens: nil, rateLimits: nil))
    XCTAssertNil(CodexTurnShape().observing(limits).finding)
    let counted = CodexRolloutRecord.tokenCount(CodexTokenCount(windowTokens: 258_400, lastTotalTokens: 1, rateLimits: nil))
    XCTAssertEqual(CodexTurnShape().observing(counted).finding, CodexTurnShape.countOutsideATurn)
  }

  /// ⟲ The `.other` baseline: an item Codex completes right after a turn's end is one of the known kinds, and raises nothing.
  func testAnMcpItemRightAfterATurnEndRaisesNothing() throws {
    let lines = try Cx1Fixture.records(session: "O")
    let ends = lines.indices.filter {
      if case .turnCompleted = CodexRolloutRecordParser.parse(line: lines[$0]).record { return true }
      return false
    }
    let after = ends.compactMap { $0 + 1 < lines.count ? lines[$0 + 1] : nil }
    let items = after.filter { String(decoding: $0, as: UTF8.self).contains("McpToolCall") }
    XCTAssertFalse(items.isEmpty, "the replay lost its McpToolCall right after an end")
    XCTAssertEqual(findings(try pane(lines)), [])
  }

  // MARK: Live lines only

  /// ⟲ Mutant "a resumed session's old lines firing a finding": an earlier process's lines, its version's shape whatever it
  /// was, never count: a count outside a turn, an end that closes nothing, a record with a field gone. The live ones read clean.
  func testAResumedSessionsOldLinesFireNothing() throws {
    let history = try dropping("turn_id", of: "task_started", in: try renamedStart(["launch", "T1", "T2"]))
    let live = try Cx1Fixture.records(session: "A", turns: ["T3"])
    let liveFrom = try XCTUnwrap(CodexRolloutRecordParser.parse(line: try XCTUnwrap(live.first)).at)
    let signals = try pane(history + live, launchedAt: liveFrom)
    XCTAssertEqual(findings(signals), [])
    XCTAssertEqual(signals.selfCheck.result, .passed)
    XCTAssertEqual(signals.writeGate(writesOn), .allowed)
  }

  /// ⟲ Mutant "the shape outlives the file": a thread Codex switched to says nothing of the last one: its first end may close a
  /// turn begun before Corc read it, and a turn left open in the old file opens none here.
  func testAnotherRolloutStartsItsOwnShape() throws {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let whole = try Cx1Fixture.records(session: "A", turns: ["launch", "T1"])
    try folder.write("first.jsonl", text(whole))
    let next = try Cx1Fixture.records(session: "A", turns: ["T2"])
    let end = try XCTUnwrap(next.lastIndex {
      if case .turnCompleted = CodexRolloutRecordParser.parse(line: $0).record { return true }
      return false
    })
    try folder.write("second.jsonl", text([next[end]]))
    var signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "0.164.0", expectsStatusLine: false)
    )
    .followingCLIFile(folder.path("first.jsonl")) { _ in Clock.at(1) }
    .draining(now: Clock.at(1_000_000)).signals
    XCTAssertEqual(findings(signals), [])
    signals = signals.followingCLIFile(folder.path("second.jsonl")) { _ in Clock.at(1) }.draining(now: Clock.at(1_000_001)).signals
    XCTAssertEqual(findings(signals), [])
  }

  // MARK: The one write

  /// ⟲ A fresh pane, or one resumed, has seen no turn: its one write passes the gate. It is `.pending`.
  func testAFreshPanesFirstWritePassesTheGate() throws {
    let fresh = try pane(try Cx1Fixture.records(session: "A", turns: ["launch"]))
    guard case .pending = fresh.selfCheck.result else { return XCTFail("\(fresh.selfCheck.result)") }
    XCTAssertEqual(fresh.writeGate(writesOn), .allowed)
    XCTAssertEqual(fresh.writeGate(SignalSupport()), .paused(.providerWritesOff(.codex)))
  }

  /// ⟲ Mutant "the first write's allowance not cleared": once its bytes went in, the next write needs `.passed`, and the hold
  /// names what is missing.
  func testTheFirstWriteUsesUpItsAllowance() throws {
    let spent = try pane(try Cx1Fixture.records(session: "A", turns: ["launch"])).notingBytesWentIn()
    XCTAssertEqual(
      spent.writeGate(writesOn),
      .paused(.selfCheckWaiting(.codex, waitingFor: ["a Codex turn start", "a Codex turn end", "a Codex token count"])))
    XCTAssertEqual(
      WritePause.selfCheckWaiting(.codex, waitingFor: ["a Codex turn end", "a Codex token count"]).text,
      "Automation paused: Corc is waiting for a Codex turn end and a Codex token count from this Codex session.")
  }

  /// ⟲ Mutant "`.pending` allowing a second write": a turn seen with its proof unfinished holds, a renamed `token_count` to the
  /// end of the generation: the turn's records all read, and no count ever comes.
  func testATurnSeenWithItsProofUnfinishedHolds() throws {
    let lines = renaming("token_count", to: "tokens_counted", in: try Cx1Fixture.records(session: "A", turns: ["launch", "T1"]))
    let signals = try pane(lines)
    XCTAssertEqual(signals.writeGate(writesOn), .paused(.selfCheckWaiting(.codex, waitingFor: ["a Codex token count"])))
  }

  /// ⟲ A `.failed` pane holds always: before any write, with the allowance unused, and with no turn seen.
  func testAFailedPaneHoldsAlways() throws {
    let broken = try dropping("cli_version", of: "session_meta", in: try Cx1Fixture.records(session: "A", turns: ["launch"]))
    let signals = try pane(broken)
    XCTAssertFalse(signals.selfCheck.hasSeenCodexTurn)
    guard case .paused(.contractChanged) = signals.writeGate(writesOn) else { return XCTFail("\(signals.writeGate(writesOn))") }
  }

  /// ⟲ The version gate stands in front of a limit's "continue" too (CX5): with the version list gone its rule 1 reads writes on,
  /// a version Corc can read, and this pane's self-check. A turn with no count at all has its proof unfinished, so a "continue"
  /// there holds with those words, as every write does.
  func testALimitsContinueStillStandsBehindTheGate() throws {
    let turn = renaming("token_count", to: "tokens_counted", in: try Cx1Fixture.records(session: "A", turns: ["launch", "T1"]))
    let signals = try pane(turn)
    let gate = signals.writeGate(writesOn)
    XCTAssertFalse(gate.isAllowed)
    let verdict = signals.machine.injectionVerdict(
      for: .limitContinue, now: Clock.at(1_000_000), context: VerdictContext(writeGate: gate, terminal: signals.terminal))
    XCTAssertTrue(verdict.holds.contains(.writesPaused(.selfCheckWaiting(.codex, waitingFor: ["a Codex token count"]))), "\(verdict.holds)")
    let off = signals.machine.injectionVerdict(
      for: .limitContinue, now: Clock.at(1_000_000),
      context: VerdictContext(writeGate: signals.writeGate(SignalSupport(isCodexLimitContinueEnabled: true)), terminal: signals.terminal))
    XCTAssertTrue(off.holds.contains(.writesPaused(.providerWritesOff(.codex))), "the continue's own switch lets nothing else through")
  }

  /// ⟲ Mutant "`.passed` needs a window": a session's first turn hit its limit, and its only count has a null `info` (CX5's
  /// sessions G, F, R). The records all read, so its limit's "continue" isn't held by the gate. Its reading stays an estimate:
  /// that does wait for a window.
  func testAFirstTurnThatHitALimitHasItsProof() throws {
    let lines = try Fixture.lines("codex/cx5-0164-limit-records.jsonl").filter { raw in
      ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["session"] as? String == "F"
    }
    XCTAssertFalse(lines.isEmpty)
    let signals = try pane(lines)
    XCTAssertEqual(signals.selfCheck.result, .passed)
    XCTAssertEqual(signals.writeGate(writesOn), .allowed)
    XCTAssertEqual(signals.selfCheck.exactReadCaveat, .signalsUnconfirmed(waitingFor: "a Codex token count with a window"))
  }

  /// ⟲ Claude's `.pending` rule does not change: nothing holds, whatever its writes did.
  func testAClaudePanesPendingHoldsNothing() throws {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.310", expectsStatusLine: true)
    )
    guard case .pending = signals.selfCheck.result else { return XCTFail("\(signals.selfCheck.result)") }
    XCTAssertEqual(signals.notingBytesWentIn().writeGate(SignalSupport()), .allowed)
  }

  // MARK: The banner (F2)

  private func stamp(_ lines: [Data]) throws -> Date {
    try XCTUnwrap(lines.compactMap { CodexRolloutRecordParser.parse(line: $0).at }.last)
  }

  /// `turn` up to and including the first record `isLast` picks.
  private func upTo(_ turn: [Data], _ isLast: (CodexRolloutRecord) -> Bool) throws -> [Data] {
    Array(turn[...(try XCTUnwrap(turn.firstIndex { isLast(CodexRolloutRecordParser.parse(line: $0).record) }))])
  }

  /// A first turn with only its start read.
  private func runningFirstTurn() throws -> [Data] {
    try upTo(try Cx1Fixture.records(session: "A", turns: ["launch", "T1"])) {
      if case .turnStarted = $0 { return true }
      return false
    }
  }

  /// ⟲ Mutant "the banner shows every first turn": no "Automation paused" banner while the turn that will prove it runs. The
  /// verdict's gate holds either way.
  func testTheBannerWaitsWhileAHealthyFirstTurnRuns() throws {
    let lines = try runningFirstTurn()
    let running = try pane(lines)
    guard case .paused(.selfCheckWaiting) = running.writeGate(writesOn) else { return XCTFail("\(running.writeGate(writesOn))") }
    XCTAssertEqual(running.noticeGate(writesOn, now: try stamp(lines).addingTimeInterval(1)), .allowed)
  }

  /// ⟲ F2, mutant "only a working state hides it": a healthy first turn at an approval overlay, or in the gap after its
  /// compaction, is a turn running too: no banner on either.
  func testTheBannerWaitsAtAnOverlayAndAfterACompaction() throws {
    let lines = try runningFirstTurn()
    let at = try stamp(lines).addingTimeInterval(1)
    let overlay = try CodexScreenFixture.screen("x-exec-120", in: CodexApprovalShapesTests.cx3Path)
    let shown = try pane(lines).notingCodexLook(CodexOverlayLook(on: overlay), at: at).signals
    XCTAssertEqual(shown.machine.state, .awaitingPermission)
    XCTAssertEqual(shown.noticeGate(writesOn, now: at), .allowed)

    let compact = try upTo(try Cx1Fixture.records(session: "A", turns: ["launch", "T5"])) {
      if case .compacted = $0 { return true }
      return false
    }
    let compacted = try pane(compact)
    let after = try stamp(compact).addingTimeInterval(1)
    XCTAssertEqual(compacted.machine.turnSettle(now: after), .turnRunning)
    guard case .unknown = compacted.machine.state else { return XCTFail("\(compacted.machine.state)") }
    XCTAssertEqual(compacted.noticeGate(writesOn, now: after), .allowed)
  }

  /// ⟲ F2, mutant "two open turns still hide it": a renamed `task_complete` keeps the pane "working" for good. From its second
  /// turn the file shows two open, and the banner shows.
  func testTheBannerShowsWithTwoTurnsOpen() throws {
    let one = renaming("task_complete", to: "turn_done", in: try Cx1Fixture.records(session: "A", turns: ["launch", "T1"]))
    XCTAssertEqual(try pane(one).noticeGate(writesOn, now: try stamp(one).addingTimeInterval(1)), .allowed)
    let two = renaming("task_complete", to: "turn_done", in: try Cx1Fixture.records(session: "A", turns: ["launch", "T1", "T2"]))
    let signals = try pane(two)
    let at = try stamp(two).addingTimeInterval(1)
    XCTAssertEqual(signals.machine.turnSettle(now: at), .turnRunning)
    XCTAssertEqual(signals.noticeGate(writesOn, now: at), .paused(.selfCheckWaiting(.codex, waitingFor: ["a Codex turn end"])))
  }

  /// ⟲ F2, mutant "a quiet file still hides it": ten minutes with no line from the file and the banner shows.
  func testTheBannerShowsWhenTheFileGoesQuiet() throws {
    let lines = try runningFirstTurn()
    let signals = try pane(lines)
    let last = try stamp(lines)
    XCTAssertEqual(signals.noticeGate(writesOn, now: last.addingTimeInterval(599)), .allowed)
    XCTAssertEqual(signals.noticeGate(writesOn, now: last.addingTimeInterval(601)), signals.writeGate(writesOn))
    XCTAssertFalse(signals.noticeGate(writesOn, now: last.addingTimeInterval(601)).isAllowed)
  }

  /// ⟲ F2, mutant "a settled pane hides it": a turn that ended with its proof unfinished shows the banner at once.
  func testTheBannerShowsOnceTheTurnIsOver() throws {
    let lines = renaming("token_count", to: "tokens_counted", in: try Cx1Fixture.records(session: "A", turns: ["launch", "T1"]))
    let over = try pane(lines)
    let at = try stamp(lines).addingTimeInterval(1)
    XCTAssertNotEqual(over.machine.turnSettle(now: at), .turnRunning)
    XCTAssertEqual(over.noticeGate(writesOn, now: at), over.writeGate(writesOn))
    XCTAssertFalse(over.noticeGate(writesOn, now: at).isAllowed)
  }

  /// ⟲ M11, mutant "it hides any pause while working": only the self-check's wait is hidden. A changed contract found mid-turn
  /// shows, and so does writes off, which would flicker on every Codex turn of the daily driver.
  func testTheBannerHidesOnlyTheSelfChecksWait() throws {
    let lines = try runningFirstTurn()
    let at = try stamp(lines).addingTimeInterval(1)
    let running = try pane(lines)
    XCTAssertEqual(running.noticeGate(SignalSupport(), now: at), .paused(.providerWritesOff(.codex)))
    let changed = try pane(try dropping("root_turn_id", of: "task_started", in: lines))
    XCTAssertEqual(changed.machine.turnSettle(now: at), .turnRunning)
    guard case .paused(.contractChanged) = changed.noticeGate(writesOn, now: at) else {
      return XCTFail("\(changed.noticeGate(writesOn, now: at))")
    }
  }

  // MARK: A limit whose `error` moved (F1)

  /// `lines` with `task_complete.error` under another name.
  private func movingError(in lines: [Data]) throws -> [Data] {
    try lines.map { line in
      var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
      guard var payload = fields["payload"] as? [String: Any], payload["type"] as? String == "task_complete",
        let error = payload["error"]
      else { return line }
      payload["error"] = nil
      payload["failure"] = error
      fields["payload"] = payload
      return try JSONSerialization.data(withJSONObject: fields)
    }
  }

  private func limitSession(_ name: String) throws -> [Data] {
    let lines = try Fixture.lines("codex/cx5-0164-limit-records.jsonl").filter { raw in
      ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["session"] as? String == name
    }
    XCTAssertFalse(lines.isEmpty, name)
    return lines
  }

  /// ⟲ F1, mutant "the renamed-`error` replay passing": with the key moved a limit reads as a clean end, at the prompt, with the
  /// self-check passed. The full window in that turn's own count says otherwise: a finding, and the gate holds. Session F's
  /// hit is its first turn: with no finding its one write would go, into a limit screen.
  func testALimitWhoseErrorMovedHolds() throws {
    let cases: [(session: String, turns: Int?)] = [("F", nil), ("C", nil), ("R", nil), ("G", 1)]
    for (session, turns) in cases {
      var lines = try movingError(in: try limitSession(session))
      if let turns {
        var ends = 0
        lines = Array(lines.prefix { line in
          if ends == turns { return false }
          if case .turnCompleted = CodexRolloutRecordParser.parse(line: line).record { ends += 1 }
          return true
        })
      }
      let signals = try pane(lines)
      XCTAssertTrue(findings(signals).contains(CodexTurnShape.limitEndWithNoError), "\(session): \(findings(signals))")
      guard case .paused(.contractChanged) = signals.writeGate(writesOn) else {
        XCTFail("\(session): \(signals.writeGate(writesOn))")
        continue
      }
    }
  }

  /// ⟲ The false-positive guard, on what the rule reads: across the cx1, cx5 and c0b2 fixtures all 9 error rows have a full
  /// window in their turn, and no clean end has one, the null-reply `/compact` turn included.
  func testOnlyAnErrorEndHasAFullWindowInEveryFixture() throws {
    var errors = 0
    var cleanWithNoReply = 0
    for path in [Cx1Fixture.path, "codex/cx5-0164-limit-records.jsonl", "codex/c0b2-rollout-turns.jsonl"] {
      var limits: [String: CodexRateLimits?] = [:]
      for raw in try Fixture.lines(path) {
        let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
        let session = fields?["session"] as? String ?? ""
        let line = CodexRolloutRecordParser.parse(line: raw)
        switch line.record {
        case .turnStarted: limits[session] = .some(nil)
        case .tokenCount(let count): if let rates = count.rateLimits { limits[session] = .some(rates) }
        case .turnCompleted(let completion):
          let window = limits[session].flatMap { $0 }?.blockingWindow
          if completion.error != nil {
            errors += 1
            XCTAssertNotNil(window, "\(path) \(session): an error row with no full window")
          } else {
            XCTAssertNil(window, "\(path) \(session): a clean end with a full window")
            if completion.lastAgentMessage == nil { cleanWithNoReply += 1 }
            XCTAssertFalse(CodexTurnShape.isUnnamedLimitEnd(completion, limits: limits[session].flatMap { $0 }))
          }
        default: break
        }
      }
    }
    XCTAssertEqual(errors, 9)
    XCTAssertGreaterThan(cleanWithNoReply, 0, "no `/compact` turn left to guard")
  }

  /// ⟲ Mutants "any clean end at a full window" and "any null reply at a full window with an error": the rule needs all three. A
  /// reply says the turn ran; an error names the end; a null reply with no window full is a `/compact`.
  func testAnUnnamedLimitEndNeedsAllThree() {
    let full = CodexRateLimits(
      primary: CodexRateWindow(JSONValue.object(["used_percent": .number(100)])), secondary: nil, reachedType: nil, planType: nil)
    let room = CodexRateLimits(
      primary: CodexRateWindow(JSONValue.object(["used_percent": .number(40)])), secondary: nil, reachedType: nil, planType: nil)
    let bare = CodexTurnCompletion(turnID: "t", lastAgentMessage: nil, error: nil)
    XCTAssertTrue(CodexTurnShape.isUnnamedLimitEnd(bare, limits: full))
    XCTAssertFalse(CodexTurnShape.isUnnamedLimitEnd(bare, limits: room))
    XCTAssertFalse(CodexTurnShape.isUnnamedLimitEnd(bare, limits: nil))
    XCTAssertFalse(CodexTurnShape.isUnnamedLimitEnd(CodexTurnCompletion(turnID: "t", lastAgentMessage: "Done.", error: nil), limits: full))
    let failed = CodexTurnCompletion(
      turnID: "t", lastAgentMessage: nil, error: CodexTurnError(kind: "usage_limit_exceeded", message: nil, resetsAt: nil))
    XCTAssertFalse(CodexTurnShape.isUnnamedLimitEnd(failed, limits: full))
  }

  // MARK: Live lines only: a fork's copy (M15)

  private func raw(_ seconds: TimeInterval, _ type: String, _ payload: [String: Any]) throws -> Data {
    let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    let object: [String: Any] = ["timestamp": style.format(Clock.at(seconds)), "type": type, "payload": payload]
    return try JSONSerialization.data(withJSONObject: object)
  }

  /// ⟲ M15, mutant "a fork's copied lines count": Codex's copy of the parent's history is not this file's own, whatever its shape:
  /// a count outside a turn, an end that closes nothing, a record with a field gone. Only what follows it counts.
  func testAForksCopiedLinesFireNothing() throws {
    let window: [String: Any] = ["model_context_window": 258_400, "last_token_usage": ["total_tokens": 1_000]]
    let lines = [
      try raw(10, "session_meta", ["id": "fork", "cli_version": "0.164.0", "forked_from_id": "parent"]),
      // The copy: a count outside a turn, a start with no ids, two ends with nothing open.
      try raw(10, "event_msg", ["type": "token_count", "info": window, "rate_limits": NSNull()]),
      try raw(10, "event_msg", ["type": "task_started"]),
      try raw(10, "event_msg", ["type": "task_complete", "turn_id": "old", "last_agent_message": "Old."]),
      try raw(10, "event_msg", ["type": "task_complete", "turn_id": "old", "last_agent_message": "Old."]),
      try raw(10, "event_msg", ["type": "thread_settings_applied", "thread_id": "fork"]),
      // Its own.
      try raw(12, "event_msg", ["type": "task_started", "turn_id": "t1", "root_turn_id": "t1"]),
      try raw(13, "event_msg", ["type": "token_count", "info": window, "rate_limits": NSNull()]),
      try raw(14, "event_msg", ["type": "task_complete", "turn_id": "t1", "last_agent_message": "Done."]),
    ]
    let signals = try pane(lines)
    XCTAssertEqual(findings(signals), [])
    XCTAssertEqual(signals.selfCheck.result, .passed)
    XCTAssertEqual(signals.writeGate(writesOn), .allowed)
  }

  // MARK: A turn with no visible start (M5)

  /// ⟲ M5, mutant "only a start says a turn ran": `task_started` and `token_count` both renamed leave a turn with no finding, since
  /// its first end is exempt. Its end and its messages say a turn ran, so no new write goes on the one-write allowance.
  func testATurnWithNoVisibleStartStillCountsAsSeen() throws {
    let lines = renaming("token_count", to: "tokens_counted", in: try renamedStart(["launch", "T1"]))
    let signals = try pane(lines)
    XCTAssertEqual(findings(signals), [])
    XCTAssertTrue(signals.selfCheck.hasSeenCodexTurn)
    XCTAssertEqual(signals.writeGate(writesOn), .paused(.selfCheckWaiting(.codex, waitingFor: ["a Codex turn start", "a Codex token count"])))
    let saying: [CodexRolloutRecord] = [
      .turnStarted(turnID: "t", windowTokens: nil), .turnCompleted(CodexTurnCompletion(turnID: "t", lastAgentMessage: nil, error: nil)),
      .turnAborted(turnID: "t"), .tokenCount(CodexTokenCount(windowTokens: nil, lastTotalTokens: nil, rateLimits: nil)),
      .agentMessage(text: "x"), .compacted, .userMessage(text: "x", isContextItem: false),
    ]
    for record in saying { XCTAssertTrue(record.saysATurnRan, "\(record)") }
    let silent: [CodexRolloutRecord] = [
      .sessionMeta(cliVersion: "0.164.0"), .userMessage(text: "<x_y>", isContextItem: true), .goalCommand, .subAgentThread,
      .other(type: "event_msg/thread_settings_applied"),
    ]
    for record in silent { XCTAssertFalse(record.saysATurnRan, "\(record)") }
  }

  // MARK: A lifecycle record missing a field Corc reads

  /// ⟲ Item 8, mutant "a field gone reads as nothing": each field Corc reads, gone from a real record, is a finding that names it.
  func testALifecycleRecordMissingAFieldIsAFinding() throws {
    let cases: [(field: String, kind: String, words: String)] = [
      ("cli_version", "session_meta", "Codex's session_meta record has no cli_version."),
      ("turn_id", "task_started", "Codex's task_started record has no turn_id."),
      ("root_turn_id", "task_started", "Codex's task_started record has no root_turn_id."),
      ("turn_id", "task_complete", "Codex's task_complete record has no turn_id."),
      ("last_agent_message", "task_complete", "Codex's task_complete record has no last_agent_message."),
      ("info", "token_count", "Codex's token_count record has no info."),
      ("rate_limits", "token_count", "Codex's token_count record has no rate_limits."),
      ("info.model_context_window", "token_count", "Codex's token_count record has no info.model_context_window."),
      ("info.last_token_usage", "token_count", "Codex's token_count record has no info.last_token_usage."),
    ]
    let lines = try Cx1Fixture.records(session: "A", turns: ["launch", "T1"])
    for (field, kind, words) in cases {
      XCTAssertTrue(findings(try pane(try dropping(field, of: kind, in: lines))).contains(words), "\(kind).\(field)")
    }
    let aborted = try dropping("turn_id", of: "turn_aborted", in: try Cx1Fixture.records(session: "A"))
    XCTAssertTrue(findings(try pane(aborted)).contains("Codex's turn_aborted record has no turn_id."))
  }

  /// A token count with this `info`, as a rollout line.
  private func count(info: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "timestamp": "2026-11-03T10:00:00.000Z", "type": "event_msg", "payload": ["type": "token_count", "info": info, "rate_limits": NSNull()],
    ])
  }

  /// ⟲ #86 F3: a changed token count never reads as passing: another shape for `info`, a renamed total, a window that isn't a number. Each is a finding, named.
  func testAChangedTokenCountIsAFinding() throws {
    let good: [String: Any] = ["model_context_window": 258_400, "last_token_usage": ["total_tokens": 10]]
    let cases: [(info: Any, field: String)] = [
      ("text", "info"), ([1, 2], "info"), (7, "info"), (true, "info"),
      (["model_context_window": 258_400, "last_usage": ["total_tokens": 10]], "info.last_token_usage"),
      (["model_context_window": 258_400, "last_token_usage": ["total": 10]], "info.last_token_usage.total_tokens"),
      (["model_context_window": 258_400, "last_token_usage": ["total_tokens": "10"]], "info.last_token_usage.total_tokens"),
      (["model_context_window": 258_400, "last_token_usage": 10], "info.last_token_usage.total_tokens"),
      (["model_context_window": "258400", "last_token_usage": ["total_tokens": 10]], "info.model_context_window"),
      (["last_token_usage": ["total_tokens": 10]], "info.model_context_window"),
    ]
    for (info, field) in cases {
      let line = CodexRolloutRecordParser.parse(line: try count(info: info))
      XCTAssertEqual(line.missingFields, [MissingField(record: "token_count", field: field)], "\(info)")
    }
    XCTAssertEqual(CodexRolloutRecordParser.parse(line: try count(info: good)).missingFields, [])
    XCTAssertEqual(CodexRolloutRecordParser.parse(line: try count(info: NSNull())).missingFields, [], "a count that only brings limits")
    let unknownWindow: [String: Any] = ["model_context_window": NSNull(), "last_token_usage": ["total_tokens": 10]]
    XCTAssertEqual(CodexRolloutRecordParser.parse(line: try count(info: unknownWindow)).missingFields, [], "a window Codex doesn't know")
  }

  /// ⟲ The guard against false findings: a finding stands for the generation, so no real token count in any Codex fixture may raise one, 0.164's included.
  func testNoCapturedTokenCountRaisesAFinding() throws {
    var counted = 0
    for path in ["c0b-rollout-turns", "c0b2-rollout-turns", "c0b3-rollout-turns", "cx1-0164-rollout-turns", "cx5-0164-limit-records", "rollout-shapes"] {
      for raw in try Fixture.lines("codex/\(path).jsonl") {
        let parsed = CodexRolloutRecordParser.parse(line: raw)
        guard case .tokenCount = parsed.record else { continue }
        counted += 1
        XCTAssertEqual(parsed.missingFields.filter { $0.field.hasPrefix("info") }, [], "\(path)")
      }
    }
    XCTAssertGreaterThan(counted, 10)
  }
}
