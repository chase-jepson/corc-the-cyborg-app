import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// Where a Codex pane starts reading its rollout (C0b3 delta 2) and the rollout it switches to when Codex
/// switches threads in one process (review-pol2 LOW-3). Live records: C0b3's session GR (`codex resume` of
/// G with its goal active: a goal turn 0.74 s after the launch, no input) over G's own records.
final class CodexRolloutStartTests: XCTestCase {
  private var folder: TempFolder!
  private let grLaunch = C0b3Fixture.launch(of: "GR")

  override func setUpWithError() throws {
    folder = try TempFolder()
    try folder.write("signals.jsonl", "")
  }

  override func tearDown() {
    folder.remove()
  }

  private func pane(launchedAt: Date) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: launchedAt, launchVersion: "0.161.0", expectsStatusLine: false))
  }

  private func write(_ name: String, _ lines: [Data]) throws {
    try folder.write(name, lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined())
  }

  private func append(_ name: String, _ lines: [Data]) throws {
    try folder.append(name, lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined())
  }

  /// A rollout line stamped `seconds` after `base`.
  private func record(_ seconds: TimeInterval, after base: Date, _ type: String, _ payload: [String: Any]) throws -> Data {
    let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(base.addingTimeInterval(seconds))
    return try JSONSerialization.data(withJSONObject: ["timestamp": stamp, "type": type, "payload": payload], options: [.sortedKeys])
  }

  private func event(_ seconds: TimeInterval, after base: Date, _ payload: [String: Any]) throws -> Data {
    try record(seconds, after: base, "event_msg", payload)
  }

  private func prompt(_ seconds: TimeInterval, after base: Date, _ text: String) throws -> Data {
    try record(seconds, after: base, "response_item", [
      "type": "message", "role": "user", "content": [["type": "input_text", "text": text]],
      "internal_chat_message_metadata_passthrough": ["content_item_kinds": ["user.text"]],
    ])
  }

  private func tokenCount(_ seconds: TimeInterval, after base: Date, used: Int) throws -> Data {
    try event(seconds, after: base, [
      "type": "token_count", "info": ["model_context_window": 258_400, "last_token_usage": ["total_tokens": used]],
    ])
  }

  /// GR's rollout as the App finds it 2 s after the relaunch: G's records (the earlier process, its goal
  /// turn killed with no end), then GR's own up to its goal turn's `task_started` at 0.74 s.
  private func resumedAtTwoSeconds() throws -> (all: [Data], early: Int) {
    let g = try C0b3Fixture.records(session: "G")
    return (g + (try C0b3Fixture.records(session: "GR")), g.count + (try C0b3Fixture.count(session: "GR", within: 2)))
  }

  // MARK: The launch (C0b3 delta 2)

  /// ⟲ The App finds the resumed rollout 2 s after the relaunch, after the goal turn's `task_started`
  /// (0.74 s): it is read — the pane runs a turn, never sits `.starting` — and G's turn, killed with no
  /// end before the launch, is not open. At the goal turn's `task_complete` the pane is at its prompt. The
  /// file's creation (G's, before the launch) changes nothing.
  func testAResumedRolloutIsReadFromTheLaunch() throws {
    let (all, early) = try resumedAtTwoSeconds()
    try write("rollout.jsonl", Array(all.prefix(early)))
    let found = pane(launchedAt: grLaunch)
      .followingCLIFile(folder.path("rollout.jsonl")) { _ in C0b3Fixture.launch(of: "G") }
      .draining(now: grLaunch.addingTimeInterval(2))
    XCTAssertEqual(found.signals.machine.state, .working)
    XCTAssertEqual(found.signals.machine.turnSettle(now: grLaunch.addingTimeInterval(2)), .turnRunning)
    let starts = found.events.compactMap { event -> String? in
      if case .signal(let signal) = event, case .turnStarted(let id, _) = signal.kind { return id }
      return nil
    }
    XCTAssertEqual(starts, ["00000000-0000-4000-8000-000000c0b302"], "G's own turn is the earlier process's")

    try append("rollout.jsonl", Array(all.dropFirst(early)))
    let ended = found.signals.draining(now: grLaunch.addingTimeInterval(7)).signals
    guard case .atPrompt = ended.machine.state else { return XCTFail("\(ended.machine.state)") }
  }

  /// ⟲ No allowance before the launch: a quick relaunch's last `task_complete`, 0.5 s before it, never
  /// releases writes — though the file was created within the 2 s a Claude transcript is given.
  func testAQuickRelaunchsLastTurnEndNeverCounts() throws {
    let launch = Clock.at(100)
    try write("rollout.jsonl", [
      try event(-3, after: launch, ["type": "task_started", "turn_id": "t1"]),
      try prompt(-2.9, after: launch, "fix it"),
      try event(-0.5, after: launch, ["type": "task_complete", "turn_id": "t1", "last_agent_message": "done"]),
    ])
    let found = pane(launchedAt: launch).followingCLIFile(folder.path("rollout.jsonl")) { _ in launch.addingTimeInterval(-1) }
      .draining(now: launch.addingTimeInterval(1))
    XCTAssertEqual(found.signals.machine.state, .starting)
    XCTAssertEqual(found.events, [])
  }

  /// ⟲ A prompt the owner types in the relaunch's first seconds is read, whenever the App finds the file:
  /// its record confirms a watch, and the pane runs its turn.
  func testAPromptTypedRightAfterARelaunchIsRead() throws {
    let launch = Clock.at(100)
    let watch = UUID()
    try write("rollout.jsonl", [
      try event(-60, after: launch, ["type": "task_started", "turn_id": "t1"]),
      try event(-50, after: launch, ["type": "task_complete", "turn_id": "t1", "last_agent_message": "old"]),
      try event(0.8, after: launch, ["type": "thread_settings_applied"]),
      try event(1.0, after: launch, ["type": "task_started", "turn_id": "t2"]),
      try prompt(1.1, after: launch, "Corc message 0123456789abcdef from a peer: hi"),
    ])
    let found = pane(launchedAt: launch).watchingRecord(watch, markers: ["0123456789abcdef"], since: launch)
      .followingCLIFile(folder.path("rollout.jsonl")) { _ in launch.addingTimeInterval(-3600) }
      .draining(now: launch.addingTimeInterval(2)).signals
    XCTAssertEqual(found.recordedAt(watch), launch.addingTimeInterval(1.1))
    XCTAssertEqual(found.machine.state, .working)
  }

  /// ⟲ (review-cxw L4, now by stamp) Whatever the file's creation time says — unknown, before the launch
  /// or after it — what was written before the launch is skipped and what was written after is read.
  func testTheCreationTimeNoLongerDecides() throws {
    let launch = Clock.at(100)
    try write("rollout.jsonl", [
      try event(-5, after: launch, ["type": "task_started", "turn_id": "t1"]),
      try event(-4, after: launch, ["type": "task_complete", "turn_id": "t1", "last_agent_message": "old"]),
      try event(2, after: launch, ["type": "task_started", "turn_id": "t2"]),
    ])
    for created in [nil, launch.addingTimeInterval(-3600), launch.addingTimeInterval(1)] {
      let found = pane(launchedAt: launch).followingCLIFile(folder.path("rollout.jsonl")) { _ in created }
        .draining(now: launch.addingTimeInterval(3)).signals
      XCTAssertEqual(found.machine.state, .working, "created \(String(describing: created))")
      XCTAssertNil(found.machine.lastCleanTurnEndAt, "created \(String(describing: created))")
    }
  }

  // MARK: The limit before any turn start (C0b3 delta 2's hole)

  /// ⟲ A limit token count with no turn seen to start is a turn whose start CommandOS missed: it runs
  /// — the verdict holds as working, never a safe point — until its end, then the limit stands.
  func testALimitBeforeAnySeenTurnStartRunsAsATurn() {
    let limit = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: Clock.at(5))
    let limited = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: Clock.at(5), kind: .limitReported(limit)))
    XCTAssertEqual(limited.turnSettle(now: Clock.at(6)), .turnRunning)
    let holds = limited.injectionVerdict(for: .message, now: Clock.at(6), context: openContext()).holds
    XCTAssertTrue(holds.contains(.agentWorking), "\(holds)")
    let ended = limited.applying(AgentSignal(generation: 1, at: Clock.at(7), kind: .turnEnded(TurnEnd(turnID: "t9"))))
    guard case .limitBlocked = ended.state else { return XCTFail("\(ended.state)") }
    XCTAssertEqual(ended.turnSettle(now: Clock.at(8)), .settled)
  }

  // MARK: A thread switch (review-pol2 LOW-3)

  /// Thread X's rollout as followed from the launch: one prompted turn, ended, with a reading.
  private func followingThreadX(launch: Date) throws -> AgentPaneSignals {
    try write("x.jsonl", [
      try event(1, after: launch, ["type": "task_started", "turn_id": "x1"]),
      try prompt(1.1, after: launch, "first"),
      try tokenCount(2, after: launch, used: 129_200),
      try event(3, after: launch, ["type": "task_complete", "turn_id": "x1", "last_agent_message": "done"]),
    ])
    return pane(launchedAt: launch).followingCLIFile(folder.path("x.jsonl")).draining(now: launch.addingTimeInterval(4)).signals
  }

  /// ⟲ Codex switched to thread Y (`/resume`): Y's file is read from when the App last saw it closed —
  /// its history before that is skipped — and X's reading goes with X.
  func testASwitchReadsTheNewRolloutFromWhenItWasLastSeenClosed() throws {
    let launch = Clock.at(100)
    let x = try followingThreadX(launch: launch)
    XCTAssertNotNil(x.reading(now: launch.addingTimeInterval(4)).usedTokens)
    try write("y.jsonl", [
      try event(5, after: launch, ["type": "task_started", "turn_id": "y0"]),
      try prompt(5.1, after: launch, "y history"),
      try event(6, after: launch, ["type": "task_complete", "turn_id": "y0", "last_agent_message": "y history"]),
      try event(21, after: launch, ["type": "thread_settings_applied"]),
      try event(30, after: launch, ["type": "task_started", "turn_id": "y1"]),
      try prompt(30.1, after: launch, "second"),
    ])
    let (y, events) = x.followingCLIFile(folder.path("y.jsonl"), recordsFrom: launch.addingTimeInterval(20))
      .draining(now: launch.addingTimeInterval(31))
    XCTAssertEqual(y.cliFilePath, folder.path("y.jsonl"))
    XCTAssertEqual(y.machine.state, .working)
    let prompts = events.compactMap { if case .prompt(let prompt) = $0 { prompt.at } else { nil } }
    XCTAssertEqual(prompts, [launch.addingTimeInterval(30.1)], "Y's history is skipped")
    XCTAssertNil(y.reading(now: launch.addingTimeInterval(31)).usedTokens, "X's reading is not Y's")
    XCTAssertEqual(y.reportedVersion, x.reportedVersion)
  }

  /// ⟲ A switch forgets the old thread's turn opening: X's goal continuation started and its opening is
  /// still to come; the first record read in Y — a steer in a turn Y began before it — is the owner's
  /// prompt, not that opening (nor Codex's own start of the turn).
  func testASwitchForgetsTheOldThreadsTurnOpening() throws {
    let launch = Clock.at(100)
    try write("x.jsonl", [
      try event(1, after: launch, ["type": "task_started", "turn_id": "x1"]),
      try prompt(1.1, after: launch, "first"),
      try event(3, after: launch, ["type": "task_complete", "turn_id": "x1", "last_agent_message": "done"]),
      try event(3.01, after: launch, ["type": "task_started", "turn_id": "x2", "root_turn_id": "x1"]),
    ])
    let x = pane(launchedAt: launch).followingCLIFile(folder.path("x.jsonl")).draining(now: launch.addingTimeInterval(4)).signals
    try write("y.jsonl", [
      try event(10, after: launch, ["type": "task_started", "turn_id": "y1"]),
      try prompt(30.1, after: launch, "Corc message 0123456789abcdef from a peer: hi"),
    ])
    let (_, events) = x.followingCLIFile(folder.path("y.jsonl"), recordsFrom: launch.addingTimeInterval(20))
      .draining(now: launch.addingTimeInterval(31))
    XCTAssertEqual(events.compactMap { if case .prompt(let prompt) = $0 { prompt.markers } else { nil } }, [["0123456789abcdef"]])
  }

  /// ⟲ Following the same file again reads nothing twice; a switch never reads from before the launch.
  func testTheSameFileIsNotReadAgainAndASwitchNeverGoesBeforeTheLaunch() throws {
    let launch = Clock.at(100)
    let x = try followingThreadX(launch: launch)
    let again = x.followingCLIFile(folder.path("x.jsonl"), recordsFrom: launch).draining(now: launch.addingTimeInterval(5))
    XCTAssertEqual(again.events, [])
    try write("z.jsonl", [
      try event(-10, after: launch, ["type": "task_started", "turn_id": "z0"]),
      try event(-9, after: launch, ["type": "task_complete", "turn_id": "z0", "last_agent_message": "z history"]),
    ])
    let z = x.followingCLIFile(folder.path("z.jsonl"), recordsFrom: launch.addingTimeInterval(-3600))
      .draining(now: launch.addingTimeInterval(6))
    XCTAssertEqual(z.events, [.codexThreadSwitched], "the switch is news (CX8), and nothing from before the launch")
  }

  // MARK: Back on a rollout it left (review-cx4 S1)

  /// Each prompt's time after `launch`, to the millisecond a rollout stamp holds.
  private func promptTimes(_ events: [PaneSignalEvent], after launch: Date) -> [TimeInterval] {
    events.compactMap { event in
      guard case .prompt(let prompt) = event else { return nil }
      return (prompt.at.timeIntervalSince(launch) * 1000).rounded() / 1000
    }
  }

  private func turnEnds(_ events: [PaneSignalEvent]) -> Int {
    events.filter { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } }.count
  }

  /// X followed, then Y (`/new`), its one turn read: the pane as it leaves Y.
  private func leftXForY(launch: Date) throws -> AgentPaneSignals {
    let x = try followingThreadX(launch: launch)
    try write("y.jsonl", [
      try event(40, after: launch, ["type": "task_started", "turn_id": "y1"]), try prompt(40.1, after: launch, "in y"),
      try event(42, after: launch, ["type": "task_complete", "turn_id": "y1", "last_agent_message": "done"]),
    ])
    return x.followingCLIFile(folder.path("y.jsonl"), recordsFrom: launch.addingTimeInterval(38))
      .draining(now: launch.addingTimeInterval(43)).signals
  }

  /// ⟲ `/resume` of X while its file is still open (Codex re-attaches the same file): once the pane is
  /// back on X, it reads on from where it stopped — only what X got since. Before, it read X again from
  /// the launch: old prompts sent again, old turn ends counted twice (the rotation's turn budget).
  func testABackToARolloutThatStayedOpenReadsOnFromWhereItStopped() throws {
    let launch = Clock.at(100)
    let y = try leftXForY(launch: launch)
    try append("x.jsonl", [
      try event(50, after: launch, ["type": "thread_settings_applied"]),
      try event(51, after: launch, ["type": "task_started", "turn_id": "x2"]), try prompt(51.1, after: launch, "back in x"),
    ])
    let (back, events) = y.followingCLIFile(folder.path("x.jsonl"), recordsFrom: nil).draining(now: launch.addingTimeInterval(112))
    XCTAssertEqual(promptTimes(events, after: launch), [51.1])
    XCTAssertEqual(turnEnds(events), 0, "x1's end is not read again")
    XCTAssertEqual(back.machine.state, .working)
  }

  /// ⟲ Once the App saw X closed after what the pane read of it, another process may have written it
  /// meanwhile (Codex unloads a quiet thread; another Codex can resume it): back on X, it is read from
  /// when the App last saw it closed, as a file it never followed.
  func testABackToARolloutSeenClosedSkipsWhatItGotMeanwhile() throws {
    let launch = Clock.at(100)
    let y = try leftXForY(launch: launch)
    try append("x.jsonl", [
      try event(150, after: launch, ["type": "task_started", "turn_id": "elsewhere"]),
      try prompt(150.1, after: launch, "from another Codex"),
      try event(152, after: launch, ["type": "task_complete", "turn_id": "elsewhere", "last_agent_message": "done"]),
      try event(201, after: launch, ["type": "thread_settings_applied"]),
      try event(202, after: launch, ["type": "task_started", "turn_id": "x2"]), try prompt(202.1, after: launch, "back in x"),
    ])
    let (_, events) = y.followingCLIFile(folder.path("x.jsonl"), recordsFrom: launch.addingTimeInterval(200))
      .draining(now: launch.addingTimeInterval(203))
    XCTAssertEqual(promptTimes(events, after: launch), [202.1])
    XCTAssertEqual(turnEnds(events), 0)
  }

  /// ⟲ A pane keeps where it stopped in its last `leftRolloutLimit` rollouts only: one left before them is
  /// read from `recordsFrom` again.
  func testAPaneKeepsItsLastFewLeftRolloutsOnly() throws {
    let launch = Clock.at(100)
    var pane = try followingThreadX(launch: launch)
    for index in 1...(AgentPaneSignals.leftRolloutLimit + 1) {
      try write("other\(index).jsonl", [])
      pane = pane.followingCLIFile(folder.path("other\(index).jsonl"), recordsFrom: launch.addingTimeInterval(10))
        .draining(now: launch.addingTimeInterval(11)).signals
    }
    let forgotten = pane.followingCLIFile(folder.path("x.jsonl"), recordsFrom: nil).draining(now: launch.addingTimeInterval(20))
    XCTAssertEqual(promptTimes(forgotten.events, after: launch), [1.1], "x's turn read again from the launch")
    let kept = forgotten.signals.followingCLIFile(folder.path("other5.jsonl"), recordsFrom: nil)
      .followingCLIFile(folder.path("x.jsonl"), recordsFrom: nil).draining(now: launch.addingTimeInterval(21))
    XCTAssertEqual(kept.events, [.codexThreadSwitched], "x is one of the last few again: nothing read twice, and the switch is news (CX8)")
  }

  // MARK: The file's own records (review-cx4 S2)

  private func sessionMeta(
    _ seconds: TimeInterval, after base: Date, version: String, id: String = "thread", forkedFrom: String? = nil
  ) throws -> Data {
    var payload: [String: Any] = [
      "id": id, "timestamp": "2026-09-01T10:00:00.000Z", "cwd": "/private/tmp/rollout", "source": "cli",
      "thread_source": "user", "cli_version": version,
    ]
    if let forkedFrom { payload["forked_from_id"] = forkedFrom }
    return try record(seconds, after: base, "session_meta", payload)
  }

  /// ⟲ Only a file's first line is its own `session_meta`: Codex appends patched copies of it, which keep
  /// the version that created the thread. A resumed file's first line is the earlier process's, so the
  /// version stays the one read at launch. Before, the last one read named the version: writes paused,
  /// and the banner offered to allow a version that was not running.
  func testOnlyTheFilesFirstSessionMetaNamesTheVersion() throws {
    let launch = Clock.at(100)
    try write("new.jsonl", [
      try sessionMeta(1, after: launch, version: "0.161.0"),
      try event(2, after: launch, ["type": "task_started", "turn_id": "t1"]),
      try sessionMeta(3, after: launch, version: "0.157.1"),
    ])
    let new = pane(launchedAt: launch).followingCLIFile(folder.path("new.jsonl")).draining(now: launch.addingTimeInterval(4))
    XCTAssertEqual(new.signals.reportedVersion, "0.161.0")
    try write("resumed.jsonl", [
      try sessionMeta(-900, after: launch, version: "0.157.1"),
      try event(-800, after: launch, ["type": "task_started", "turn_id": "old"]),
      try event(2, after: launch, ["type": "thread_settings_applied"]),
      try sessionMeta(3, after: launch, version: "0.157.1"),
    ])
    let resumed = pane(launchedAt: launch).followingCLIFile(folder.path("resumed.jsonl"))
      .draining(now: launch.addingTimeInterval(4)).signals
    XCTAssertNil(resumed.reportedVersion)
    XCTAssertEqual(resumed.cliVersion, "0.161.0")
  }

  /// A `thread_settings_applied` of thread `owner` (nil: an older line written with no id).
  private func settings(_ seconds: TimeInterval, after base: Date, owner: String?) throws -> Data {
    var payload: [String: Any] = ["type": "thread_settings_applied", "thread_settings": ["model": "gpt-6-sol"]]
    if let owner { payload["thread_id"] = owner }
    return try event(seconds, after: base, payload)
  }

  /// A `/fork` at 30 s of an older (legacy) thread this process resumed: the fork's own `session_meta`, then
  /// Codex's copy of the parent's whole stored history, every line re-stamped at the fork — its
  /// `session_meta` (an older version), an older Codex's settings line with no id, an old turn, the
  /// parent's own settings line from this process's resume (its `thread_id` the parent's), then the turns
  /// the parent ran since — one that hit a limit and a clean one, in the same millisecond. The fork's own
  /// settings line comes after (review-cx4 delta; codex-cli 0.161.0 `core/src/session/mod.rs`).
  private func legacyFork(launch: Date) throws -> [Data] {
    let limit: [String: Any] = ["message": "You've hit your usage limit.", "codex_error_info": "usage_limit_exceeded"]
    return [
      try sessionMeta(30, after: launch, version: "0.161.0", id: "fork-thread", forkedFrom: "parent-thread"),
      try sessionMeta(30.001, after: launch, version: "0.157.1", id: "parent-thread"),
      try settings(30.001, after: launch, owner: nil),
      try event(30.001, after: launch, ["type": "task_started", "turn_id": "o0"]), try prompt(30.001, after: launch, "older"),
      try event(30.001, after: launch, ["type": "task_complete", "turn_id": "o0", "last_agent_message": "done"]),
      try settings(30.002, after: launch, owner: "parent-thread"),
      try event(30.002, after: launch, ["type": "task_started", "turn_id": "o1"]), try prompt(30.002, after: launch, "old one"),
      try event(30.002, after: launch, ["type": "task_complete", "turn_id": "o1", "last_agent_message": NSNull(), "error": limit]),
      try event(30.002, after: launch, ["type": "task_started", "turn_id": "o2"]), try prompt(30.002, after: launch, "old two"),
      try event(30.002, after: launch, ["type": "task_complete", "turn_id": "o2", "last_agent_message": "done"]),
    ]
  }

  /// ⟲ A fork's copy of older history is skipped up to the fork's own `thread_settings_applied` — not the
  /// copied ones, which keep the parent's id or none: the fork's own version stands, no old prompt is sent
  /// again, and no old limit blocks the pane. Before, all of it was read as live, and then (review-cx4
  /// delta) what followed the copied settings line, and the copied limit, stamped as the next turn's
  /// start, left the pane limit-blocked.
  func testAForksCopyOfOlderHistoryIsSkipped() throws {
    let launch = Clock.at(100)
    let x = try followingThreadX(launch: launch)
    try write("fork.jsonl", try legacyFork(launch: launch) + [
      try settings(30.003, after: launch, owner: "fork-thread"),
      try event(35, after: launch, ["type": "task_started", "turn_id": "f1"]), try prompt(35.1, after: launch, "live"),
    ])
    let (fork, events) = x.followingCLIFile(folder.path("fork.jsonl"), recordsFrom: launch.addingTimeInterval(28))
      .draining(now: launch.addingTimeInterval(36))
    XCTAssertEqual(fork.reportedVersion, "0.161.0")
    XCTAssertEqual(promptTimes(events, after: launch), [35.1])
    XCTAssertNil(fork.machine.block)
    XCTAssertEqual(fork.machine.state, .working)
  }

  /// ⟲ A fork whose copy never ends — a line stamped well after the fork and still no
  /// `thread_settings_applied` — holds the pane: nothing in it is read as live on a guess. The hold
  /// clears at the first clean turn end once the fork's own records begin.
  func testAForkWhoseCopyNeverEndsHoldsThePane() throws {
    let launch = Clock.at(100)
    let x = try followingThreadX(launch: launch)
    try write("fork.jsonl", try legacyFork(launch: launch) + [
      try event(45, after: launch, ["type": "task_started", "turn_id": "late"]), try prompt(45.1, after: launch, "unclear"),
    ])
    let (held, events) = x.followingCLIFile(folder.path("fork.jsonl"), recordsFrom: launch.addingTimeInterval(28))
      .draining(now: launch.addingTimeInterval(46))
    XCTAssertEqual(promptTimes(events, after: launch), [])
    XCTAssertEqual(held.machine.state, .unknown(AgentPaneSignals.forkCopyLostReason))
    XCTAssertEqual(held.reportedVersion, "0.161.0")
    try append("fork.jsonl", [
      try settings(47, after: launch, owner: "fork-thread"),
      try event(48, after: launch, ["type": "task_started", "turn_id": "f1"]), try prompt(48.1, after: launch, "live"),
      try event(50, after: launch, ["type": "task_complete", "turn_id": "f1", "last_agent_message": "done"]),
    ])
    let (freed, later) = held.draining(now: launch.addingTimeInterval(51))
    XCTAssertEqual(promptTimes(later, after: launch), [48.1])
    guard case .atPrompt = freed.machine.state else { return XCTFail("\(freed.machine.state)") }
  }

  /// ⟲ A `/fork` of a 0.161.0 (paginated) thread copies nothing: the fork's own settings line comes right
  /// after its `session_meta`, and what follows is read at once, with nothing held.
  func testAForkThatCopiesNothingIsReadAtOnce() throws {
    let launch = Clock.at(100)
    let x = try followingThreadX(launch: launch)
    try write("fork.jsonl", [
      try sessionMeta(30, after: launch, version: "0.161.0", id: "fork-thread", forkedFrom: "parent-thread"),
      try settings(30.001, after: launch, owner: "fork-thread"),
      try event(45, after: launch, ["type": "task_started", "turn_id": "f1"]), try prompt(45.1, after: launch, "live"),
    ])
    let (fork, events) = x.followingCLIFile(folder.path("fork.jsonl"), recordsFrom: launch.addingTimeInterval(28))
      .draining(now: launch.addingTimeInterval(46))
    XCTAssertEqual(promptTimes(events, after: launch), [45.1])
    XCTAssertEqual(fork.machine.state, .working)
  }

  /// ⟲ (review-cx4 delta) The hold is stamped as the line that raised it: a clean turn end after it clears
  /// it, though the same drain reads both. Stamped with the drain's time, it stood.
  func testAForkHoldClearsAtATurnEndReadInTheSameDrain() throws {
    let launch = Clock.at(100)
    let x = try followingThreadX(launch: launch)
    try write("fork.jsonl", [
      try sessionMeta(30, after: launch, version: "0.161.0", id: "fork-thread", forkedFrom: "parent-thread"),
      try event(30.001, after: launch, ["type": "task_started", "turn_id": "c"]),
      try event(41, after: launch, ["type": "task_complete", "turn_id": "c", "last_agent_message": "a slow copy"]),
      try settings(41.5, after: launch, owner: "fork-thread"),
      try event(42, after: launch, ["type": "task_started", "turn_id": "f1"]), try prompt(42.1, after: launch, "live"),
      try event(44, after: launch, ["type": "task_complete", "turn_id": "f1", "last_agent_message": "done"]),
    ])
    let (fork, events) = x.followingCLIFile(folder.path("fork.jsonl"), recordsFrom: launch.addingTimeInterval(28))
      .draining(now: launch.addingTimeInterval(46))
    XCTAssertTrue(events.contains { $0 == .signal(AgentSignal(generation: 1, at: launch.addingTimeInterval(41), kind: .unrecognized(AgentPaneSignals.forkCopyLostReason))) })
    guard case .atPrompt = fork.machine.state else { return XCTFail("\(fork.machine.state)") }
  }

  /// ⟲ A line with no stamp inside a fork's copy is no part of it (Codex stamps every line it writes):
  /// it holds the pane too.
  func testAnUnstampedLineInAForksCopyHoldsThePane() throws {
    let launch = Clock.at(100)
    let x = try followingThreadX(launch: launch)
    let unstamped = try JSONSerialization.data(
      withJSONObject: ["type": "event_msg", "payload": ["type": "task_started", "turn_id": "u"]], options: [.sortedKeys])
    try write("fork.jsonl", [try sessionMeta(30, after: launch, version: "0.161.0", forkedFrom: "parent-thread"), unstamped])
    let held = x.followingCLIFile(folder.path("fork.jsonl"), recordsFrom: launch.addingTimeInterval(28))
      .draining(now: launch.addingTimeInterval(31)).signals
    XCTAssertEqual(held.machine.state, .unknown(AgentPaneSignals.forkCopyLostReason))
  }
}
