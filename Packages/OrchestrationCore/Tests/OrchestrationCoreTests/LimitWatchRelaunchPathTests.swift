@testable import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest
@testable import OrchestrationCore

/// #86 I8 on the App's path: a real monitor reads the CX5 capture's records; the original pane's watch takes the hit; the App saves
/// its wait under the conversation (`LimitWatchWaits`, through the file); the CLI exits; the same conversation is relaunched in a new
/// pane whose monitor reads the transcript from its own launch only, so it never sees the limit; the new watch takes the wait back.
/// (RED first on 1850348a as `testProbeARelaunchedPaneKeepsTheWait`: the relaunched watch had no hit.)
final class LimitWatchRelaunchPathTests: XCTestCase {
  private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date
    init(_ time: Date) { self.time = time }
    var now: Date { lock.withLock { time } }
    func set(_ date: Date) { lock.withLock { time = date } }
  }

  /// A pane at Codex's empty prompt.
  private final class Idle: PaneOutputSource, @unchecked Sendable {
    let clock: Clock
    init(clock: Clock) { self.clock = clock }
    func output(after cursor: UInt64?) -> PaneOutput {
      guard cursor == nil else { return PaneOutput(frames: [], missedFrames: false) }
      return PaneOutput(frames: [PaneOutput.Frame(sequence: 0, bytes: Data("\u{1B}[?2004h› Ask Codex to do anything".utf8), at: clock.now)], missedFrames: false)
    }
    var exitedAt: Date? { nil }
  }

  /// A resumed Codex behind the relaunched pane's PTY: a paste is echoed at once; a CR writes its turn's records (CX5's fake).
  private final class FakeCodex: PaneOutputSource, PaneByteWriter, @unchecked Sendable {
    let rolloutPath: String
    let clock: Clock
    private let lock = NSLock()
    private var frames: [PaneOutput.Frame] = []
    private var composer = ""
    private var written: [Data] = []
    var writes: [Data] { lock.withLock { written } }
    var turnStarts = 0
    static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    init(rolloutPath: String, clock: Clock) {
      self.rolloutPath = rolloutPath
      self.clock = clock
      frames = [PaneOutput.Frame(sequence: 0, bytes: Data("\u{1B}[?2004h› Ask Codex to do anything".utf8), at: clock.now)]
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
      try record("event_msg", ["type": "task_started", "turn_id": "resumed", "model_context_window": 258_400])
      try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": sent]]])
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

  /// A screen of `i8-0166-resume-screens.txt` (the stand-in's capture of Codex 0.166 after `codex resume`), as a pane that knows no thread name reads it: the
  /// status row keeps only the folder (as `LimitContinuePathTests` does; the App reads the name from Codex's session index).
  private func resumedScreen(_ name: String) throws -> PaneScreen {
    let text = try String(contentsOf: Self.fixtures.appendingPathComponent("i8-0166-resume-screens.txt"), encoding: .utf8)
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
        rows[rows.count - 2] = "  GPT-6-Luna low Fast · /private/tmp/corc-cx/i8/repo-plain"
        return PaneScreen(
          rows: rows, cursorRow: Int(cursor["row"] ?? "1")! - 1, cursorColumn: Int(cursor["col"] ?? "1")! - 1, isCursorVisible: cursor["hidden"] == "False",
          isAlternateScreen: true)
      } else if isIn {
        rows.append(String(row.dropFirst(3)))
      }
    }
    throw XCTSkip("no screen \(name)")
  }

  /// The resumed screen with Corc's line pasted in its box (synthetic: the box row of `r-resumed-120` holds the write, the caret after it).
  private func pasted(_ screen: PaneScreen, line: String) -> PaneScreen {
    var rows = screen.rows
    rows[screen.cursorRow] = "› " + line
    return PaneScreen(rows: rows, cursorRow: screen.cursorRow, cursorColumn: 2 + line.count, isCursorVisible: true, isAlternateScreen: true)
  }

  private static let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/codex")

  private let project = ProjectContext(name: "corc", url: URL(fileURLWithPath: "/private/tmp/corc-i8-path-project"))
  private let agent = AgentID(UUID())

  private func records(through turns: Set<String>) throws -> [String] {
    try String(contentsOf: Self.fixtures.appendingPathComponent("cx5-0164-limit-records.jsonl"), encoding: .utf8)
      .split(separator: "\n").map(String.init).filter { line in
        let fields = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        return fields?["session"] as? String == "C" && (fields?["turn"] as? String).map(turns.contains) == true
      }
  }

  private func monitor(folder: URL, rollout: URL, launchedAt: Date, clock: Clock, tag: String, source: (any PaneOutputSource)? = nil) -> AgentPaneMonitor {
    let spool = folder.appendingPathComponent("signals-\(tag).jsonl")
    try? Data().write(to: spool)
    let configuration = AgentPaneSignals.Configuration(
      agent: "A-i8", generation: 1, subscription: .codexPersonal, spoolPath: spool.path, launchedAt: launchedAt, launchVersion: "0.164.0",
      expectsStatusLine: false)
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: source ?? Idle(clock: clock),
      spool: SharedSpool(path: spool.path, rolledPath: folder.appendingPathComponent("signals-\(tag).1.jsonl").path, capBytes: 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { clock.now })
    monitor.followCLIFile(rollout.path, recordsFrom: launchedAt)
    monitor.waitForCodexThreadReads()
    return monitor
  }

  private func record(_ pane: UUID, resumes: Bool) -> AgentSessionRecord {
    AgentSessionRecord(
      id: pane, subscription: .codexPersonal, model: "gpt-6-luna", project: project,
      conversation: AgentConversation(sessionID: "thread-cx5", startedAt: Date(timeIntervalSince1970: 1)),
      agent: AgentRef(agentID: agent, generation: .first), resumesConversation: resumes)
  }

  private func update(_ watch: inout LimitWatchPane, _ monitor: AgentPaneMonitor, clock: Clock) -> LimitWatchEffects {
    let events = monitor.poll().events
    let facts = LimitWatchFacts(
      state: monitor.current.signals.machine.state, paneName: "codex·personal·luna 1", accounts: [.codexPersonal], quota: nil, isUsageOn: false,
      policy: .waitAndResume, capabilities: ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true),
      target: FailoverTargetChoice(target: nil, assessments: []), canHandOffAutomatically: false,
      clock: ResumeClock(wall: clock.now, awake: clock.now.timeIntervalSince1970), jitterUnit: 0, timeText: LimitTimeText(),
      lastOwnerInputAt: monitor.current.signals.machine.lastUserInputAt, hasUnsentDraft: monitor.current.signals.machine.hasUnsentDraft)
    let step = watch.updating(with: events, facts: facts)
    watch = step.watch
    return step.effects
  }

  /// ⟲ The whole path: the relaunched pane knows the wait (its banner shows the limit) though its own monitor never read it; at the wait's own due time it
  /// plans one "continue", and the runner types it through the verdict on the screen Codex redraws after `codex resume`: the line, the CR, one new turn.
  /// Its clean end ends the wait; nothing is typed again, and nothing stays saved.
  func testARelaunchedPaneTypesOnceThroughTheVerdict() async throws {
    let folder = URL(fileURLWithPath: "/private/tmp/corc-i8-path-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    try (try records(through: ["launch", "L0", "L1"]).joined(separator: "\n") + "\n").write(to: rollout, atomically: false, encoding: .utf8)
    let hitAt = try XCTUnwrap(Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-02T17:00:52.471Z") as Date?)
    let clock = Clock(hitAt.addingTimeInterval(2))
    let store = LimitWatchWaitStore(folder: folder.appendingPathComponent("data"))

    // Before the quit: the original pane's watch takes the hit; the App saves its wait.
    let before = monitor(folder: folder, rollout: rollout, launchedAt: hitAt.addingTimeInterval(-60), clock: clock, tag: "before")
    var original = LimitWatchPane(pane: before.paneID, subscription: .codexPersonal)
    _ = update(&original, before, clock: clock)
    let reset = try XCTUnwrap(original.hit?.resetsAt, "the original pane's wait has its reset")
    let conversation = try XCTUnwrap(LimitWatchConversation(record(before.paneID, resumes: false)))
    let saved = try XCTUnwrap(
      LimitWatchWaits(now: clock.now).noting(original.carriedWait, of: conversation, state: before.current.signals.machine.state, at: clock.now))
    try store.save(saved)

    // Corc quits; it opens again and the owner relaunches the SAME conversation a minute later, before the reset: a new pane,
    // a new monitor that reads the rollout from its own launch on, a new watch that takes back what the file holds.
    let relaunchAt = hitAt.addingTimeInterval(60)
    clock.set(relaunchAt)
    let cli = FakeCodex(rolloutPath: rollout.path, clock: clock)
    let after = monitor(folder: folder, rollout: rollout, launchedAt: relaunchAt, clock: clock, tag: "after", source: cli)
    XCTAssertEqual(after.current.signals.machine.state, .starting, "the relaunched monitor never reads the limit")
    let loaded = store.load(now: clock.now)
    let carried = try XCTUnwrap(loaded.waits.adoptable(for: record(after.paneID, resumes: true)))
    var relaunched = LimitWatchPane(pane: after.paneID, subscription: .codexPersonal)
      .adopting(carried, at: ResumeClock(wall: clock.now, awake: clock.now.timeIntervalSince1970))
    let first = update(&relaunched, after, clock: clock)
    XCTAssertNotNil(relaunched.hit, "I8: the relaunched pane's watch knows the wait")
    XCTAssertEqual(first.shownBanner?.source, .limit, "and shows it")

    let dueAt = reset.addingTimeInterval(60)
    clock.set(dueAt.addingTimeInterval(-1))
    XCTAssertFalse(update(&relaunched, after, clock: clock).typeContinue, "a second short")
    clock.set(dueAt)
    let due = update(&relaunched, after, clock: clock)
    XCTAssertTrue(due.typeContinue)
    XCTAssertEqual(due.continueDue, dueAt)
    let limit = try XCTUnwrap(due.continueRelaunchedLimit, "the clearance names the limit the relaunched pane never read")
    XCTAssertEqual(limit.resetsAt, reset)
    let afterPlan = try XCTUnwrap(
      saved.noting(relaunched.carriedWait, of: conversation, state: after.current.signals.machine.state, at: clock.now), "the planned wait is dropped")
    XCTAssertTrue(afterPlan.isEmpty)

    let clearance = LimitContinueClearance(due: dueAt, resume: due.continueResume, relaunchedLimit: limit)
    let shown = ScreenBox()
    let resumed = try resumedScreen("r-resumed-120")
    shown.shown = resumed
    let support = SignalSupport(isCodexWriteEnabled: true, isCodexLimitContinueEnabled: true)
    let pane = MonitorInjectionPane(
      monitor: after, writer: cli, support: { support }, arbiter: { .granted }, limitContinue: clearance, screen: { shown.shown })
    let write = try XCTUnwrap(AutomationWrite.limitContinue(clearance, nonce: "0123456789abcdef"))
    let line = String(decoding: write.injection.lineWrite.dropFirst(6).dropLast(6), as: UTF8.self)
    let pastedScreen = pasted(resumed, line: line)
    let runner = PaneInjectionRunner { [clock] seconds in
      shown.shown = pastedScreen
      clock.set(clock.now.addingTimeInterval(seconds))
    }
    let outcome = await runner.run(write, into: pane, writeAhead: WriteAhead())
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(cli.writes, [write.injection.lineWrite, Data([0x0D])])
    XCTAssertEqual(cli.turnStarts, 1)

    relaunched = relaunched.notingContinueOutcome(failure: nil, at: clock.now)
    try cli.record("event_msg", ["type": "task_complete", "turn_id": "resumed", "last_agent_message": "Done."])
    clock.set(clock.now.addingTimeInterval(1))
    XCTAssertFalse(update(&relaunched, after, clock: clock).typeContinue)
    XCTAssertFalse(relaunched.isAdopted, "its turn ended the adopted wait")
    clock.set(clock.now.addingTimeInterval(3_600))
    XCTAssertFalse(update(&relaunched, after, clock: clock).typeContinue, "once per reset")
    XCTAssertEqual(cli.turnStarts, 1)
  }

  /// ⟲ The same relaunched pane with no relaunched limit in its clearance (today's write): the verdict holds it, and nothing is typed.
  func testWithoutTheRelaunchedLimitTheVerdictHolds() async throws {
    let folder = URL(fileURLWithPath: "/private/tmp/corc-i8-path-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    try (try records(through: ["launch", "L0", "L1"]).joined(separator: "\n") + "\n").write(to: rollout, atomically: false, encoding: .utf8)
    let hitAt = try XCTUnwrap(Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-02T17:00:52.471Z") as Date?)
    let clock = Clock(hitAt.addingTimeInterval(60))
    let cli = FakeCodex(rolloutPath: rollout.path, clock: clock)
    let after = monitor(folder: folder, rollout: rollout, launchedAt: hitAt.addingTimeInterval(60), clock: clock, tag: "after", source: cli)
    let dueAt = hitAt.addingTimeInterval(3_600)
    clock.set(dueAt)
    let clearance = LimitContinueClearance(due: dueAt, resume: .continueLine)
    let resumed = try resumedScreen("r-resumed-120")
    let support = SignalSupport(isCodexWriteEnabled: true, isCodexLimitContinueEnabled: true)
    let pane = MonitorInjectionPane(
      monitor: after, writer: cli, support: { support }, arbiter: { .granted }, limitContinue: clearance, screen: { resumed })
    let write = try XCTUnwrap(AutomationWrite.limitContinue(clearance, nonce: "0123456789abcdef"))
    let runner = PaneInjectionRunner { [clock] seconds in clock.set(clock.now.addingTimeInterval(seconds)) }
    let outcome = await runner.run(write, into: pane, writeAhead: WriteAhead())
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(cli.writes.isEmpty)
  }

  /// ⟲ Review HIGH-1 (review-i8-1112's probe): the owner pressed a key in the ORIGINAL limited pane after its limit. There the key holds the typed
  /// "continue" for good (Rule 5); the saved wait carries it, so the untouched relaunched pane types nothing either: the owner resumes, in
  /// today's words.
  func testAnOwnersKeyAtTheLimitHoldsAfterTheRelaunch() throws {
    let folder = URL(fileURLWithPath: "/private/tmp/corc-i8-path-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    try (try records(through: ["launch", "L0", "L1"]).joined(separator: "\n") + "\n").write(to: rollout, atomically: false, encoding: .utf8)
    let hitAt = try XCTUnwrap(Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-02T17:00:52.471Z") as Date?)
    let clock = Clock(hitAt.addingTimeInterval(2))
    let store = LimitWatchWaitStore(folder: folder.appendingPathComponent("data"))

    let before = monitor(folder: folder, rollout: rollout, launchedAt: hitAt.addingTimeInterval(-60), clock: clock, tag: "before")
    var original = LimitWatchPane(pane: before.paneID, subscription: .codexPersonal)
    _ = update(&original, before, clock: clock)
    let reset = try XCTUnwrap(original.hit?.resetsAt)
    let dueAt = reset.addingTimeInterval(60)

    // The owner's key in the limited pane, ten seconds after the hit.
    clock.set(hitAt.addingTimeInterval(10))
    _ = before.recordUserInput(isSubmitKey: false)
    _ = update(&original, before, clock: clock)
    XCTAssertTrue(original.isWaiting, "the running pane still waits")
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: hitAt)
    let originalHolds = before.current.signals.machine.injectionVerdict(
      for: .limitContinue, now: dueAt,
      context: VerdictContext(writeGate: .allowed, terminal: terminal, limitContinue: LimitContinueClearance(due: dueAt, resume: .continueLine))
    ).holds
    XCTAssertTrue(originalHolds.contains(.userTyping), "in the running pane the owner's key holds the continue: \(originalHolds)")
    XCTAssertNotNil(original.carriedWait?.ownerInputAt, "the saved wait carries the key")

    let conversation = try XCTUnwrap(LimitWatchConversation(record(before.paneID, resumes: false)))
    let saved = try XCTUnwrap(
      LimitWatchWaits(now: clock.now).noting(original.carriedWait, of: conversation, state: before.current.signals.machine.state, at: clock.now))
    try store.save(saved)

    // Corc crashes or updates; the same conversation is relaunched before the reset, and nothing happens in the new pane.
    let relaunchAt = hitAt.addingTimeInterval(60)
    clock.set(relaunchAt)
    let cli = FakeCodex(rolloutPath: rollout.path, clock: clock)
    let after = monitor(folder: folder, rollout: rollout, launchedAt: relaunchAt, clock: clock, tag: "after", source: cli)
    let carried = try XCTUnwrap(store.load(now: clock.now).waits.adoptable(for: record(after.paneID, resumes: true)))
    var relaunched = LimitWatchPane(pane: after.paneID, subscription: .codexPersonal)
      .adopting(carried, at: ResumeClock(wall: clock.now, awake: clock.now.timeIntervalSince1970))
    let first = update(&relaunched, after, clock: clock)
    XCTAssertEqual(first.shownBanner?.source, .limit, "the limit shows")
    XCTAssertTrue(first.shownBanner?.text.hasSuffix("Corc stopped waiting to type “continue”. Continue by hand.") ?? false, "in today's words")
    clock.set(dueAt)
    XCTAssertFalse(update(&relaunched, after, clock: clock).typeContinue)
    clock.set(dueAt.addingTimeInterval(3_600))
    XCTAssertFalse(update(&relaunched, after, clock: clock).typeContinue)
    XCTAssertTrue(cli.writes.isEmpty, "nothing typed into a conversation whose owner pressed a key at its limit")
  }
}
