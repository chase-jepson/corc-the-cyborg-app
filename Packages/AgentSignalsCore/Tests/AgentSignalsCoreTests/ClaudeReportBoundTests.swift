import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// cl5a, corc1's asks — how a report that no teammate's record answers ends, end to end on one manual clock: the pane's
/// real monitor tails its real spool and transcript, a stand-in Claude stamps every line on that clock, and the
/// injector's real runner waits on it. A PLAIN background sub-agent ends (`SubagentStop`), or a teammate messages
/// `main`, and its hand-back reaches the lead as a `UserPromptSubmit` (`<agent-message …>`) and a turn of its own: the
/// hold ends at that turn's confirmed end (review-cl5d SHOULD-1). With no turn of its own — no turn at all after an
/// interrupted teammate's lone `SubagentStop` or a message to a teammate not seen yet, or only the lead's own turn
/// that began before the line — it ends by its bound, `reportWaitSeconds` after the later of the line and the lead's
/// newest main-chain line (S5). Never before and never later; then a write goes in and is recorded. Every wait is a count of
/// clock steps: a mutant whose hold never ends fails at the deadline, it never hangs.
final class ClaudeReportBoundTests: XCTestCase {
  /// The App's timer (`AgentSignalsService.pollInterval`): one drain per step.
  private static let step: TimeInterval = 0.25
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// The one clock of the pane, the stand-in Claude and the runner. It moves only when told to.
  private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    let start: Date

    init(_ start: Date) {
      self.start = start
      current = start
    }

    func now() -> Date { lock.withLock { current } }
    func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    var seconds: TimeInterval { now().timeIntervalSince(start) }

    func advance(by seconds: TimeInterval) {
      lock.withLock { current = current.addingTimeInterval(seconds) }
    }

    func move(to seconds: TimeInterval) {
      lock.withLock { current = max(current, start.addingTimeInterval(seconds)) }
    }
  }

  /// Claude 2.1.293's side of the pane, stamped on the manual clock: its output, its hook lines naming a transcript,
  /// and its transcript. A pasted line is echoed, a multi-line paste shows as `[Pasted text #1 …]`, and a CR records
  /// the prompt (`UserPromptSubmit` with every marker).
  private final class ManualClaude: PaneOutputSource, PaneByteWriter, @unchecked Sendable {
    let folder: TempFolder
    let clock: ManualClock
    private let lock = NSLock()
    private var frames: [PaneOutput.Frame] = []
    private var prompt = ""
    private var turns = 0

    init(folder: TempFolder, clock: ManualClock) {
      self.folder = folder
      self.clock = clock
    }

    var transcript: String { folder.path("transcript.jsonl") }

    func print(_ text: String, at seconds: TimeInterval? = nil) {
      let at = seconds.map(clock.at) ?? clock.now()
      lock.withLock { frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: Data(text.utf8), at: at)) }
    }

    func hook(_ event: String, at seconds: TimeInterval? = nil, _ fields: [String: Any] = [:]) throws {
      var stdin = fields
      stdin["hook_event_name"] = event
      stdin["session_id"] = "s1"
      stdin["transcript_path"] = transcript
      let line = ClaudeHookProjection.line(
        stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
        at: seconds.map(clock.at) ?? clock.now())
      try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
    }

    func record(_ fields: [String: Any], at seconds: TimeInterval) throws {
      var record = fields
      record["timestamp"] = transcriptStamp(clock.at(seconds))
      try folder.append("transcript.jsonl", String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self) + "\n")
    }

    func turnDuration(at seconds: TimeInterval) throws {
      try folder.append("transcript.jsonl", turnDurationLine(at: clock.at(seconds)))
    }

    func output(after cursor: UInt64?) -> PaneOutput {
      lock.withLock {
        let start = cursor.map { Int($0) + 1 } ?? 0
        return PaneOutput(frames: start < frames.count ? Array(frames[start...]) : [], missedFrames: false)
      }
    }

    var exitedAt: Date? { nil }

    func write(_ bytes: Data, within seconds: TimeInterval) throws {
      let text = String(decoding: bytes, as: UTF8.self)
      if bytes == Data([0x0D]) {
        let (sent, turn): (String, Int) = lock.withLock {
          defer { prompt = "" }
          if !prompt.isEmpty { turns += 1 }
          return (prompt, turns)
        }
        guard !sent.isEmpty else { return }
        try hook("UserPromptSubmit", ["prompt_id": "m\(turn)", "prompt": sent])
        print("\r\n⏺ working")
      } else if text.hasPrefix("\u{1B}[200~"), text.hasSuffix("\u{1B}[201~") {
        let pasted = String(text.dropFirst(6).dropLast(6))
        lock.withLock { prompt += pasted }
        print(pasted.contains("\n") ? "[Pasted text #1 +\(pasted.split(separator: "\n").count) lines]" : pasted)
      }
    }
  }

  private struct Lead {
    let clock: ManualClock
    let claude: ManualClaude
    let monitor: AgentPaneMonitor

    /// The verdict for a message now, as the App's service reads it for a pane with no view.
    var holds: [InjectionHold] {
      let signals = monitor.current.signals
      let context = VerdictContext(
        writeGate: signals.writeGate(SignalSupport()), terminal: signals.terminal, claudeView: ClaudeViewReader.read(nil))
      return signals.machine.injectionVerdict(for: .message, now: clock.now(), context: context).holds
    }

    /// The App's timer up to `seconds`, one drain per step; the last step lands on `seconds`.
    func tick(to seconds: TimeInterval) {
      while clock.seconds < seconds - 0.000_001 {
        clock.advance(by: min(ClaudeReportBoundTests.step, seconds - clock.seconds))
        _ = monitor.poll()
      }
    }
  }

  /// A lead idle at its prompt: started, its prompt `p1` at 1 s, its `Stop` at 5 s confirmed by `turn_duration`.
  private func idleLead() throws -> Lead {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    let clock = ManualClock(Date())
    let claude = ManualClaude(folder: folder, clock: clock)
    try claude.hook("SessionStart", at: 0, ["source": "startup"])
    try claude.hook("UserPromptSubmit", at: 1, ["prompt_id": "p1", "prompt": "run the lanes"])
    try claude.hook(
      "Stop", at: 5, ["prompt_id": "p1", "last_assistant_message": "Lanes dispatched.", "background_tasks": []])
    try claude.turnDuration(at: 5.08)
    claude.print("\u{1B}[?2004h❯ ", at: 5.1)
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
      launchedAt: clock.start.addingTimeInterval(-1), launchVersion: "2.1.293", expectsStatusLine: false)
    let monitor = AgentPaneMonitors(clock: { clock.now() }).watch(
      paneID: UUID(), configuration: configuration, source: claude, rolledSpoolPath: folder.path("signals.1.jsonl"),
      spoolCapBytes: 8 * 1024 * 1024)
    let lead = Lead(clock: clock, claude: claude, monitor: monitor)
    lead.tick(to: 7)
    XCTAssertEqual(lead.holds, [], "the idle lead takes a message")
    return lead
  }

  /// What comes after the line that says a report is due.
  private enum After {
    /// A hand-back: a `UserPromptSubmit` (`<agent-message from=…>`, a fresh prompt id) at 20.3 s with its peer record,
    /// a turn of its own, its `Stop` at `endsAt`, confirmed.
    case handBack(from: String, endsAt: TimeInterval)
    /// Nothing more: no turn, no record.
    case nothing
  }

  /// A sub-agent's `SubagentStop` (no teammate's), as `trigger`.
  private static func subAgentStops(_ claude: ManualClaude) throws {
    try claude.hook(
      "SubagentStop",
      ["prompt_id": "p1", "agent_id": "aFAKE0000000000001", "agent_type": "general-purpose", "stop_hook_active": false,
       "last_assistant_message": "sub-done", "background_tasks": []])
  }

  /// A teammate's `SendMessage` to `recipient`, as `trigger`.
  private static func messageSent(to recipient: String) -> (ManualClaude) throws -> Void {
    { claude in
      try claude.hook(
        "PostToolUse",
        ["prompt_id": "p1", "agent_id": "av1o-mate-FAKE000000000001", "agent_type": "v1o-mate", "tool_name": "SendMessage",
         "tool_input": ["to": recipient, "summary": "mate done", "message": "mate-done"], "tool_use_id": "toolu_FAKE00000000000000000010"])
    }
  }

  /// `trigger` at `at` (20 s by default) on the idle lead — or inside its own turn, which then ends at 22 s — then
  /// `after`. The report hold must end at `releasesAt` — a turn's confirmation (its `turn_duration`) or the bound —
  /// never before and never past the next drain (the deadline: one second past it); then a write of `kind` goes in
  /// and is recorded.
  private func assertTheHoldEnds(
    at releasesAt: TimeInterval, after trigger: (ManualClaude) throws -> Void, at triggerAt: TimeInterval = 20,
    then after: After, insideTheLeadsTurn: Bool = false, kind: WriteKind = .message,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let lead = try idleLead()
    if insideTheLeadsTurn {
      // The lead's own turn, started before the line: its end is no hand-back's.
      lead.clock.move(to: 15)
      try lead.claude.hook("UserPromptSubmit", at: 15, ["prompt_id": "p2", "prompt": "run a sub-agent"])
      lead.claude.print("\r\n⏺ Agent(v1o sub)", at: 15)
      lead.tick(to: 15.25)
    }
    lead.clock.move(to: triggerAt)
    try trigger(lead.claude)
    lead.tick(to: triggerAt + 0.25)
    XCTAssertTrue(lead.holds.contains(.teammateReportDue), "the line holds: \(lead.holds)", file: file, line: line)

    // Each line is written when the clock reaches its stamp: the pane reads it at its next drain, never before.
    if insideTheLeadsTurn {
      lead.claude.print("\r\n❯ ", at: 21)
      lead.tick(to: 22)
      try lead.claude.hook("Stop", at: 22, ["prompt_id": "p2", "last_assistant_message": "sub ran", "background_tasks": []])
      try lead.claude.turnDuration(at: 22.08)
    }
    if case .handBack(let sender, let endsAt) = after {
      let handBack = "<agent-message from=\"\(sender)\">\nsub-done\n</agent-message>"
      try lead.claude.hook("UserPromptSubmit", at: triggerAt + 0.3, ["prompt_id": "p3", "prompt": handBack])
      try lead.claude.record(
        ["type": "user", "isSidechain": false, "promptId": "p3", "isMeta": true, "promptSource": "system", "turnOrigin": "peer",
         "origin": ["kind": "peer", "from": sender, "name": sender],
         "message": ["role": "user", "content": "Another Claude session sent a message:\n\(handBack)"]],
        at: triggerAt + 0.35)
      lead.claude.print("\r\n⏺ sub-done", at: triggerAt + 0.3)
      lead.tick(to: triggerAt + 0.5)
      XCTAssertEqual(lead.monitor.current.signals.machine.state, .working, "the hand-back's own turn runs", file: file, line: line)
      // Its last output a second before its `Stop`, so rule 4 is quiet when the turn ends.
      lead.tick(to: endsAt - 1)
      lead.claude.print("\r\nnoted\r\n❯ ", at: endsAt - 1)
      lead.tick(to: endsAt)
      XCTAssertTrue(lead.holds.contains(.teammateReportDue), "held through the turn: \(lead.holds)", file: file, line: line)
      try lead.claude.hook("Stop", at: endsAt, ["prompt_id": "p3", "last_assistant_message": "noted", "background_tasks": []])
      try lead.claude.turnDuration(at: endsAt + 0.08)
    }

    let deadline = releasesAt + 1
    var releasedAt: TimeInterval?
    while lead.clock.seconds < deadline {
      lead.tick(to: lead.clock.seconds + Self.step)
      if !lead.holds.contains(.teammateReportDue) {
        releasedAt = lead.clock.seconds
        break
      }
    }
    guard let releasedAt else {
      return XCTFail("the report hold never ended by \(deadline) s: \(lead.holds)", file: file, line: line)
    }
    XCTAssertGreaterThanOrEqual(releasedAt, releasesAt - 0.001, "never before its end", file: file, line: line)
    XCTAssertLessThan(releasedAt, releasesAt + Self.step + 0.001, "never later than its end", file: file, line: line)
    lead.tick(to: max(lead.clock.seconds, releasesAt + Self.step))

    let pane = MonitorInjectionPane(
      monitor: lead.monitor, writer: lead.claude, support: { SignalSupport() }, arbiter: { .granted }, screen: { nil })
    let clock = lead.clock
    let outcome = await PaneInjectionRunner(sleep: { clock.advance(by: $0) })
      .run(try ClaudePasteEchoFixture.write(kind: kind), into: pane, writeAhead: NoWriteAhead())
    guard case .recorded = outcome else { return XCTFail("\(outcome)", file: file, line: line) }
  }

  // MARK: A hand-back's own turn ends the hold at its end (review-cl5d SHOULD-1)

  /// ⟲ The reviewer's first timeline: a background sub-agent's `SubagentStop` at 20 s, its hand-back's turn ends at
  /// 25 s. Deliver Now is free right after 25 s — the turn's `Stop` and its `turn_duration` — not 15 s later.
  func testAPlainSubAgentsHandBackFreesWritesAtItsTurnsEnd() async throws {
    try await assertTheHoldEnds(
      at: 25.08, after: Self.subAgentStops, then: .handBack(from: "general-purpose", endsAt: 25), kind: .deliverNow)
  }

  /// ⟲ The reviewer's second timeline: a teammate's `SendMessage` to `main` at 41.16 s, its turn ends at 43 s: free
  /// right after 43 s.
  func testATeammatesMessageToMainFreesWritesAtItsTurnsEnd() async throws {
    try await assertTheHoldEnds(
      at: 43.08, after: Self.messageSent(to: "main"), at: 41.16, then: .handBack(from: "v1o-mate", endsAt: 43),
      kind: .deliverNow)
  }

  // MARK: The bound, where no turn of its own ends it (review-cl5d S5)

  /// ⟲ A sub-agent the lead ran in its own turn stops inside that turn: the turn began before the line, so its end
  /// (22 s) is no hand-back's. The hold ends by its bound: 15 s after that `Stop`, the lead's newest line — 37 s.
  func testAStopInsideTheLeadsOwnTurnEndsByItsBound() async throws {
    try await assertTheHoldEnds(
      at: 22 + AgentInputStateMachine.reportWaitSeconds, after: Self.subAgentStops, then: .nothing,
      insideTheLeadsTurn: true)
  }

  /// ⟲ A teammate messages another teammate whose own line did not come yet: the name may be the lead's under
  /// another name, so it holds; no lead turn comes at all, and the hold ends by its bound — 15 s after the line, the
  /// newest of all — 35 s.
  func testAMessageToATeammateNotSeenYetEndsByItsBound() async throws {
    try await assertTheHoldEnds(
      at: 20 + AgentInputStateMachine.reportWaitSeconds, after: Self.messageSent(to: "v1o-other"), then: .nothing)
  }

  /// ⟲ An interrupted teammate's lone `SubagentStop` (V1o C120: no reply, no `TeammateIdle`) and no notice turn after
  /// it — no turn at all, no record: the hold ends by its bound, 15 s after the line — 35 s.
  func testAnInterruptedTeammatesStopWithNoNoticeEndsByItsBound() async throws {
    try await assertTheHoldEnds(
      at: 20 + AgentInputStateMachine.reportWaitSeconds,
      after: { claude in
        try claude.hook(
          "SubagentStop",
          ["prompt_id": "p1", "agent_id": "av1o-mate-FAKE000000000013", "agent_type": "v1o-mate", "stop_hook_active": false,
           "background_tasks": [["id": "tFAKE0005", "type": "teammate", "status": "running", "description": "v1o mate"]]])
      }, then: .nothing)
  }

  // MARK: A notice queued behind a hand-back (cl5b, review-cl5d SHOULD-1's note)

  /// ⟲ A teammate goes idle (19.9 s) and a background sub-agent stops (20 s): one report due, from the later line. The
  /// sub-agent's hand-back runs first (20.3–25 s) and began after that line, so its end would free writes — but in a
  /// team session its `Stop` waits 10 s for word of its turn's end (no `turn_duration` while a teammate lives), and the
  /// teammate's idle notice, queued behind it, lands in that wait with the running prompt's id: the turn goes on. No
  /// write goes into the notice turn; only its own end, past its own 10 s wait (38 s), frees them.
  func testANoticeQueuedBehindAHandBackHoldsUntilItsOwnEnd() async throws {
    let lead = try idleLead()
    let teammate: [String: Any] = ["id": "tFAKE0006", "type": "teammate", "status": "running", "description": "v1o mate"]
    lead.clock.move(to: 19.9)
    try lead.claude.hook(
      "TeammateIdle",
      ["prompt_id": "p1", "agent_id": "av1o-mate-FAKE000000000014", "agent_type": "v1o-mate", "teammate_name": "v1o-mate"])
    lead.clock.move(to: 20)
    try Self.subAgentStops(lead.claude)
    lead.tick(to: 20.25)
    XCTAssertTrue(lead.holds.contains(.teammateReportDue), "\(lead.holds)")

    let handBack = "<agent-message from=\"general-purpose\">\nsub-done\n</agent-message>"
    try lead.claude.hook("UserPromptSubmit", at: 20.3, ["prompt_id": "p3", "prompt": handBack])
    try lead.claude.record(
      ["type": "user", "isSidechain": false, "promptId": "p3", "isMeta": true, "promptSource": "system", "turnOrigin": "peer",
       "origin": ["kind": "peer", "from": "general-purpose", "name": "general-purpose"],
       "message": ["role": "user", "content": "Another Claude session sent a message:\n\(handBack)"]],
      at: 20.35)
    lead.claude.print("\r\n⏺ sub-done", at: 20.3)
    lead.tick(to: 24)
    lead.claude.print("\r\nnoted\r\n❯ ", at: 24)
    lead.tick(to: 25)
    try lead.claude.hook("Stop", at: 25, ["prompt_id": "p3", "last_assistant_message": "noted", "background_tasks": [teammate]])
    lead.tick(to: 25.5)
    try lead.claude.record(
      ["type": "user", "isSidechain": false, "promptId": "p3",
       "message": ["role": "user", "content": "Another Claude session sent a message:\n<teammate-message teammate_id=\"v1o-mate\" color=\"blue\">\n{\"type\":\"idle_notification\"}\n</teammate-message>"]],
      at: 25.6)
    lead.claude.print("\r\n⏺ Teammate @v1o-mate finished", at: 25.6)
    for seconds in [26.0, 30, 35.5, 37.5] {
      lead.tick(to: seconds)
      XCTAssertTrue(lead.holds.contains(.agentWorking), "\(seconds) s: the notice turn runs: \(lead.holds)")
      XCTAssertTrue(lead.holds.contains(.teammateReportDue), "\(seconds) s: its report is due: \(lead.holds)")
    }
    lead.claude.print("\r\nnotice-ok\r\n❯ ", at: 27)
    try lead.claude.hook("Stop", at: 28, ["prompt_id": "p3", "last_assistant_message": "notice-ok", "background_tasks": [teammate]])
    lead.tick(to: 37.75)
    XCTAssertFalse(lead.holds.isEmpty, "the notice turn's Stop still waits: \(lead.holds)")
    lead.tick(to: 38.5)
    XCTAssertEqual(lead.holds, [], "the notice turn's own end frees writes")
    let pane = MonitorInjectionPane(
      monitor: lead.monitor, writer: lead.claude, support: { SignalSupport() }, arbiter: { .granted }, screen: { nil })
    let clock = lead.clock
    let outcome = await PaneInjectionRunner(sleep: { clock.advance(by: $0) })
      .run(try ClaudePasteEchoFixture.write(kind: .message), into: pane, writeAhead: NoWriteAhead())
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
  }
}

private struct NoWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
