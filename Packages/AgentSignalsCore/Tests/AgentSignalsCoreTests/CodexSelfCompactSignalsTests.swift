import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX8's fixture (codex-cli 0.164.0, lane-cx8, 2026-11-04): the real TUI against the stand-in, no real model. F: a turn failed on the context
/// window. G: a goal's life. M: the marks, then the next turn's compaction. T: a compaction inside a turn. O: the owner's `/compact`.
enum Cx8Fixture {
  static let path = "codex/cx8-0164-rollout-turns.jsonl"

  static func records(session: String, turns: Set<String>? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> [Data] {
    let found = try Fixture.lines(path, file: file, line: line).filter { raw in
      let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
      guard fields?["session"] as? String == session, let turn = fields?["turn"] as? String else { return false }
      return turns?.contains(turn) ?? true
    }
    if found.isEmpty { XCTFail("no CX8 records for \(session) \(turns ?? [])", file: file, line: line) }
    return found
  }
}

final class CodexSelfCompactSignalsTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func drained(_ lines: [Data]) throws -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    let folder = try TempFolder()
    folders.append(folder)
    let rollout = folder.url.appendingPathComponent("rollout.jsonl")
    try lines.map { $0 + Data([0x0A]) }.reduce(Data(), +).write(to: rollout)
    let spool = folder.url.appendingPathComponent("signals.jsonl")
    try Data().write(to: spool)
    return AgentPaneSignals(
      .init(
        agent: "agent-cx8", generation: 1, subscription: .codexPersonal, spoolPath: spool.path, launchedAt: .distantPast,
        launchVersion: "0.164.0", expectsStatusLine: false)
    ).followingCLIFile(rollout.path).draining(now: Clock.at(9_999_999))
  }

  private func compactions(_ events: [PaneSignalEvent]) -> [AgentSignal.Kind] {
    events.compactMap {
      guard case .signal(let signal) = $0, case .compactionFinished = signal.kind else { return nil }
      return signal.kind
    }
  }

  // MARK: Codex's own "full"

  /// ⟲ Mutant: `context_window_exceeded` left a plain failed turn. On the stand-in, 0.164 writes it on `task_complete`, with its own sentence.
  func testATurnThatFailsOnTheContextWindowIsAFullContext() throws {
    let read = try drained(try Cx8Fixture.records(session: "F", turns: ["launch", "F1"]))
    guard case .contextExhausted(let exhaustion) = read.signals.machine.state else {
      return XCTFail("\(read.signals.machine.state)")
    }
    XCTAssertEqual(exhaustion.source, .failedTurn)
  }

  /// ⟲ Only that word: a plain 400 that names the window in its text is a failed turn, as any other. Nothing else on this path asks.
  func testOnlyTheRecordsWordIsAFullContext() throws {
    let read = try drained(try Cx8Fixture.records(session: "F", turns: ["launch", "F2"]))
    if case .contextExhausted = read.signals.machine.state { XCTFail("a 400's words made a full context") }
  }

  /// ⟲ Codex's next turn compacts by itself and goes on: its clean end clears the block.
  func testTheNextCleanTurnEndClearsIt() throws {
    let read = try drained(try Cx8Fixture.records(session: "F"))
    guard case .atPrompt = read.signals.machine.state else { return XCTFail("\(read.signals.machine.state)") }
  }

  /// A count at the whole window, as Codex writes one with that failure, is no full context by itself: only a Claude status line reads so.
  func testACountAtTheWholeWindowIsNoFullContext() throws {
    let lines = try Cx8Fixture.records(session: "F", turns: ["launch", "F1"]).filter { !String(decoding: $0, as: UTF8.self).contains("task_complete") }
    let read = try drained(lines)
    XCTAssertEqual(read.signals.reading(now: Clock.at(9_999_999)).usedTokens, 258_400)
    if case .contextExhausted = read.signals.machine.state { XCTFail("a count made a full context") }
  }

  // MARK: Whose compaction

  /// ⟲ The owner's `/compact`: its turn's record has no `turn_attribution`, so nothing names it Codex's own. Its turn's end decides (the fold's test).
  func testTheOwnersCompactIsNotNamedTheCLIsOwn() throws {
    let lines = try Cx8Fixture.records(session: "O")
    let turn = try XCTUnwrap(lines.first { String(decoding: $0, as: UTF8.self).contains(#""turn": "O2""#) && String(decoding: $0, as: UTF8.self).contains("task_started") })
    XCTAssertNil(CodexRolloutRecordParser.parse(line: turn).turnTrigger)
    let read = try drained(lines)
    XCTAssertEqual(compactions(read.events), [.compactionFinished(postTokens: nil, byOwner: false, isCLIsOwn: false)])
  }

  /// ⟲ At a turn's start (M) and inside a turn (T): a turn a prompt started names the compaction the CLI's own.
  func testASelfCompactIsNamedTheCLIsOwn() throws {
    for session in ["M", "T"] {
      let read = try drained(try Cx8Fixture.records(session: session))
      XCTAssertEqual(compactions(read.events), [.compactionFinished(postTokens: nil, byOwner: false, isCLIsOwn: true)], session)
    }
  }

  /// ⟲ A goal's own turn says so, and a plain turn's doesn't.
  func testACompactionInAGoalsTurnIsNamedSo() throws {
    let lines = try Cx8Fixture.records(session: "G", turns: ["launch", "G1"])
    let turnStart = try XCTUnwrap(lines.firstIndex { String(decoding: $0, as: UTF8.self).contains(#""turn_trigger": "goal""#) })
    let compacted = Data(#"{"timestamp":"2026-11-04T19:27:27.040Z","type":"compacted","payload":{"message":"m"}}"#.utf8)
    let read = try drained(Array(lines[...turnStart]) + [compacted])
    XCTAssertEqual(compactions(read.events), [.compactionFinished(postTokens: nil, byOwner: false, isCLIsOwn: false, isDuringGoal: true)])
  }

  /// A version with no such field can't say: 0.161 stays undecided until its turn's end.
  func testARecordWithNoAttributionSaysNothing() throws {
    func stamped(_ payload: String, _ type: String = "event_msg") -> Data {
      Data(#"{"timestamp":"2026-10-09T00:36:47.932Z","type":"\#(type)","payload":\#(payload)}"#.utf8)
    }
    let read = try drained([stamped(#"{"type":"task_started","turn_id":"t","root_turn_id":"t"}"#), stamped(#"{"message":"m"}"#, "compacted")])
    XCTAssertEqual(compactions(read.events), [.compactionFinished(postTokens: nil, byOwner: false, isCLIsOwn: false)])
  }

  // MARK: A goal's life (G3)

  private func stamp(of raw: Data) throws -> Date {
    let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    return try XCTUnwrap(SignalTime.isoDate(fields["timestamp"] as? String))
  }

  /// Walks a session's records. `isDriven` at each record's own time, with the turn's short answer.
  private func driven(session: String) throws -> [(text: String, isDriven: Bool, afterSettle: Bool)] {
    let all = try Cx8Fixture.records(session: session)
    return try all.indices.map { index in
      let raw = all[index]
      let read = try drained(Array(all[...index]))
      let at = try stamp(of: raw)
      return (String(decoding: raw, as: UTF8.self), read.signals.isCodexGoalDriven(now: at), read.signals.isCodexGoalDriven(now: at.addingTimeInterval(5)))
    }
  }

  private func index(_ walk: [(text: String, isDriven: Bool, afterSettle: Bool)], of needle: String, after start: Int = 0) throws -> Int {
    try XCTUnwrap(walk.indices.first { $0 >= start && walk[$0].text.contains(needle) }, needle)
  }

  /// ⟲ Mutant: a goal session rotating. Each record of the captured life, from `/goal` to the model's own complete:
  /// a goal's turn drives, the owner's pause and clear end it at once, and with no next turn it is over: Codex writes no record for the model's complete.
  func testAGoalDrivesOnlyWhileItsTurnsRun() throws {
    let walk = try driven(session: "G")
    XCTAssertFalse(walk[0].isDriven)
    let firstGoalTurn = try index(walk, of: #""turn_trigger": "goal""#)
    XCTAssertTrue(walk[firstGoalTurn].isDriven, "a goal's turn runs")
    let end = try index(walk, of: "task_complete", after: firstGoalTurn)
    XCTAssertTrue(walk[end].isDriven, "its next turn may be on its way")
    XCTAssertFalse(walk[end].afterSettle, "no next turn in the window: no goal drives it")

    let pause = try index(walk, of: "user.goal", after: firstGoalTurn)
    XCTAssertFalse(walk[pause].isDriven, "the owner's pause, with the turn still running")
    XCTAssertFalse(walk[pause + 1].isDriven)

    let resumedTurn = try index(walk, of: #""turn_trigger": "goal""#, after: pause)
    XCTAssertTrue(walk[resumedTurn].isDriven, "resumed")

    let lastGoalTurn = try XCTUnwrap(walk.indices.last { walk[$0].text.contains(#""turn_trigger": "goal""#) })
    let lastEnd = try index(walk, of: "task_complete", after: lastGoalTurn)
    XCTAssertTrue(walk[lastEnd - 1].isDriven, "the model's complete writes no record")
    XCTAssertFalse(walk[lastEnd].afterSettle, "and the pane sits idle: over")
  }

  /// ⟲ A plain turn is no goal's, and an aborted goal turn drives nothing.
  func testAPlainTurnIsNoGoals() throws {
    for walked in try driven(session: "M") { XCTAssertFalse(walked.isDriven) }
    let lines = try Cx8Fixture.records(session: "G")
    let abort = try XCTUnwrap(lines.firstIndex { String(decoding: $0, as: UTF8.self).contains(#""type": "turn_aborted""#) })
    let read = try drained(Array(lines[...abort]))
    XCTAssertFalse(read.signals.isCodexGoalDriven(now: try stamp(of: lines[abort])))
  }

  /// A 0.161 continuation has no trigger: its root says so.
  func testAnOlderContinuationIsAGoals() throws {
    let lines = [
      Data(#"{"timestamp":"2026-10-09T00:36:47.932Z","type":"event_msg","payload":{"type":"task_started","turn_id":"b","root_turn_id":"a"}}"#.utf8)
    ]
    let read = try drained(lines)
    XCTAssertTrue(read.signals.isCodexGoalDriven(now: try stamp(of: lines[0])))
  }

  /// A Claude pane never says so.
  func testAClaudePaneIsNeverGoalDriven() throws {
    let folder = try TempFolder()
    folders.append(folder)
    let spool = folder.url.appendingPathComponent("signals.jsonl")
    try Data().write(to: spool)
    let signals = AgentPaneSignals(
      .init(
        agent: "agent-cx8", generation: 1, subscription: .claudePersonal, spoolPath: spool.path, launchedAt: .distantPast,
        launchVersion: "2.1.310", expectsStatusLine: true))
    XCTAssertFalse(signals.isCodexGoalDriven(now: Clock.at(0)))
  }
}
