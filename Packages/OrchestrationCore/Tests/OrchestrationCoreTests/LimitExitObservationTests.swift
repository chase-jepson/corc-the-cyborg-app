import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest
@testable import OrchestrationCore

/// #86 N3: a real child exit is distinct from a timer, a missing pane, and a Codex turn end.
/// All rollout records here are local typed fixtures; the child is /usr/bin/perl on a real PTY.
final class LimitExitObservationTests: XCTestCase {
  private static let turn = "11111111-2222-4333-8444-555555555555"
  private static let otherTurn = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
  private static let testMonitorID = UUID(uuidString: "99999999-9999-4999-8999-999999999999")!
  private static let started = Date(timeIntervalSince1970: 1_800_000_000)
  private var panes: FakeCLIPanes!

  override func setUpWithError() throws { panes = try FakeCLIPanes() }
  override func tearDown() { panes.close() }

  private static let script = #"""
    my $dir = $ARGV[0];
    open(my $src, '<', "$dir/rollout.lines") or die $!;
    open(my $dst, '>', "$dir/rollout.jsonl") or die $!;
    while (my $line = <$src>) { print $dst $line }
    close $dst; close $src;
    ready();
    while (!-e "$dir/quit") { select(undef, undef, undef, 0.02) }
    exit 0;
    """#

  private static func line(_ type: String, _ payload: [String: Any], at: Date) throws -> String {
    let object: [String: Any] = [
      "timestamp": at.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
      "type": type, "payload": payload,
    ]
    return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  private func facts(_ state: AgentInputState, at: Date) -> LimitWatchFacts {
    LimitWatchFacts(
      state: state, paneName: "fixture", accounts: [.codexPersonal], quota: nil, isUsageOn: false,
      policy: .ask, capabilities: ResumeCapabilities(codexWritesEnabled: false, codexLimitContinue: false),
      target: FailoverTargetChoice(target: nil, assessments: []), canHandOffAutomatically: false,
      clock: ResumeClock(wall: at, awake: at.timeIntervalSince1970), jitterUnit: 0, timeText: LimitTimeText())
  }

  private func liveMonitor(_ lines: [String], generation: UInt64 = 7) throws -> (SessionPane, AgentPaneMonitor) {
    try (lines.joined(separator: "\n") + "\n").write(
      to: panes.scratch.appendingPathComponent("rollout.lines"), atomically: true, encoding: .utf8)
    try Data().write(to: panes.scratch.appendingPathComponent("signals.jsonl"))
    let pane = try panes.launch(Self.script)
    let monitor = AgentPaneMonitor(
      paneID: pane.id,
      configuration: AgentPaneSignals.Configuration(
        agent: "n3-reconciliation", generation: generation, subscription: .codexPersonal,
        spoolPath: panes.scratch.appendingPathComponent("signals.jsonl").path,
        launchedAt: Date().addingTimeInterval(-1), launchVersion: "fixture", expectsStatusLine: false),
      source: ActualPaneOutput(pane: pane),
      spool: SharedSpool(path: panes.scratch.appendingPathComponent("signals.jsonl").path,
                         rolledPath: panes.scratch.appendingPathComponent("signals.1.jsonl").path, capBytes: 1 << 20),
      holds: PaneAutomationHolds())
    monitor.followCLIFile(panes.scratch.appendingPathComponent("rollout.jsonl").path)
    return (pane, monitor)
  }

  private func naturalLimitLines(at stamp: Date = Date()) throws -> [String] {
    let turn = Self.turn
    return try [
      Self.line("session_meta", ["cli_version": "fixture", "id": UUID().uuidString], at: stamp),
      Self.line("event_msg", ["type": "task_started", "turn_id": turn, "root_turn_id": turn,
                              "model_context_window": 258_400], at: stamp.addingTimeInterval(0.01)),
      Self.line("event_msg", ["type": "token_count", "info": NSNull(), "rate_limits": [
        "primary": ["used_percent": 100, "window_minutes": 10080,
                    "resets_at": Int(stamp.addingTimeInterval(600).timeIntervalSince1970)],
        "rate_limit_reached_type": "rate_limit_reached",
      ]], at: stamp.addingTimeInterval(0.02)),
    ]
  }

  private func reap(_ pane: SessionPane) throws {
    try Data().write(to: panes.scratch.appendingPathComponent("quit"))
    XCTAssertTrue(FakeCLIPanes.waitUntil { pane.activity.snapshot().exit == .code(0) })
    XCTAssertEqual(pane.activity.snapshot().exit, .code(0), "the real PTY reaped its child")
  }

  private func unresolved(pane: UUID = UUID(), generation: UInt64 = 7) -> (LimitWatchPane, UsageLimitHit) {
    let hit = UsageLimitHit(
      subscription: .codexPersonal, window: .weekly, resetsAt: Self.started.addingTimeInterval(600),
      observedAt: Self.started.addingTimeInterval(1))
    let events: [PaneSignalEvent] = [
      .signal(AgentSignal(generation: generation, at: Self.started, kind: .turnStarted(turnID: Self.turn))),
      .signal(AgentSignal(generation: generation, at: hit.observedAt, kind: .limitReported(hit))),
    ]
    let step = LimitWatchPane(pane: pane, subscription: .codexPersonal, generation: generation)
      .updating(with: events, facts: facts(.limitBlocked(hit), at: hit.observedAt))
    XCTAssertTrue(step.watch.isWaiting)
    XCTAssertNil(step.effects.recordLimitScreen, "the live turn has no end screen yet")
    return (step.watch, hit)
  }

  private func exit(_ pane: UUID, monitorID: UUID = LimitExitObservationTests.testMonitorID,
                    generation: UInt64 = 7, subscription: Subscription = .codexPersonal,
                    turn: String? = LimitExitObservationTests.turn,
                    lines: [String] = [#"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"rate_limit_reached_type":"rate_limit_reached"}}}"#]) -> CodexProcessExit {
    CodexProcessExit(
      pane: pane, monitorID: monitorID, generation: generation, subscription: subscription,
      at: Self.started.addingTimeInterval(2),
      turnID: turn, limitLines: lines)
  }

  func testConfirmedExitRecordsLimitReportedOnALaterPollThanTurnStart() throws {
    let lines = try naturalLimitLines(at: Date().addingTimeInterval(-0.5))
    let (pane, monitor) = try liveMonitor(Array(lines.dropLast()))
    let started = monitor.poll()
    XCTAssertEqual(started.signals.machine.state, .working)
    let initial = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7, monitorID: monitor.identity)
    let running = initial.updating(with: started.events, facts: facts(.working, at: Date())).watch
    let ticked = running.updating(with: [], facts: facts(.working, at: Date())).watch

    let handle = try FileHandle(forWritingTo: panes.scratch.appendingPathComponent("rollout.jsonl"))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((try XCTUnwrap(lines.last) + "\n").utf8))
    try handle.close()
    let blocked = monitor.poll()
    let watching = ticked.updating(with: blocked.events, facts: facts(blocked.signals.machine.state, at: Date()))
    XCTAssertTrue(watching.watch.isWaiting)
    XCTAssertNil(watching.effects.recordLimitExit)

    try reap(pane)
    let ended = monitor.poll()
    let observed = try XCTUnwrap(ended.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only)
    XCTAssertEqual(observed.turnID, Self.turn)
    XCTAssertEqual(observed.limitLines.count, 1)
    let result = watching.watch.updating(with: ended.events, facts: facts(.exited, at: Date()))
    XCTAssertEqual(result.effects.recordLimitExit, observed)
    XCTAssertNil(result.effects.recordLimitScreen)
    XCTAssertFalse(result.effects.typeContinue)
    XCTAssertNil(result.effects.handOff)
    XCTAssertNil(result.watch.updating(with: ended.events, facts: facts(.exited, at: Date())).effects.recordLimitExit)
  }

  func testOnlyTheExactOpenTurnAndProcessCanRecordAnExit() {
    let pane = UUID()
    let (watch, _) = unresolved(pane: pane)
    for unrelated in [
      exit(UUID()), exit(pane, generation: 8), exit(pane, subscription: .claudePersonal),
      exit(pane, turn: Self.otherTurn), exit(pane, turn: "not-an-id"), exit(pane, turn: nil), exit(pane, lines: []),
    ] {
      XCTAssertNil(watch.updating(with: [.processExited(unrelated)], facts: facts(.exited, at: unrelated.at)).effects.recordLimitExit)
    }
    let own = exit(pane)
    let first = watch.updating(with: [.processExited(own)], facts: facts(.exited, at: own.at))
    XCTAssertEqual(first.effects.recordLimitExit, own)
    XCTAssertNil(first.effects.recordLimitScreen)
    XCTAssertFalse(first.effects.typeContinue)
    XCTAssertNil(first.effects.handOff)
    XCTAssertFalse(first.effects.focusPane)
    XCTAssertFalse(first.effects.turnOnUsage)
    XCTAssertTrue(first.effects.notices.isEmpty)
    XCTAssertFalse(PaneSignalEvent.processExited(own).asksOwner)
    XCTAssertNil(first.watch.updating(with: [.processExited(own)], facts: facts(.exited, at: own.at)).effects.recordLimitExit)
  }

  func testExitAfterUnmatchedStartsCanOnlyRecordTheMostRecentNativeTurn() {
    let pane = UUID()
    var watch = LimitWatchPane(pane: pane, subscription: .codexPersonal, generation: 7)
    let ids = [Self.turn] + (0..<100).map { _ in UUID().uuidString } + [Self.otherTurn]
    for id in ids {
      let start = AgentSignal(generation: 7, at: Self.started, kind: .turnStarted(turnID: id))
      watch = watch.updating(with: [.signal(start)], facts: facts(.working, at: Self.started)).watch
    }
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Self.started.addingTimeInterval(600), observedAt: Self.started.addingTimeInterval(1))
    let report = AgentSignal(generation: 7, at: hit.observedAt, kind: .limitReported(hit))
    watch = watch.updating(with: [.signal(report)], facts: facts(.limitBlocked(hit), at: hit.observedAt)).watch
    for id in [Self.turn, ids[50], Self.otherTurn] {
      let observed = exit(pane, turn: id)
      let result = watch.updating(with: [.processExited(observed)], facts: facts(.exited, at: observed.at))
      XCTAssertEqual(result.effects.recordLimitExit, id == Self.otherTurn ? observed : nil)
      XCTAssertFalse(result.effects.typeContinue)
    }
  }

  func testANewStartCannotInheritTheEarlierLimitEvenWhenItsIDIsRepeatedOrMissing() {
    let pane = UUID()
    let (first, hit) = unresolved(pane: pane)
    for nextID: String? in [Self.turn, Self.otherTurn, nil, "malformed"] {
      let start = AgentSignal(generation: 7, at: hit.observedAt, kind: .turnStarted(turnID: nextID))
      let next = first.updating(with: [.signal(start)], facts: facts(.limitBlocked(hit), at: hit.observedAt))
      let observed = exit(pane)
      XCTAssertNil(next.watch.updating(with: [.processExited(observed)],
        facts: facts(.exited, at: observed.at)).effects.recordLimitExit)
    }
  }

  func testANestedTurnCannotBorrowTheLimitTurnsExit() {
    let pane = UUID()
    let (watch, hit) = unresolved(pane: pane)
    let nested = watch.updating(with: [
      .signal(AgentSignal(generation: 7, at: Self.started.addingTimeInterval(1.5), kind: .turnStarted(turnID: Self.otherTurn))),
    ], facts: facts(.limitBlocked(hit), at: Self.started.addingTimeInterval(1.5)))
    XCTAssertNil(nested.watch.updating(
      with: [.processExited(exit(pane, turn: Self.otherTurn))],
      facts: facts(.exited, at: Self.started.addingTimeInterval(2))).effects.recordLimitExit)
  }

  func testARolloutSwitchCannotReuseEvenTheSameTurnID() {
    let pane = UUID()
    let (watch, hit) = unresolved(pane: pane)
    let switched = watch.updating(with: [.codexThreadSwitched], facts: facts(.limitBlocked(hit), at: Self.started.addingTimeInterval(1.5)))
    XCTAssertNil(switched.watch.updating(
      with: [.processExited(exit(pane))], facts: facts(.exited, at: Self.started.addingTimeInterval(2))).effects.recordLimitExit)
  }

  func testReplacedRolloutCannotBindOldLimitWithRepeatedTurnIDOnRealPTY() throws {
    let (pane, monitor) = try liveMonitor(naturalLimitLines())
    let before = monitor.poll()
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7)
      .updating(with: before.events, facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(open.watch.isWaiting)
    let replacement = try naturalLimitLines(at: Date().addingTimeInterval(-0.5))
    try (replacement.joined(separator: "\n") + "\n").write(
      to: panes.scratch.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)
    let changed = monitor.poll()
    let rebound = open.watch.updating(with: changed.events, facts: facts(changed.signals.machine.state, at: Date()))
    XCTAssertTrue(changed.events.contains(.codexRolloutReset), "the real tailer detected the source replacement")
    XCTAssertTrue(changed.events.contains { if case .signal(let signal) = $0,
      case .turnStarted(let id, _) = signal.kind { return id == Self.turn }; return false })
    try reap(pane)
    let after = monitor.poll()
    let exit = after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
    XCTAssertEqual(exit?.turnID, Self.turn, "the replacement has its own complete limit lines")
    XCTAssertNil(rebound.watch.updating(with: after.events, facts: facts(.exited, at: Date())).effects.recordLimitExit,
                 "the old wait cannot authorize evidence from another file")
  }

  func testNewMonitorCanRecordItsOwnLimitOnceWithRepeatedPaneAndTurnIDOnRealPTY() throws {
    let (pane, oldMonitor) = try liveMonitor(naturalLimitLines())
    let before = oldMonitor.poll()
    let old = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7)
      .updating(with: before.events, facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(old.watch.isWaiting)
    let replacement = try naturalLimitLines(at: Date().addingTimeInterval(-0.5))
    try (replacement.joined(separator: "\n") + "\n").write(
      to: panes.scratch.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)
    let newMonitor = AgentPaneMonitor(
      paneID: pane.id,
      configuration: AgentPaneSignals.Configuration(
        agent: "n3-reconciliation", generation: 8, subscription: .codexPersonal,
        spoolPath: panes.scratch.appendingPathComponent("signals.jsonl").path,
        launchedAt: Date().addingTimeInterval(-1), launchVersion: "fixture", expectsStatusLine: false),
      source: ActualPaneOutput(pane: pane),
      spool: SharedSpool(path: panes.scratch.appendingPathComponent("signals.jsonl").path,
                         rolledPath: panes.scratch.appendingPathComponent("signals.1.jsonl").path, capBytes: 1 << 20),
      holds: PaneAutomationHolds())
    newMonitor.followCLIFile(panes.scratch.appendingPathComponent("rollout.jsonl").path)
    let fresh = newMonitor.poll()
    let continued = old.watch.rebindingExit(to: newMonitor.identity, generation: 8)
      .updating(with: fresh.events, facts: facts(fresh.signals.machine.state, at: Date()))
    XCTAssertTrue(continued.watch.isWaiting)
    try reap(pane)
    let after = newMonitor.poll()
    let exit = try XCTUnwrap(after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only)
    XCTAssertEqual(exit.generation, 8)
    XCTAssertEqual(exit.turnID, Self.turn)
    let recorded = continued.watch.updating(with: after.events, facts: facts(.exited, at: Date()))
    XCTAssertEqual(recorded.effects.recordLimitExit, exit, "the new monitor's own limit should record")
    XCTAssertNil(recorded.watch.updating(with: after.events, facts: facts(.exited, at: Date())).effects.recordLimitExit)
  }

  func testStalePollCannotBindANewMonitorWithTheSameGeneration() {
    let pane = UUID()
    let oldID = UUID()
    let newID = UUID()
    let (old, hit) = unresolved(pane: pane)
    let current = old.rebindingExit(to: newID, generation: 7)
    XCTAssertEqual(current.schedule, old.schedule, "replacing a monitor does not reset a spent or pending Continue")
    let staleEvents: [PaneSignalEvent] = [
      .signal(AgentSignal(generation: 7, at: hit.observedAt.addingTimeInterval(0.1), kind: .turnStarted(turnID: Self.turn))),
      .signal(AgentSignal(generation: 7, at: hit.observedAt.addingTimeInterval(0.2), kind: .limitReported(hit))),
    ]
    let state = facts(.limitBlocked(hit), at: hit.observedAt.addingTimeInterval(0.3))
    let ignored = current.updating(with: staleEvents, facts: state, recordsExitEvidence: false)
    let ordinary = current.updating(with: staleEvents, facts: state)
    XCTAssertEqual(ignored.watch.schedule, ordinary.watch.schedule, "the recording flag leaves Continue scheduling alone")
    XCTAssertEqual(ignored.effects.typeContinue, ordinary.effects.typeContinue)
    XCTAssertNil(ignored.watch.updating(with: [.processExited(exit(pane, monitorID: newID))],
                                         facts: facts(.exited, at: Self.started.addingTimeInterval(2))).effects.recordLimitExit)
    XCTAssertNil(ordinary.watch.updating(with: [.processExited(exit(pane, monitorID: oldID))],
                                          facts: facts(.exited, at: Self.started.addingTimeInterval(2))).effects.recordLimitExit,
                 "an old monitor's exit is refused even if its generation and turn id repeat")
    let fresh = ignored.watch.updating(with: staleEvents, facts: state)
    let own = exit(pane, monitorID: newID)
    XCTAssertEqual(fresh.watch.updating(with: [.processExited(own)], facts: facts(.exited, at: own.at)).effects.recordLimitExit,
                   own, "the current monitor's new report binds once")
  }

  func testAnAlreadyEndedLimitTurnHasNoExitDiagnostic() {
    let pane = UUID()
    let (watch, hit) = unresolved(pane: pane)
    let endings: [AgentSignal.Kind] = [
      .turnEnded(TurnEnd(turnID: Self.turn)), .turnAborted(turnID: Self.turn),
    ]
    for kind in endings {
      let end = PaneSignalEvent.signal(AgentSignal(
        generation: 7, at: Self.started.addingTimeInterval(1.5), kind: kind))
      let ended = watch.updating(with: [end], facts: facts(.limitBlocked(hit), at: Self.started.addingTimeInterval(1.5)))
      XCTAssertEqual(ended.effects.recordLimitScreen?.kind, .usageLimit, "the normal end look still owns this case")
      XCTAssertNil(ended.watch.updating(
        with: [.processExited(exit(pane))], facts: facts(.exited, at: Self.started.addingTimeInterval(2))).effects.recordLimitExit)
    }
  }

  func testARealChildExitRecordsOnlyFrozenTypedLines() throws {
    let stamp = Date()
    let turn = Self.turn
    let reset = Int(stamp.addingTimeInterval(600).timeIntervalSince1970)
    let lines = try [
      Self.line("session_meta", ["cli_version": "fixture", "id": UUID().uuidString], at: stamp),
      Self.line("event_msg", ["type": "task_started", "turn_id": turn, "root_turn_id": turn, "model_context_window": 258_400], at: stamp.addingTimeInterval(0.01)),
      Self.line("event_msg", ["type": "token_count", "info": NSNull(), "rate_limits": [
        "primary": ["used_percent": 100, "window_minutes": 10080, "resets_at": reset],
        "rate_limit_reached_type": "rate_limit_reached", "credits": ["balance": "PRIVATE-SENTINEL"],
        "limit_name": "PRIVATE-SENTINEL", "message": "PRIVATE-SENTINEL",
      ]], at: stamp.addingTimeInterval(0.02)),
    ]
    try (lines.joined(separator: "\n") + "\n").write(
      to: panes.scratch.appendingPathComponent("rollout.lines"), atomically: true, encoding: .utf8)
    try Data().write(to: panes.scratch.appendingPathComponent("signals.jsonl"))
    let pane = try panes.launch(Self.script)
    let monitor = AgentPaneMonitor(
      paneID: pane.id,
      configuration: AgentPaneSignals.Configuration(
        agent: "n3-fixture", generation: 7, subscription: .codexPersonal,
        spoolPath: panes.scratch.appendingPathComponent("signals.jsonl").path,
        launchedAt: stamp.addingTimeInterval(-1), launchVersion: "fixture", expectsStatusLine: false),
      source: ActualPaneOutput(pane: pane),
      spool: SharedSpool(path: panes.scratch.appendingPathComponent("signals.jsonl").path,
                         rolledPath: panes.scratch.appendingPathComponent("signals.1.jsonl").path, capBytes: 1 << 20),
      holds: PaneAutomationHolds())
    monitor.followCLIFile(panes.scratch.appendingPathComponent("rollout.jsonl").path)
    let before = monitor.poll()
    XCTAssertNil(pane.activity.snapshot().exitedAtNanos)
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7)
      .updating(with: before.events, facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(open.watch.isWaiting, "typed limit report reached the watch")
    XCTAssertNil(open.effects.recordLimitScreen, "the turn is still open")

    try Data().write(to: panes.scratch.appendingPathComponent("quit"))
    XCTAssertTrue(FakeCLIPanes.waitUntil { pane.activity.snapshot().exitedAtNanos != nil }, "child did not actually exit")
    XCTAssertEqual(pane.activity.snapshot().exit, .code(0), "the PTY reaped this child with exit code 0")
    let after = monitor.poll()
    XCTAssertEqual(after.signals.machine.state, .exited)
    let result = open.watch.updating(with: after.events, facts: facts(.exited, at: Date()))
    XCTAssertNil(result.effects.recordLimitScreen, "an unresolved turn has no normal end-screen look")
    XCTAssertNotNil(result.effects.recordLimitExit, "the old path missed every end diagnostic at this real exit")
    let actualExit = try XCTUnwrap(after.events.compactMap { event -> CodexProcessExit? in
      if case .processExited(let exit) = event { return exit }
      return nil
    }.only)
    XCTAssertEqual(actualExit.pane, pane.id)
    XCTAssertEqual(actualExit.generation, 7)
    XCTAssertEqual(actualExit.subscription, .codexPersonal)
    XCTAssertEqual(actualExit.turnID, turn)
    XCTAssertEqual(actualExit.limitLines.count, 1)
    XCTAssertFalse(actualExit.limitLines[0].contains("PRIVATE-SENTINEL"))
    XCTAssertFalse(after.events.contains { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } })
    XCTAssertEqual(result.effects.recordLimitExit, actualExit)
    XCTAssertFalse(result.effects.typeContinue)
    XCTAssertNil(result.effects.handOff)
    XCTAssertFalse(result.effects.focusPane)
    XCTAssertTrue(result.effects.notices.isEmpty)

    // Cleanup and account or pane selection may run before the recorder's queue. The event carries
    // the original filtered bytes; neither the new file contents nor a screen can enter this save.
    try "PRIVATE-SENTINEL later turn".write(
      to: panes.scratch.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)
    let data = panes.scratch.appendingPathComponent("app-data")
    let recorder = CodexLimitRecorder(dataFolder: data, codexHomes: [])
    let done = expectation(description: "lines saved")
    recorder.record(CodexLimitCapture(
      kind: .unresolvedExit, at: actualExit.at, cliVersion: nil,
      looks: [], rolloutPath: nil, frozenLimitLines: actualExit.limitLines)) { outcome in
      if case .saved = outcome { done.fulfill() }
    }
    wait(for: [done], timeout: 5)
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let saved = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).only)
    let text = try String(contentsOf: saved, encoding: .utf8)
    XCTAssertTrue(text.contains("lines only, not an end-screen look"))
    XCTAssertTrue(text.contains(#""rate_limit_reached_type":"rate_limit_reached""#))
    XCTAssertFalse(text.contains("PRIVATE-SENTINEL"))
    XCTAssertFalse(text.contains("01|"), "zero pane rows")
    XCTAssertFalse(text.contains("cursor:"), "zero screen metadata")
    XCTAssertFalse(monitor.poll().events.contains { if case .processExited = $0 { true } else { false } },
                   "the same child exit is delivered only once")
  }

  func testAnIrrelevantRealProcessExitEmitsNoDiagnosticEvent() throws {
    try Data().write(to: panes.scratch.appendingPathComponent("rollout.lines"))
    try Data().write(to: panes.scratch.appendingPathComponent("signals.jsonl"))
    let pane = try panes.launch(Self.script)
    let monitor = AgentPaneMonitor(
      paneID: pane.id,
      configuration: AgentPaneSignals.Configuration(
        agent: "n3-irrelevant", generation: 8, subscription: .codexPersonal,
        spoolPath: panes.scratch.appendingPathComponent("signals.jsonl").path,
        launchedAt: Date().addingTimeInterval(-1), launchVersion: "fixture", expectsStatusLine: false),
      source: ActualPaneOutput(pane: pane),
      spool: SharedSpool(path: panes.scratch.appendingPathComponent("signals.jsonl").path,
                         rolledPath: panes.scratch.appendingPathComponent("signals.1.jsonl").path, capBytes: 1 << 20),
      holds: PaneAutomationHolds())
    _ = monitor.poll()
    try Data().write(to: panes.scratch.appendingPathComponent("quit"))
    XCTAssertTrue(FakeCLIPanes.waitUntil { pane.activity.snapshot().exit == .code(0) })
    let after = monitor.poll()
    XCTAssertEqual(after.signals.machine.state, .exited)
    let exit = after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
    XCTAssertNotNil(exit, "confirmed exit is reported even without a limit turn")
    XCTAssertNil(exit?.turnID)
    XCTAssertEqual(exit?.limitLines, [])
    XCTAssertFalse(monitor.poll().events.contains { if case .processExited = $0 { true } else { false } })
  }

  /// A 5 MB real rollout puts the completion beyond two timer chunks at the reaped child exit.
  /// The first post-exit poll must not save a false unresolved report; later polls finish it once.
  func testReapedExitWaitsForBackloggedTaskComplete() throws {
    let initial = try naturalLimitLines()
    let (pane, monitor) = try liveMonitor(initial)
    let before = monitor.poll()
    XCTAssertTrue(before.events.contains { if case .signal(let signal) = $0,
      case .limitReported = signal.kind { true } else { false } })
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7)
      .updating(with: before.events, facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(open.watch.isWaiting)
    let filler = String(repeating: #"{"type":"event_msg","payload":{"type":"fixture_padding"}}"# + "\n", count: 105_000)
    let complete = try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.turn,
                                               "last_agent_message": "Done."], at: Date())
    let handle = try FileHandle(forWritingTo: panes.scratch.appendingPathComponent("rollout.jsonl"))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((filler + complete + "\n").utf8))
    try handle.close()
    try reap(pane)
    let first = monitor.poll()
    XCTAssertEqual(first.signals.machine.state, .exited)
    XCTAssertFalse(first.events.contains { if case .processExited = $0 { true } else { false } },
                   "the completion still sits behind the bounded read")
    let afterFirst = open.watch.updating(with: first.events, facts: facts(.exited, at: Date()))
    XCTAssertNil(afterFirst.effects.recordLimitExit)
    var later: [PaneSignalEvent] = []
    for _ in 0..<AgentPaneMonitor.exitDrainPollLimit {
      later += monitor.poll().events
      if later.contains(where: { if case .processExited = $0 { true } else { false } }) { break }
    }
    XCTAssertTrue(later.contains { if case .signal(let signal) = $0,
      case .turnEnded = signal.kind { true } else { false } })
    let exit = later.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
    XCTAssertNotNil(exit)
    XCTAssertNil(exit?.turnID)
    XCTAssertEqual(exit?.limitLines, [])
    XCTAssertNil(afterFirst.watch.updating(with: later, facts: facts(.exited, at: Date())).effects.recordLimitExit,
                 "the clean end beyond the first exit poll takes back the unresolved claim")
    for _ in 0..<3 {
      XCTAssertFalse(monitor.poll().events.contains { if case .processExited = $0 { true } else { false } })
    }
  }

  func testSameInodeSameLengthRewriteCannotClaimAnOpenTurn() throws {
    let complete = try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.turn,
      "last_agent_message": "Done."], at: Date())
    let padding = complete.replacingOccurrences(of: "task_complete",
      with: String(repeating: "x", count: "task_complete".count))
    XCTAssertEqual(padding.utf8.count, complete.utf8.count)
    let initial = try naturalLimitLines()
    let (pane, monitor) = try liveMonitor(initial + [padding])
    let before = monitor.poll()
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7,
      monitorID: monitor.identity).updating(with: before.events,
        facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(open.watch.isWaiting)
    let path = panes.scratch.appendingPathComponent("rollout.jsonl")
    let inode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path.path)[.systemFileNumber] as? NSNumber)
    let handle = try FileHandle(forWritingTo: path)
    try handle.seek(toOffset: UInt64((initial.joined(separator: "\n") + "\n").utf8.count))
    try handle.write(contentsOf: Data(complete.utf8))
    try handle.close()
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path.path)[.systemFileNumber] as? NSNumber, inode)
    try reap(pane)
    let after = monitor.poll()
    let exit = try XCTUnwrap(after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only)
    XCTAssertNil(exit.turnID, "an already consumed same-inode rewrite may hide a task_complete")
    XCTAssertNil(open.watch.updating(with: after.events, facts: facts(.exited, at: Date())).effects.recordLimitExit)
  }

  func testSameInodeRewriteAndAppendCannotClaimAnOpenTurn() throws {
    let complete = try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.turn,
      "last_agent_message": "Done."], at: Date())
    let padding = complete.replacingOccurrences(of: "task_complete",
      with: String(repeating: "x", count: "task_complete".count))
    let initial = try naturalLimitLines()
    let (pane, monitor) = try liveMonitor(initial + [padding])
    let before = monitor.poll()
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7,
      monitorID: monitor.identity).updating(with: before.events,
        facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(open.watch.isWaiting)
    let path = panes.scratch.appendingPathComponent("rollout.jsonl")
    let inode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path.path)[.systemFileNumber] as? NSNumber)
    let handle = try FileHandle(forWritingTo: path)
    try handle.seek(toOffset: UInt64((initial.joined(separator: "\n") + "\n").utf8.count))
    try handle.write(contentsOf: Data(complete.utf8))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((try Self.line("event_msg", ["type": "fixture_padding"],
      at: Date()) + "\n").utf8))
    try handle.close()
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path.path)[.systemFileNumber] as? NSNumber, inode)
    try reap(pane)
    let after = monitor.poll()
    let exit = try XCTUnwrap(after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only)
    XCTAssertNil(exit.turnID, "growth cannot prove the already-read bytes were not rewritten")
    XCTAssertNil(open.watch.updating(with: after.events, facts: facts(.exited, at: Date())).effects.recordLimitExit)
  }

  func testFailedEndKeepsOwnFrozenLinesWhenExitPreventsLateScreen() throws {
    let (pane, monitor) = try liveMonitor(naturalLimitLines())
    let before = monitor.poll()
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7)
      .updating(with: before.events, facts: facts(before.signals.machine.state, at: Date()))
    let failure = try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.turn,
      "last_agent_message": NSNull(), "error": ["message": "You've hit your usage limit.",
      "codex_error_info": "usage_limit_exceeded"]], at: Date())
    let handle = try FileHandle(forWritingTo: panes.scratch.appendingPathComponent("rollout.jsonl"))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((failure + "\n").utf8))
    try handle.close()
    try reap(pane)
    let after = monitor.poll()
    let result = open.watch.updating(with: after.events, facts: facts(.exited, at: Date()))
    let normal = try XCTUnwrap(result.effects.recordLimitScreen)
    XCTAssertEqual(normal.kind, .usageLimit)
    XCTAssertNil(result.effects.recordLimitExit)
    let source = try XCTUnwrap(after.events[try XCTUnwrap(normal.sourceEventIndex)])
    guard case .signal(let signal) = source else { return XCTFail("normal failure source missing") }
    let frozen = try XCTUnwrap(signal.rolloutSource)
    XCTAssertFalse(frozen.limitLines?.isEmpty ?? true)
    // A prior lines-only physical file may require visible rows for an ordinary retry.
    // Exiting during the delayed look still keeps this failed turn's distinct lines.
    let retry = LimitScreenRecordingRequest(id: UUID(), kind: normal.kind,
      needsVisibleFirstLook: true, source: .failedTurn, sourceEventIndex: normal.sourceEventIndex)
    let plan = LimitScreenCapturePlan.begin(request: retry, at: Date(), screenIsCurrent: false) {
      XCTFail("no screen after exit"); return nil
    }
    let capture = try XCTUnwrap(plan.captureLater(at: Date().addingTimeInterval(2),
      recorderIsCurrent: true, screenIsCurrent: false, screen: { XCTFail("late screen read"); return nil },
      cliVersion: "fixture", rolloutPath: frozen.path, rolloutByteLimit: frozen.endOffset,
      rolloutSource: frozen, confirmedExit: monitor.hasConfirmedExit))
    XCTAssertTrue(capture.looks.allSatisfy { $0.screen == nil })
    let folder = panes.scratch.appendingPathComponent("app-data")
    let recorder = CodexLimitRecorder(dataFolder: folder, codexHomes: [])
    let done = expectation(description: "normal failure lines saved")
    recorder.record(capture) { outcome in if case .saved = outcome { done.fulfill() } }
    wait(for: [done], timeout: 5)
    let files = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent(CodexLimitRecorder.folderName),
      includingPropertiesForKeys: nil)
    let text = try String(contentsOf: XCTUnwrap(files.only), encoding: .utf8)
    XCTAssertTrue(text.contains("rate_limit_reached_type"))
    XCTAssertFalse(text.contains("01|"), "exited pane contributes no stale row")
  }

  func testDuplicateAfterLinesOnlySaveLeavesDistinctFailedTurnsVisibleLook() throws {
    let stamp = Date()
    let firstFailure = try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.turn,
      "error": ["codex_error_info": "usage_limit_exceeded", "message": "usage limit"]],
      at: stamp.addingTimeInterval(0.03))
    let (pane, monitor) = try liveMonitor(naturalLimitLines(at: stamp) + [firstFailure])
    let firstPoll = monitor.poll()
    XCTAssertTrue(firstPoll.events.contains { event in
      guard case .signal(let signal) = event, case .turnFailed(let failure) = signal.kind else { return false }
      return failure.turnID == Self.turn
    }, "the native completion supplies the real turn identity")
    let firstResult = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7)
      .updating(with: firstPoll.events, facts: facts(firstPoll.signals.machine.state, at: Date()))
    var watch = firstResult.watch
    let first = try XCTUnwrap(firstResult.effects.recordLimitScreen)
    watch = watch.notingRecordingOutcome(first, savedName: "first-lines.txt", hasRows: false)

    func append(_ lines: [String]) throws {
      let handle = try FileHandle(forWritingTo: panes.scratch.appendingPathComponent("rollout.jsonl"))
      try handle.seekToEnd()
      try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
      try handle.close()
    }
    try append([firstFailure])
    let duplicatePoll = monitor.poll()
    let duplicate = watch.updating(with: duplicatePoll.events,
      facts: facts(duplicatePoll.signals.machine.state, at: Date()))
    XCTAssertNil(duplicate.effects.recordLimitScreen, "the saved turn cannot take a later turn's rows")
    watch = duplicate.watch

    let started = try Self.line("event_msg", ["type": "task_started", "turn_id": Self.otherTurn,
      "root_turn_id": Self.otherTurn], at: stamp.addingTimeInterval(1))
    let secondCount = try Self.line("event_msg", ["type": "token_count", "info": NSNull(),
      "rate_limits": ["primary": ["used_percent": 100, "window_minutes": 10080,
        "resets_at": Int(stamp.addingTimeInterval(600).timeIntervalSince1970)],
        "rate_limit_reached_type": "rate_limit_reached"]], at: stamp.addingTimeInterval(1.01))
    let secondFailure = try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.otherTurn,
      "error": ["codex_error_info": "usage_limit_exceeded", "message": "usage limit"]],
      at: stamp.addingTimeInterval(2))
    try append([started, secondCount, secondFailure])
    let secondPoll = monitor.poll()
    let distinct = watch.updating(with: secondPoll.events,
      facts: facts(secondPoll.signals.machine.state, at: Date().addingTimeInterval(2)))
    let request = try XCTUnwrap(distinct.effects.recordLimitScreen)
    XCTAssertTrue(request.needsVisibleFirstLook, "first=\(first), second=\(request)")
    XCTAssertTrue(distinct.watch.notingRecordingSelection(request, hasRows: true).maySaveRows)
  }

  func testExitedTickBeforeBoundedDrainDoesNotLoseUnresolvedEvidence() throws {
    let (pane, monitor) = try liveMonitor(naturalLimitLines())
    let before = monitor.poll()
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7,
                              monitorID: monitor.identity)
      .updating(with: before.events, facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(open.watch.isWaiting)
    let padding = String(repeating: #"{"type":"event_msg","payload":{"type":"fixture_padding"}}"# + "\n", count: 105_000)
    let handle = try FileHandle(forWritingTo: panes.scratch.appendingPathComponent("rollout.jsonl"))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(padding.utf8))
    try handle.close()
    try reap(pane)
    let first = monitor.poll()
    XCTAssertFalse(first.events.contains { if case .processExited = $0 { true } else { false } })
    let ticked = open.watch.updating(with: first.events, facts: facts(.exited, at: Date()))
    XCTAssertNil(ticked.effects.recordLimitExit)
    var final: [PaneSignalEvent] = []
    for _ in 0..<AgentPaneMonitor.exitDrainPollLimit {
      final += monitor.poll().events
      if final.contains(where: { if case .processExited = $0 { true } else { false } }) { break }
    }
    let exit = try XCTUnwrap(final.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only)
    XCTAssertEqual(exit.turnID, Self.turn)
    let recorded = ticked.watch.updating(with: final, facts: facts(.exited, at: Date()))
    XCTAssertEqual(recorded.effects.recordLimitExit, exit)
    XCTAssertFalse(recorded.effects.typeContinue)
  }

  /// The normal failed-turn recorder request is produced from actual rollout bytes in the same
  /// monitor drain as the reaped exit. There is no unresolved-turn event to stand in for that exit.
  func testFailedThenExitedInOneRealMonitorDrain() throws {
    let initial = try naturalLimitLines()
    let (pane, monitor) = try liveMonitor(initial)
    let before = monitor.poll()
    let open = LimitWatchPane(pane: pane.id, subscription: .codexPersonal, generation: 7)
      .updating(with: before.events, facts: facts(before.signals.machine.state, at: Date()))
    XCTAssertTrue(open.watch.isWaiting)
    let failure = try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.turn,
      "last_agent_message": NSNull(), "error": ["message": "You've hit your usage limit.",
      "codex_error_info": "usage_limit_exceeded"]], at: Date())
    let handle = try FileHandle(forWritingTo: panes.scratch.appendingPathComponent("rollout.jsonl"))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((failure + "\n").utf8))
    try handle.close()
    try reap(pane)
    let after = monitor.poll()
    XCTAssertTrue(monitor.hasConfirmedExit)
    XCTAssertEqual(after.signals.machine.state, .exited)
    XCTAssertTrue(after.events.contains { if case .signal(let signal) = $0,
      case .turnFailed = signal.kind { true } else { false } })
    let exit = after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
    XCTAssertNotNil(exit, "a completed limit turn still reports the confirmed exit")
    XCTAssertNil(exit?.turnID)
    XCTAssertEqual(exit?.limitLines, [])
    let result = open.watch.updating(with: after.events, facts: facts(.exited, at: Date()))
    XCTAssertEqual(result.effects.recordLimitScreen?.kind, .usageLimit)
    XCTAssertNil(result.effects.recordLimitExit)
  }

  func testReapedExitNeverBorrowsAnEarlierTurnsLimit() throws {
    var lines = try naturalLimitLines()
    lines.append(try Self.line("event_msg", ["type": "task_complete", "turn_id": Self.turn,
      "last_agent_message": "Done."], at: Date()))
    lines.append(try Self.line("event_msg", ["type": "task_started", "turn_id": Self.otherTurn,
      "root_turn_id": Self.otherTurn, "model_context_window": 258_400], at: Date()))
    let (pane, monitor) = try liveMonitor(lines)
    _ = monitor.poll()
    try reap(pane)
    let after = monitor.poll()
    let exit = after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
    XCTAssertNotNil(exit)
    XCTAssertNil(exit?.turnID)
    XCTAssertEqual(exit?.limitLines, [])
  }

  func testReapedExitBeforeFirstRolloutReadDoesNotStartAReverseScan() throws {
    let (pane, monitor) = try liveMonitor(naturalLimitLines())
    try reap(pane)
    let after = monitor.poll()
    let exit = after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
    XCTAssertNotNil(exit)
    XCTAssertNil(exit?.turnID)
    XCTAssertEqual(exit?.limitLines, [])
    XCTAssertFalse(after.events.contains { if case .signal(let signal) = $0,
      case .limitReported = signal.kind { true } else { false } }, "the unopened file was not read at exit")
  }

  func testReapedExitStopsAfterItsByteBudgetWithoutInferringAnEnd() throws {
    let (pane, monitor) = try liveMonitor(naturalLimitLines())
    _ = monitor.poll()
    let path = panes.scratch.appendingPathComponent("rollout.jsonl")
    let handle = try FileHandle(forWritingTo: path)
    try handle.seekToEnd()
    let block = Data(repeating: 0x78, count: 1 << 20)
    for _ in 0..<40 { try handle.write(contentsOf: block) }
    try handle.close()
    try reap(pane)
    for _ in 1..<AgentPaneMonitor.exitDrainPollLimit {
      XCTAssertFalse(monitor.poll().events.contains { if case .processExited = $0 { true } else { false } })
    }
    let last = monitor.poll()
    let exit = last.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
    XCTAssertNotNil(exit)
    XCTAssertNil(exit?.turnID, "the end may still be beyond the read budget")
    XCTAssertEqual(exit?.limitLines, [])
    let size = try FileManager.default.attributesOfItem(atPath: path.path)[.size] as? NSNumber
    XCTAssertGreaterThan(size?.intValue ?? 0, 32 << 20, "the fixture still holds unread bytes")
    for _ in 0..<3 {
      XCTAssertFalse(monitor.poll().events.contains { if case .processExited = $0 { true } else { false } })
    }
  }

  func testMalformedWholeLineBreaksUnresolvedExitProofUntilAFreshStart() throws {
    for newStart in [false, true] {
      if newStart { panes.close(); panes = try FakeCLIPanes() }
      let lines = try naturalLimitLines()
      let (pane, monitor) = try liveMonitor(lines)
      let first = monitor.poll()
      XCTAssertEqual(first.signals.codexUnresolvedTurnLimitLines?.turnID, Self.turn)

      let handle = try FileHandle(forWritingTo: panes.scratch.appendingPathComponent("rollout.jsonl"))
      try handle.seekToEnd()
      // A newline makes this a complete but unreadable record. It could have ended the old turn.
      var later = ["{unreadable", try XCTUnwrap(lines.last)]
      if newStart {
        later += lines.dropFirst().map { $0.replacingOccurrences(of: Self.turn, with: Self.otherTurn) }
      }
      try handle.write(contentsOf: Data((later.joined(separator: "\n") + "\n").utf8))
      try handle.close()
      try reap(pane)
      let drained = monitor.poll()
      let exit = try XCTUnwrap(drained.events.compactMap { if case .processExited(let e) = $0 { e } else { nil } }.only)
      XCTAssertEqual(exit.turnID, newStart ? Self.otherTurn : nil)
      XCTAssertEqual(exit.limitLines.count, newStart ? 1 : 0)
    }
  }

  /// A torn final line may be task_complete. A reset or lost file can hide one too. All three
  /// states must keep the confirmed exit but withhold an unresolved-turn claim.
  func testReapedExitWithPartialResetOrUnreadableRolloutIsUncertain() throws {
    for change in ["partial", "truncated", "replaced", "unreadable"] {
      // Separate PTY and folder per case; each natural limit starts a fresh named turn.
      if change != "partial" { panes.close(); panes = try FakeCLIPanes() }
      let (pane, monitor) = try liveMonitor(naturalLimitLines())
      _ = monitor.poll()
      let path = panes.scratch.appendingPathComponent("rollout.jsonl")
      switch change {
      case "partial":
        let handle = try FileHandle(forWritingTo: path)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"type":"event_msg","payload":{"type":"task_complete""#.utf8))
        try handle.close()
      case "truncated": try Data().write(to: path)
      case "replaced":
        try FileManager.default.removeItem(at: path)
        try Data().write(to: path)
      default:
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
      }
      try reap(pane)
      let after = monitor.poll()
      let exit = after.events.compactMap { if case .processExited(let exit) = $0 { exit } else { nil } }.only
      XCTAssertNotNil(exit, change)
      XCTAssertNil(exit?.turnID, change)
      XCTAssertEqual(exit?.limitLines, [], change)
      for _ in 0..<3 {
        XCTAssertFalse(monitor.poll().events.contains { if case .processExited = $0 { true } else { false } }, change)
      }
    }
  }
}

private extension Array {
  var only: Element? { count == 1 ? first : nil }
}

private struct ActualPaneOutput: PaneOutputSource {
  let pane: SessionPane

  func output(after cursor: UInt64?) -> PaneOutput {
    let (frames, missed) = pane.scrollback.frames(after: cursor)
    let nanos = PaneClock.nowNanos()
    let now = Date()
    return PaneOutput(frames: frames.map { frame in
      let age = nanos > frame.monotonicNanoseconds ? Double(nanos - frame.monotonicNanoseconds) / 1_000_000_000 : 0
      return PaneOutput.Frame(sequence: frame.sequence, bytes: frame.bytes, at: now.addingTimeInterval(-age))
    }, missedFrames: missed)
  }

  var exitedAt: Date? {
    guard let stamp = pane.activity.snapshot().exitedAtNanos else { return nil }
    let nanos = PaneClock.nowNanos()
    return Date().addingTimeInterval(-(nanos > stamp ? Double(nanos - stamp) / 1_000_000_000 : 0))
  }

  var confirmedExitAt: Date? {
    let snapshot = pane.activity.snapshot()
    guard let stamp = snapshot.exitedAtNanos else { return nil }
    switch snapshot.exit {
    case .code?, .signal?: break
    case .unknown?, nil: return nil
    }
    let nanos = PaneClock.nowNanos()
    return Date().addingTimeInterval(-(nanos > stamp ? Double(nanos - stamp) / 1_000_000_000 : 0))
  }
}
