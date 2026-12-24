@testable import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import SessionPaneCore
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// CX5: the App's path in one test, with the switch on: a real monitor reads the stand-in capture's records, the limit watch plans, the runner types through the verdict, a fake CLI takes
/// it. A fake clock: nothing waits. The App's own glue is thin, and pinned in CommandOSShell; a real TUI's bytes in this order are the harness row `r04-continue.py`.
final class LimitContinuePathTests: XCTestCase {
  private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date
    init(_ time: Date) { self.time = time }
    var now: Date { lock.withLock { time } }
    func set(_ date: Date) { lock.withLock { time = date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
  }

  /// A fake Codex behind a pane's PTY: a paste is echoed at once; a CR writes the next turn's records, a clean one.
  private final class FakeCodex: PaneOutputSource, PaneByteWriter, @unchecked Sendable {
    let rolloutPath: String
    let clock: TestClock
    private let lock = NSLock()
    private var frames: [PaneOutput.Frame] = []
    private var composer = ""
    private var written: [Data] = []
    var writes: [Data] { lock.withLock { written } }
    var turnStarts = 0
    static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    init(rolloutPath: String, clock: TestClock) {
      self.rolloutPath = rolloutPath
      self.clock = clock
    }

    func print(_ text: String) {
      lock.withLock { frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: Data(text.utf8), at: clock.now)) }
    }

    func output(after cursor: UInt64?) -> PaneOutput {
      lock.withLock {
        let start = cursor.map { Int($0) + 1 } ?? 0
        return PaneOutput(frames: start < frames.count ? Array(frames[start...]) : [], missedFrames: false)
      }
    }

    var exitedAt: Date? { nil }

    func record(_ type: String, _ payload: [String: Any]) throws {
      let object: [String: Any] = ["timestamp": Self.iso.format(clock.now), "type": type, "payload": payload]
      let line = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
      let handle = try XCTUnwrap(FileHandle(forWritingAtPath: rolloutPath))
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(line.utf8))
    }

    func write(_ bytes: Data, within seconds: TimeInterval) throws {
      let text = String(decoding: bytes, as: UTF8.self)
      let sent: String? = lock.withLock {
        written.append(bytes)
        if bytes == Data([0x0D]) {
          defer { composer = "" }
          return composer
        }
        if text.hasPrefix("\u{1B}[200~"), text.hasSuffix("\u{1B}[201~") {
          let pasted = String(text.dropFirst(6).dropLast(6))
          composer += pasted
          frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: Data(pasted.utf8), at: clock.now))
        }
        return nil
      }
      guard let sent, !sent.isEmpty else { return }
      lock.withLock { turnStarts += 1 }
      if sent == "/goal resume" {
        // Codex's own record of the command, and the goal's own turn: r08's order.
        try record(
          "response_item",
          ["type": "message", "role": "user", "content": [["type": "input_text", "text": "<codex_internal_context source=\"user_goal\">x"]], "internal_chat_message_metadata_passthrough": ["content_item_kinds": ["user.goal"]]])
        return try record("event_msg", ["type": "task_started", "turn_id": "resumed", "root_turn_id": "resumed", "model_context_window": 258_400])
      }
      try record("event_msg", ["type": "task_started", "turn_id": "resumed", "model_context_window": 258_400])
      try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": sent]]])
    }

    /// The resumed turn's clean end.
    func endsTheTurn() throws {
      try record("event_msg", ["type": "task_complete", "turn_id": "resumed", "last_agent_message": "Done."])
    }
  }

  private struct WriteAhead: AutomationWriteAhead {
    func typing(_ write: AutomationWrite) async throws {}
    func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
  }

  private final class ScreenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: PaneScreen?
    var shown: PaneScreen? {
      get { lock.withLock { value } }
      set { lock.withLock { value = newValue } }
    }
  }

  private static let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // OrchestrationCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // OrchestrationCore
    .deletingLastPathComponent()  // Packages
    .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/codex")

  /// A session's records through its limit: the real TUI's, from the stand-in.
  private func records(through turns: Set<String>, session: String = "C") throws -> [String] {
    try String(contentsOf: Self.fixtures.appendingPathComponent("cx5-0164-limit-records.jsonl"), encoding: .utf8)
      .split(separator: "\n").map(String.init).filter { line in
        let fields = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        return fields?["session"] as? String == session && (fields?["turn"] as? String).map(turns.contains) == true
      }
  }

  /// A screen of the capture, as a pane that knows no thread name reads it (the fixture's status row keeps only the folder).
  private func screen(_ name: String) throws -> PaneScreen {
    let text = try String(contentsOf: Self.fixtures.appendingPathComponent("cx5-0164-limit-screens.txt"), encoding: .utf8)
    var rows: [String] = []
    var isIn = false
    for row in text.components(separatedBy: "\n") {
      if row.hasPrefix("===== \(name):") {
        isIn = true
      } else if isIn, row.hasPrefix("cursor: ") {
        let cursor = row.dropFirst(8).split(separator: " ").reduce(into: [String: String]()) { fields, pair in
          let parts = pair.split(separator: "=", maxSplits: 1)
          if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
        }
        rows[rows.count - 2] = "  GPT-6-Luna low · /private/tmp/corc-cx/cx5/repo"
        return PaneScreen(
          rows: rows, cursorRow: Int(cursor["row"] ?? "1")! - 1, cursorColumn: Int(cursor["col"] ?? "1")! - 1, isCursorVisible: cursor["hidden"] == "False", isAlternateScreen: true)
      } else if isIn {
        rows.append(String(row.dropFirst(3)))
      }
    }
    throw XCTSkip("no screen \(name)")
  }

  /// The shipped app accepts this ordinary current count, including before its first typed byte.
  /// The previous owner retry is the real schema-v2 receipt from the signed writer.
  func testOrdinaryCurrentNativeReportCannotRelabelASpentReset() async throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/limit-waits-signed-inferred-v2.json")
    let signedBytes = try Data(contentsOf: fixture)
    let origin = LimitWatchHarness.hitAt, reset = origin.addingTimeInterval(30)
    let agent = try XCTUnwrap(AgentID("00000000-0000-0000-0000-000000000086"))
    let captured = try screen("c-continue-due")
    enum Receipt { case signedFiveHour, signedUnknown, none }
    let cases: [(String, Int, TimeInterval, Receipt, Subscription, Bool)] = [
      ("named-five-to-weekly", 10_080, 0, .signedFiveHour, .codexPersonal, true),
      ("signed-five-to-unknown", 0, 0, .signedFiveHour, .codexPersonal, false),
      ("signed-unknown-to-weekly", 10_080, 0, .signedUnknown, .codexPersonal, false),
      ("signed-five-to-five", 300, 0, .signedFiveHour, .codexPersonal, false),
      ("distinct-reset", 10_080, 7200, .signedUnknown, .codexPersonal, true),
      ("other-account", 0, 0, .signedFiveHour, .codexWork, true),
      ("fresh-weekly", 10_080, 0, .none, .codexPersonal, true),
    ]
    for (label, minutes, offset, previous, account, allowed) in cases {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let project = ProjectContext(name: "sample", url: folder)
      func session(for account: Subscription) -> AgentSessionRecord {
        AgentSessionRecord(id: UUID(), subscription: account, model: "test", project: project,
          conversation: AgentConversation(sessionID: "thread-86-late", startedAt: origin),
          agent: AgentRef(agentID: agent, generation: .first), resumesConversation: true)
      }
      let store = LimitWatchWaitStore(folder: folder)
      switch previous {
      case .signedFiveHour:
        try signedBytes.write(to: store.fileURL)
      case .signedUnknown:
        let owner = LimitWatchHarness(.codexPersonal)
        owner.codexWritesEnabled = true
        owner.ranOneTurn()
        owner.hitsTheLimit(window: .unknown, resetsAt: reset)
        let waiting = owner.watch
        XCTAssertEqual(waiting.carriedWait?.reported.window, .unknown)
        owner.advance(by: 1)
        owner.send(.promptSubmitted(promptID: "owner-retry", markers: []))
        let identity = try XCTUnwrap(LimitWatchConversation(session(for: .codexPersonal)))
        let ledger = try XCTUnwrap(LimitWatchWaits(now: owner.now).noting(owner.watch, after: waiting,
          of: identity, state: owner.machine.state, at: owner.now))
        try store.save(ledger)
      case .none: break
      }
      let next = reset.addingTimeInterval(offset), launch = next.addingTimeInterval(-28)
      let loaded = store.load(now: launch)
      XCTAssertNil(loaded.problem, label)
      let spent = loaded.waits.spentKeys(for: session(for: account))
      XCTAssertEqual(spent.count, previous != .none && account == .codexPersonal ? 1 : 0, label)
      let rollout = folder.appendingPathComponent("rollout.jsonl"), spool = folder.appendingPathComponent("signals.jsonl")
      try Data().write(to: rollout)
      try Data().write(to: spool)
      let clock = TestClock(launch.addingTimeInterval(1))
      let cli = FakeCodex(rolloutPath: rollout.path, clock: clock)
      cli.print("\u{1B}[?2004h› Ask Codex to do anything")
      try cli.record("session_meta", ["id": "thread-86-late", "cli_version": "0.164.0"])
      let configuration = AgentPaneSignals.Configuration(agent: "signed-limit", generation: 1, subscription: account,
        spoolPath: spool.path, launchedAt: launch, launchVersion: "0.164.0", expectsStatusLine: false)
      let live = AgentPaneMonitor(paneID: UUID(), configuration: configuration, source: cli,
        spool: SharedSpool(path: spool.path, rolledPath: folder.appendingPathComponent("old.jsonl").path,
          capBytes: 1024 * 1024), holds: PaneAutomationHolds(), clock: { clock.now })
      live.followCLIFile(rollout.path, recordsFrom: launch)
      live.waitForCodexThreadReads()
      var watch = LimitWatchPane(pane: live.paneID, subscription: account).retainingSpentResets(spent)
      func update() -> LimitWatchEffects {
        let events = live.poll().events
        let facts = LimitWatchFacts(state: live.current.signals.machine.state, paneName: "Codex", accounts: [account],
          quota: nil, isUsageOn: false, policy: .waitAndResume,
          capabilities: ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true),
          target: FailoverTargetChoice(target: nil, assessments: []), canHandOffAutomatically: false,
          clock: ResumeClock(wall: clock.now, awake: clock.now.timeIntervalSince1970), jitterUnit: 0, timeText: LimitTimeText())
        let result = watch.updating(with: events, facts: facts)
        watch = result.watch
        return result.effects
      }
      _ = update()
      clock.set(launch.addingTimeInterval(2))
      try cli.record("event_msg", ["type": "task_started", "turn_id": "live", "root_turn_id": "live"])
      clock.advance(1)
      var window: [String: Any] = ["used_percent": 100, "resets_at": Int(next.timeIntervalSince1970)]
      if minutes != 0 { window["window_minutes"] = minutes }
      try cli.record("event_msg", ["type": "token_count", "info": ["model_context_window": 258_400,
        "last_token_usage": ["total_tokens": 123]], "rate_limits": ["primary": window, "rate_limit_reached_type": NSNull()]])
      clock.advance(1)
      try cli.record("event_msg", ["type": "task_complete", "turn_id": "live", "last_agent_message": NSNull(),
        "error": ["message": "Usage limit", "codex_error_info": "usage_limit_exceeded"]])
      XCTAssertNotNil(update().recordLimitScreen, label)
      XCTAssertEqual(watch.hit?.window, minutes == 0 ? .unknown : minutes == 300 ? .fiveHour : .weekly, label)
      XCTAssertEqual(watch.hit?.resetsAt, next, label)
      clock.set(next.addingTimeInterval(60))
      let due = update()
      XCTAssertEqual(due.typeContinue, allowed, label)
      XCTAssertNil(due.handOff, label)
      XCTAssertFalse(watch.isWaiting, label)
      var firstByte = false
      if due.typeContinue {
        let clearance = LimitContinueClearance(due: try XCTUnwrap(due.continueDue), resume: due.continueResume)
        let pane = MonitorInjectionPane(monitor: live, writer: cli,
          support: { SignalSupport(isCodexWriteEnabled: true, isCodexLimitContinueEnabled: true) },
          arbiter: { .granted }, limitContinue: clearance, screen: { captured })
        let drained = await pane.drain()
        XCTAssertNil(drained.undrained, label)
        let verdict = drained.signals.machine.injectionVerdict(for: .limitContinue, now: drained.now, context: drained.context)
        firstByte = verdict.isAllowed
        XCTAssertTrue(firstByte, "\(label): \(verdict.reason)")
      }
      XCTAssertTrue(cli.writes.isEmpty)
      print("SIGNED CURRENT \(label): continue=\(due.typeContinue) beforePaste=\(firstByte) handoff=\(due.handOff != nil)")
    }
  }

  /// ⟲ The whole path: the hit takes its reset from the token count; before the reset plus its jitter nothing is planned; at it, one "continue" through the verdict: the line, the CR, one new
  /// turn. Its clean end clears the limit, with no second "continue".
  func testAWaitEndsInOneTypedContinue() async throws {
    let folder = URL(fileURLWithPath: "/private/tmp/corc-cx5-path-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    try (try records(through: ["launch", "L0", "L1"]).joined(separator: "\n") + "\n").write(to: rollout, atomically: false, encoding: .utf8)
    let spool = folder.appendingPathComponent("signals.jsonl")
    try Data().write(to: spool)

    let hitAt = try XCTUnwrap(Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-02T17:00:52.471Z") as Date?)
    let clock = TestClock(hitAt.addingTimeInterval(2))
    let cli = FakeCodex(rolloutPath: rollout.path, clock: clock)
    cli.print("\u{1B}[?2004h› Ask Codex to do anything")
    let configuration = AgentPaneSignals.Configuration(
      agent: "A-cx5", generation: 1, subscription: .codexPersonal, spoolPath: spool.path, launchedAt: hitAt.addingTimeInterval(-60), launchVersion: "0.164.0",
      expectsStatusLine: false)
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: cli,
      spool: SharedSpool(path: spool.path, rolledPath: folder.appendingPathComponent("signals.1.jsonl").path, capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { clock.now })
    monitor.followCLIFile(rollout.path, recordsFrom: hitAt.addingTimeInterval(-60))
    monitor.waitForCodexThreadReads()
    let shown = ScreenBox()
    shown.shown = try screen("c-continue-due")

    var watch = LimitWatchPane(pane: monitor.paneID, subscription: .codexPersonal)
    func update() -> LimitWatchEffects {
      let events = monitor.poll().events
      let state = monitor.current.signals.machine.state
      let capabilities = ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true)
      let facts = LimitWatchFacts(
        state: state, paneName: "codex·personal·luna 1", accounts: [.codexPersonal], quota: nil, isUsageOn: false, policy: .waitAndResume, capabilities: capabilities,
        target: FailoverTargetChoice(target: nil, assessments: []), canHandOffAutomatically: false,
        clock: ResumeClock(wall: clock.now, awake: clock.now.timeIntervalSince1970), jitterUnit: 0, timeText: LimitTimeText())
      let step = watch.updating(with: events, facts: facts)
      watch = step.watch
      return step.effects
    }

    let first = update()
    XCTAssertNotNil(first.newLimitHit, "the watch took the hit")
    XCTAssertEqual(first.recordLimitScreen?.kind, .usageLimit)
    XCTAssertFalse(first.typeContinue)
    let hit = try XCTUnwrap(watch.hit)
    XCTAssertEqual(hit.window, .weekly)
    let reset = try XCTUnwrap(hit.resetsAt, "D3: from the token count")
    let due = reset.addingTimeInterval(60)

    clock.set(due.addingTimeInterval(-1))
    XCTAssertFalse(update().typeContinue, "a second short")
    clock.set(due)
    let effects = update()
    XCTAssertTrue(effects.typeContinue)
    XCTAssertEqual(effects.continueDue, due)

    let support = SignalSupport(isCodexWriteEnabled: true, isCodexLimitContinueEnabled: true)
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: cli, support: { support }, arbiter: { .granted }, limitContinue: LimitContinueClearance(due: due, resume: .continueLine),
      screen: { shown.shown })
    let write = try XCTUnwrap(AutomationWrite.limitContinue(LimitContinueClearance(due: due, resume: .continueLine), nonce: "0123456789abcdef"))
    let pasted = try screen("c-continue-pasted")
    let runner = PaneInjectionRunner { [clock] seconds in
      shown.shown = pasted
      clock.advance(seconds)
    }
    let outcome = await runner.run(write, into: pane, writeAhead: WriteAhead())
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(cli.writes, [write.injection.lineWrite, Data([0x0D])])
    XCTAssertEqual(cli.turnStarts, 1)

    watch = watch.notingContinueOutcome(failure: nil, at: clock.now)
    try cli.endsTheTurn()
    clock.advance(1)
    let after = update()
    XCTAssertFalse(after.typeContinue)
    guard case .atPrompt = monitor.current.signals.machine.state else { return XCTFail("\(monitor.current.signals.machine.state)") }
    clock.advance(3_600)
    XCTAssertFalse(update().typeContinue, "once per reset")
    XCTAssertEqual(cli.turnStarts, 1)
  }

  /// A screen of the capture as it was drawn: the goal's status row holds its note.
  private func goalScreen(_ name: String, in file: String = "cx5-0164-limit-screens.txt") throws -> PaneScreen {
    let text = try String(contentsOf: Self.fixtures.appendingPathComponent(file), encoding: .utf8)
    var rows: [String] = []
    var isIn = false
    for row in text.components(separatedBy: "\n") {
      if row.hasPrefix("===== \(name):") {
        isIn = true
      } else if isIn, row.hasPrefix("cursor: ") {
        let cursor = row.dropFirst(8).split(separator: " ").reduce(into: [String: String]()) { fields, pair in
          let parts = pair.split(separator: "=", maxSplits: 1)
          if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
        }
        return PaneScreen(
          rows: rows, cursorRow: Int(cursor["row"] ?? "1")! - 1, cursorColumn: Int(cursor["col"] ?? "1")! - 1, isCursorVisible: cursor["hidden"] == "False", isAlternateScreen: true)
      } else if isIn {
        rows.append(String(row.dropFirst(3)))
      }
    }
    throw XCTSkip("no screen \(name)")
  }

  /// ⟲ The whole path for a goal, with the switch on: the capture's records and screens (r08). The screen says what to plan; the watch plans `/goal resume`; the runner types it through the verdict,
  /// exactly it and a CR; Codex's own `user.goal` record confirms it; the goal's own turn ends the wait; and the same reset coming back types nothing.
  func testAGoalsWaitEndsInOneGoalResume() async throws {
    try await goalsWaitEndsInOneGoalResume(due: "gr-goal-due", pasted: "gr-goal-pasted")
  }

  /// ⟲ #86: the same path in a 65-column pane, on Codex 0.166.0's own frames: the row is cut in the folder and ends in the goal's note. The capture's records (r08)
  /// are 0.164's; the screens are what the pane shows.
  func testAGoalsWaitEndsInOneGoalResumeInANarrowPane() async throws {
    try await goalsWaitEndsInOneGoalResume(due: "t-goal-65", pasted: "t-pasted-65", in: "narrowgoal-0166-screens.txt", cwd: "/private/tmp/corc-cx/ng/repo")
  }

  /// ⟲ Round E (E4): the same path on a RESUMED rollout, at 80 columns: the pane launched after the rollout's first line (`session_meta`, 21:10:10.603) and before
  /// the goal's turn (21:10:10.612), so the tail never reads that line, and the folder the row is cut in comes from the follow's own read of it. Exactly one
  /// `/goal resume`, once. Mutant: the follow-time read removed.
  func testAGoalsWaitEndsInOneGoalResumeOnAResumedRolloutInANarrowPane() async throws {
    try await goalsWaitEndsInOneGoalResume(
      due: "t-goal-80", pasted: "t-pasted-80", in: "narrowgoal-0166-screens.txt", cwd: "/private/tmp/corc-cx/ng/repo", launchOffset: -0.045)
  }

  /// `cwd`: the folder the rollout's `session_meta` names, where the screens' row is cut in it (round D). The 0.164 records keep none. `launchOffset`: the pane's
  /// launch from the hit; past the first line's stamp (-0.047 s) the conversation is a resumed one.
  private func goalsWaitEndsInOneGoalResume(
    due dueScreen: String, pasted pastedScreen: String, in file: String = "cx5-0164-limit-screens.txt", cwd: String? = nil, launchOffset: TimeInterval = -60
  ) async throws {
    let folder = URL(fileURLWithPath: "/private/tmp/corc-cx5-goal-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    let lines = try records(through: ["launch", "G1"], session: "R").map { line -> String in
      guard let cwd, var fields = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], fields["type"] as? String == "session_meta",
        var payload = fields["payload"] as? [String: Any]
      else { return line }
      payload["cwd"] = cwd
      fields["payload"] = payload
      return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }
    try (lines.joined(separator: "\n") + "\n").write(to: rollout, atomically: false, encoding: .utf8)
    let spool = folder.appendingPathComponent("signals.jsonl")
    try Data().write(to: spool)

    let hitAt = try XCTUnwrap(Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-02T21:10:10.650Z") as Date?)
    let clock = TestClock(hitAt.addingTimeInterval(2))
    let cli = FakeCodex(rolloutPath: rollout.path, clock: clock)
    cli.print("\u{1B}[?2004h› Ask Codex to do anything")
    let configuration = AgentPaneSignals.Configuration(
      agent: "A-cx5", generation: 1, subscription: .codexPersonal, spoolPath: spool.path, launchedAt: hitAt.addingTimeInterval(launchOffset), launchVersion: "0.164.0",
      expectsStatusLine: false)
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: cli,
      spool: SharedSpool(path: spool.path, rolledPath: folder.appendingPathComponent("signals.1.jsonl").path, capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { clock.now })
    monitor.followCLIFile(rollout.path, recordsFrom: hitAt.addingTimeInterval(launchOffset))
    monitor.waitForCodexThreadReads()
    let shown = ScreenBox()
    shown.shown = try goalScreen(dueScreen, in: file)

    var watch = LimitWatchPane(pane: monitor.paneID, subscription: .codexPersonal)
    func update() -> LimitWatchEffects {
      let events = monitor.poll().events
      let state = monitor.current.signals.machine.state
      let facts = LimitWatchFacts(
        state: state, paneName: "codex·personal·luna 1", accounts: [.codexPersonal], quota: nil, isUsageOn: false, policy: .waitAndResume,
        capabilities: ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true), target: FailoverTargetChoice(target: nil, assessments: []), canHandOffAutomatically: false,
        clock: ResumeClock(wall: clock.now, awake: clock.now.timeIntervalSince1970), jitterUnit: 0, timeText: LimitTimeText(),
        continueResume: CodexLimitShapes.read(shown.shown).resume ?? .continueLine)
      let step = watch.updating(with: events, facts: facts)
      watch = step.watch
      return step.effects
    }

    let first = update()
    XCTAssertEqual(first.recordLimitScreen?.kind, .usageLimit)
    XCTAssertFalse(first.typeContinue)
    let reset = try XCTUnwrap(watch.hit?.resetsAt, "D3: from the token count")
    let due = reset.addingTimeInterval(60)
    clock.set(due)
    let effects = update()
    XCTAssertTrue(effects.typeContinue)
    XCTAssertEqual(effects.continueResume, .goalResume)
    XCTAssertEqual(effects.continueDue, due)

    let clearance = LimitContinueClearance(due: due, resume: effects.continueResume)
    let support = SignalSupport(isCodexWriteEnabled: true, isCodexLimitContinueEnabled: true)
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: cli, support: { support }, arbiter: { .granted }, limitContinue: clearance, screen: { shown.shown })
    let write = try XCTUnwrap(AutomationWrite.limitContinue(clearance, nonce: "0123456789abcdef"))
    let pasted = try goalScreen(pastedScreen, in: file)
    let runner = PaneInjectionRunner { [clock] seconds in
      shown.shown = pasted
      clock.advance(seconds)
    }
    let outcome = await runner.run(write, into: pane, writeAhead: WriteAhead())
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(cli.writes, [PromptInjection.pasteStart + Data("/goal resume".utf8) + PromptInjection.pasteEnd, Data([0x0D])])
    XCTAssertEqual(cli.turnStarts, 1)

    watch = watch.notingContinueOutcome(failure: nil, at: clock.now)
    try cli.endsTheTurn()
    clock.advance(1)
    XCTAssertFalse(update().typeContinue)
    clock.advance(3_600)
    XCTAssertFalse(update().typeContinue, "once per reset")
    XCTAssertEqual(cli.turnStarts, 1)
  }

  /// ⟲ The recorder on the capture: a file made from the real TUI's screen and log reads back as the limit it saw (a real hit's file goes in as a fixture, D4), its limit lines are the
  /// log's, and of the prompts only what the screen shows stands.
  func testARecordingOfTheCaptureReadsBackAsTheLimit() throws {
    let data = URL(fileURLWithPath: "/private/tmp/corc-cx5-record-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: data) }
    let log = data.appendingPathComponent("rollout.jsonl")
    try (try records(through: ["launch", "L0", "L1"]).joined(separator: "\n") + "\n").write(to: log, atomically: false, encoding: .utf8)
    let shown = try screen("c-continue-limit")
    let capture = CodexLimitCapture(
      kind: .usageLimit, at: Date(timeIntervalSince1970: 1_793_638_852), cliVersion: "0.164.0", looks: [.init(name: "at-the-limit", at: Date(timeIntervalSince1970: 1_793_638_852), screen: shown)],
      rolloutPath: log.path)
    let done = expectation(description: "saved")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    CodexLimitRecorder(folder: folder, codexHomes: [], files: LiveCodexLimitFiles(folder: folder),
      now: { capture.at }).record(capture) { _ in done.fulfill() }
    wait(for: [done], timeout: 10)
    let name = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: folder.path).first)
    let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    let parts = text.components(separatedBy: "----- limit lines of Codex's log\n")
    XCTAssertEqual(parts.count, 2)
    let rows = parts[0].components(separatedBy: "\n").filter { $0.dropFirst(2).first == "|" }.map { String($0.dropFirst(3)) }
    XCTAssertEqual(rows, shown.rows)
    let back = PaneScreen(rows: rows, cursorRow: shown.cursorRow, cursorColumn: shown.cursorColumn, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(CodexLimitShapes.read(back), .limitShown(isBoxIdle: true))
    let lines = parts[1].split(separator: "\n").map(String.init)
    XCTAssertTrue(lines.contains { $0.contains("usage_limit_exceeded") }, "the failed turn")
    XCTAssertTrue(lines.contains { $0.contains(#""used_percent":100"#) }, "the full window")
    XCTAssertFalse(parts[1].contains("L1-PROMPT"), "no prompt in the log's lines")
    XCTAssertFalse(parts[1].contains("L0-DONE"), "no reply in the log's lines")
  }
}
