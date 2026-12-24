import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// Core-three I1b #1 — one pane's sources folded: the spool, the CLI's own file, the PTY output and the
/// keystroke tap; the owner's prompt proof (§16); the record watch; the per-generation version gate
/// (I1b #5).
final class AgentPaneSignalsTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    return folder
  }

  private func pane(
    _ folder: TempFolder, provider: Provider = .claude, generation: UInt64 = 1, launchedAt: Date = Clock.at(0),
    launchVersion: String? = "2.1.293"
  ) -> AgentPaneSignals {
    let subscription = provider == .claude ? Subscription.claudePersonal : Subscription.codexPersonal
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: generation, subscription: subscription, spoolPath: folder.path("signals.jsonl"),
        launchedAt: launchedAt, launchVersion: launchVersion, expectsStatusLine: true))
  }

  private func hook(
    _ folder: TempFolder, _ event: String, at seconds: TimeInterval, generation: UInt64 = 1, _ fields: [String: Any] = [:]
  ) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = stdin["transcript_path"] ?? folder.path("transcript.jsonl")
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: generation,
      at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  private func statusLine(_ folder: TempFolder, at seconds: TimeInterval, version: String, used: Double) throws {
    let stdin: [String: Any] = [
      "session_id": "s1", "version": version, "model": ["id": "claude-opus"],
      "context_window": [
        "context_window_size": 200_000, "used_percentage": used,
        "current_usage": ["input_tokens": 100, "output_tokens": 5, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0],
      ],
    ]
    let line = StatusLineProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), agent: testAgent, generation: 1, at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  private func transcriptTurn(prompt: String, promptID: String, reply: String, at seconds: TimeInterval) -> String {
    let stamp = { (offset: TimeInterval) in Clock.at(seconds + offset).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)) }
    return """
      {"type":"user","isSidechain":false,"promptId":"\(promptID)","message":{"role":"user","content":"\(prompt)"},"timestamp":"\(stamp(0))"}
      {"type":"assistant","isSidechain":false,"message":{"id":"m-\(promptID)","content":[{"type":"text","text":"\(reply)"}],"usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":20,"output_tokens":3}},"timestamp":"\(stamp(1))"}
      {"type":"system","subtype":"turn_duration","isSidechain":false,"timestamp":"\(stamp(2))"}

      """
  }

  /// A typed or pasted prompt's transcript user record (C0's 2.1.293 shape).
  private func transcriptPrompt(_ prompt: String, promptID: String, at seconds: TimeInterval) -> String {
    let stamp = Clock.at(seconds).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    return #"{"type":"user","isSidechain":false,"promptId":"\#(promptID)","promptSource":"typed","origin":{"kind":"human"},"turnOrigin":"human","message":{"role":"user","content":"\#(prompt)"},"timestamp":"\#(stamp)"}"#
      + "\n"
  }

  private func drained(_ signals: AgentPaneSignals, at seconds: TimeInterval) -> (AgentPaneSignals, [PaneSignalEvent]) {
    let step = signals.draining(now: Clock.at(seconds))
    return (step.signals, step.events)
  }

  private func prompts(_ events: [PaneSignalEvent]) -> [PanePrompt] {
    events.compactMap { if case .prompt(let prompt) = $0 { prompt } else { nil } }
  }

  // MARK: The fold

  /// ⟲ The spool, the transcript the hooks name, and the PTY fold into one state: at the prompt after a
  /// clean turn end, the turn assembled from the transcript, paste mode on, an exact reading.
  func testTheThreeSourcesFoldIntoOneSnapshot() throws {
    let folder = try folder()
    var signals = pane(folder)
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    (signals, _) = drained(signals, at: 1.5)
    XCTAssertEqual(signals.cliFilePath, folder.path("transcript.jsonl"))
    try hook(folder, "UserPromptSubmit", at: 2, ["prompt_id": "p1", "prompt": "hello"])
    try folder.write("transcript.jsonl", transcriptTurn(prompt: "hello", promptID: "p1", reply: "Hi there.", at: 2))
    try hook(folder, "Stop", at: 4, ["prompt_id": "p1", "last_assistant_message": "Hi there.", "background_tasks": []])
    try statusLine(folder, at: 4.5, version: "2.1.293", used: 12)
    signals = signals.feedingOutput(Data("\u{1B}[?2004h❯ ".utf8), at: Clock.at(4.6))
    let (folded, events) = drained(signals, at: 6)
    XCTAssertEqual(folded.machine.state, .atPrompt(since: Clock.at(4)))
    XCTAssertTrue(folded.terminal.isBracketedPasteOn)
    let turns = events.compactMap { if case .turn(let turn) = $0 { turn } else { nil } }
    XCTAssertEqual(turns.map(\.finalText), ["Hi there."])
    let reading = folded.reading(now: Clock.at(6))
    XCTAssertEqual(reading.label, .exact)
    XCTAssertEqual(reading.usedPercent, 12)
    XCTAssertEqual(prompts(events).map(\.source), [.hook, .transcript])
  }

  /// ⟲ A transcript created before this generation launched is a resumed conversation: its old turns
  /// and prompts are not replayed; its last usage sample is read from the end.
  func testAResumedTranscriptsHistoryIsNotReplayed() throws {
    let folder = try folder()
    try folder.write("transcript.jsonl", transcriptTurn(prompt: "old", promptID: "p0", reply: "Old reply.", at: -100))
    var signals = pane(folder, launchedAt: Date().addingTimeInterval(3_600))
    try hook(folder, "SessionStart", at: 1, ["source": "resume"])
    let (folded, events) = drained(signals, at: 2)
    signals = folded
    XCTAssertTrue(events.allSatisfy { if case .turn = $0 { false } else { true } }, "an old turn was replayed")
    XCTAssertEqual(prompts(events), [])
    XCTAssertEqual(signals.reading(now: Clock.at(2)).usedTokens, 30, "the last usage sample was not read")
    try folder.append("transcript.jsonl", transcriptTurn(prompt: "new", promptID: "p1", reply: "New reply.", at: 3))
    let (_, later) = drained(signals, at: 6)
    XCTAssertEqual(later.compactMap { if case .turn(let turn) = $0 { turn.finalText } else { nil } }, ["New reply."])
  }

  /// ⟲ A transcript created after the launch is read from its start, even if it already holds records
  /// when the hooks first name it.
  func testANewTranscriptIsReadFromItsStart() throws {
    let folder = try folder()
    try folder.write("transcript.jsonl", transcriptTurn(prompt: "first", promptID: "p1", reply: "First reply.", at: 2))
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    let (_, events) = drained(pane(folder, launchedAt: Date().addingTimeInterval(-60)), at: 5)
    XCTAssertEqual(events.compactMap { if case .turn(let turn) = $0 { turn.finalText } else { nil } }, ["First reply."])
  }

  /// ⟲ A background drain reads at most `maxReads` chunks of a file and the next goes on from there;
  /// a drain for a write reads to the end.
  func testABoundedDrainGoesOnWhereItStopped() throws {
    let folder = try folder()
    // 1.5 MB of another generation's lines: more than one read (1 MB).
    let stdin = try JSONSerialization.data(withJSONObject: ["hook_event_name": "PreToolUse", "tool_name": "Bash"])
    let line = String(decoding: ClaudeHookProjection.line(stdin: stdin, event: "PreToolUse", agent: testAgent, generation: 2, at: Clock.at(1)), as: UTF8.self)
    try folder.write("signals.jsonl", String(repeating: line, count: 1_500_000 / line.utf8.count))
    try hook(folder, "SessionStart", at: 3, ["source": "startup"])
    let first = pane(folder).draining(now: Clock.at(4), maxReads: 1).signals
    XCTAssertEqual(first.machine.state, .starting, "one read cannot reach the end")
    XCTAssertEqual(first.draining(now: Clock.at(5)).signals.machine.state, .atPrompt(since: Clock.at(3)))
    XCTAssertEqual(pane(folder).draining(now: Clock.at(4)).signals.machine.state, .atPrompt(since: Clock.at(3)))
  }

  /// ⟲ (review-i1b B9) A CLI that exits with no `SessionEnd` holds every write: the session has ended.
  func testAnExitWithNoSessionEndEndsTheSession() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    try hook(folder, "UserPromptSubmit", at: 2, ["prompt_id": "p1", "prompt": "x"])
    try hook(folder, "Stop", at: 4, ["prompt_id": "p1", "last_assistant_message": "ok", "background_tasks": []])
    let atPrompt = drained(pane(folder), at: 5).0
    XCTAssertEqual(atPrompt.machine.state, .atPrompt(since: Clock.at(4)))
    let exited = atPrompt.notingExit(at: Clock.at(6))
    XCTAssertEqual(exited.machine.state, .exited)
    XCTAssertEqual(
      exited.machine.injectionVerdict(for: .deliverNow, now: Clock.at(9), context: openContext()).holds, [.sessionEnded])
  }

  /// ⟲ (review-i1b B4) Another generation's line is skipped without decoding it — even one too broken
  /// to decode; a broken line of this generation still holds the pane.
  func testAnotherGenerationsLinesAreSkippedWithoutDecoding() {
    let reader = SignalSpoolReader(agent: testAgent, generation: 2, subscription: testAccount)
    XCTAssertEqual(reader.read(line: Data(#"{"agent":"a","at":1,"event":"Stop","gen":1,"src":"hook","reply_head":"#.utf8)), .otherGeneration(1))
    guard case .unreadable = reader.read(line: Data(#"{"agent":"a","at":1,"gen":2,"src":"ho"#.utf8)) else {
      return XCTFail("a broken line of this generation must read as unreadable")
    }
    XCTAssertEqual(SignalSpoolReader.quickGeneration(Data(#"{"at":1,"event":"x","gen":12,"v":1}"#.utf8)), 12)
    XCTAssertEqual(SignalSpoolReader.quickGeneration(Data(#"{"reply_head":""gen":7","v":1}"#.utf8)), nil, "an escaped quote is text")
  }

  /// ⟲ Lines of another generation of the same agent are skipped.
  func testAnotherGenerationsLinesAreSkipped() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, generation: 2, ["source": "startup"])
    let (folded, events) = drained(pane(folder), at: 3)
    XCTAssertEqual(folded.machine.state, .starting)
    XCTAssertEqual(events, [])
  }

  /// ⟲ Output the scrollback dropped before it was read holds the pane until the next clean turn end.
  func testMissedOutputHoldsUntilTheNextTurnEnd() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    var signals = drained(pane(folder), at: 1.5).0.notingMissedOutput(at: Clock.at(2))
    XCTAssertEqual(signals.machine.state, .unknown("Corc may have missed a signal: it lost some of the session's output."))
    try hook(folder, "UserPromptSubmit", at: 3, ["prompt_id": "p1", "prompt": "x"])
    try hook(folder, "Stop", at: 5, ["prompt_id": "p1", "last_assistant_message": "ok", "background_tasks": []])
    signals = drained(signals, at: 6).0
    XCTAssertEqual(signals.machine.state, .atPrompt(since: Clock.at(5)))
  }

  /// A Codex rollout the App found open is followed from its start when it is new; a `task_complete`
  /// is its first turn end.
  func testACodexRolloutIsFollowed() throws {
    let folder = try folder()
    let rollout = """
      {"timestamp":"2026-10-07T22:43:22.000Z","type":"session_meta","payload":{"id":"r1","cwd":"/private/tmp/x","cli_version":"0.157.1"}}
      {"timestamp":"2026-10-07T22:43:23.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}
      {"timestamp":"2026-10-07T22:43:25.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":"done"}}

      """
    try folder.write("rollout.jsonl", rollout)
    let signals = pane(folder, provider: .codex, launchVersion: nil).followingCLIFile(folder.path("rollout.jsonl"))
    let (folded, _) = drained(signals, at: 10)
    XCTAssertEqual(folded.reportedVersion, "0.157.1")
    guard case .atPrompt = folded.machine.state else { return XCTFail("\(folded.machine.state)") }
  }

  /// ⟲ review-anyver LOW-1: a change a Codex pane's own self-check found holds it too, once Codex writes are on and
  /// its version is listed — fail closed for both providers. While Codex writes are off, that pause comes first.
  func testAChangedContractHoldsACodexPaneToo() throws {
    let folder = try folder()
    let rollout = """
      {"timestamp":"2026-10-07T22:43:22.000Z","type":"session_meta","payload":{"id":"r1","cwd":"/private/tmp/x","cli_version":"0.161.0"}}
      {"timestamp":"2026-10-07T22:43:23.000Z","payload":{"type":"task_started","turn_id":"t1"}}

      """
    try folder.write("rollout.jsonl", rollout)
    let signals = pane(folder, provider: .codex, launchVersion: "0.161.0").followingCLIFile(folder.path("rollout.jsonl"))
    let (folded, _) = drained(signals, at: 10)
    guard case .failed(let findings) = folded.selfCheck.result else { return XCTFail("\(folded.selfCheck.result)") }
    XCTAssertEqual(
      folded.writeGate(SignalSupport(isCodexWriteEnabled: true)),
      .paused(.contractChanged(.codex, version: "0.161.0", findings: findings)))
    XCTAssertEqual(folded.writeGate(SignalSupport()), .paused(.providerWritesOff(.codex)), "Codex writes off come first")
  }

  /// ⟲ review-cxw L4, by its records' stamps now (C0b3 delta 2): a Codex rollout's records from before
  /// this process launched — a resumed conversation's old `task_complete` — never release writes,
  /// whatever the file's creation time says (unknown here); the same records after the launch are read.
  func testACodexRolloutsRecordsBeforeTheLaunchAreSkipped() throws {
    let folder = try folder()
    let rollout = """
      {"timestamp":"2026-10-07T22:43:22.000Z","type":"session_meta","payload":{"id":"r1","cwd":"/private/tmp/x","cli_version":"0.157.1"}}
      {"timestamp":"2026-10-07T22:43:23.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}
      {"timestamp":"2026-10-07T22:43:25.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":"done"}}

      """
    try folder.write("rollout.jsonl", rollout)
    let resumed = pane(folder, provider: .codex, launchedAt: Clock.at(6), launchVersion: nil)
      .followingCLIFile(folder.path("rollout.jsonl")) { _ in nil }
    XCTAssertEqual(drained(resumed, at: 10).0.machine.state, .starting)
    let new = pane(folder, provider: .codex, launchVersion: nil).followingCLIFile(folder.path("rollout.jsonl")) { _ in nil }
    guard case .atPrompt = drained(new, at: 10).0.machine.state else { return XCTFail("its records after the launch are read") }
  }

  // MARK: The owner's prompt proof (§16)

  /// ⟲ Keys typed, then the owner's own Enter: the prompt is proven the owner's — from the hook, and
  /// the transcript record of the same prompt takes the hook's proof.
  func testTypedKeysAndTheOwnersEnterProveTheOwner() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    var signals = drained(pane(folder), at: 1.5).0
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(2))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(2.5))
    try hook(folder, "UserPromptSubmit", at: 2.6, ["prompt_id": "p1", "prompt": "hi"])
    try folder.write("transcript.jsonl", transcriptTurn(prompt: "hi", promptID: "p1", reply: "ok", at: 2.6))
    let found = prompts(drained(signals, at: 5).1)
    XCTAssertEqual(found.map(\.isOwnerProven), [true, true])
  }

  /// ⟲ CommandOS's own CR never passes the tap: its prompt consumed no owner Enter, so it is not proven.
  func testAnAutomationPromptIsNotTheOwners() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    var signals = drained(pane(folder), at: 1.5).0
    signals = signals.notingAutomationWrite(at: Clock.at(2))
    try hook(folder, "UserPromptSubmit", at: 2.6, ["prompt_id": "p1", "prompt": "Corc message 1a2b3c4d5e6f7a8b"])
    XCTAssertEqual(prompts(drained(signals, at: 5).1).map(\.isOwnerProven), [false])
  }

  /// ⟲ A submission that consumed no Enter of the owner's (a background or scheduled prompt) is not
  /// the owner's, even with keys typed before it.
  func testASubmissionWithoutTheOwnersEnterIsNotTheOwners() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    var signals = drained(pane(folder), at: 1.5).0
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(2.2))
    try hook(folder, "UserPromptSubmit", at: 2.6, ["prompt_id": "p1", "prompt": "background task"])
    XCTAssertEqual(prompts(drained(signals, at: 5).1).map(\.isOwnerProven), [false])
  }

  /// ⟲ An Enter alone after CommandOS's paste (no key typed since) sends CommandOS's text: not proven.
  func testAnEnterAloneAfterAnAutomationPasteIsNotTheOwners() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    var signals = drained(pane(folder), at: 1.5).0
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(1.8))
    signals = signals.notingAutomationWrite(at: Clock.at(2))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(3))
    try hook(folder, "UserPromptSubmit", at: 3.1, ["prompt_id": "p1", "prompt": "x"])
    // Its record, as Claude writes a pasted prompt's (V1k K4: typed, human), 0.1 s after: the held Enter's word.
    try folder.write("transcript.jsonl", transcriptPrompt("x", promptID: "p1", at: 3.2))
    XCTAssertEqual(prompts(drained(signals, at: 5).1).map(\.isOwnerProven), [false, false], "its line's and its record's")
  }

  // MARK: The record watch

  /// ⟲ A watch sees the agent's record of a prompt however many signals came first (the machine keeps
  /// only the newest 64 for its own checks).
  func testTheRecordWatchSeesAPromptInABusyPane() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    let id = UUID()
    var signals = drained(pane(folder), at: 1.5).0.watchingRecord(id, markers: ["1a2b3c4d5e6f7a8b", "0000beef0000beef"], since: Clock.at(2))
    try hook(folder, "UserPromptSubmit", at: 2.5, ["prompt_id": "p1", "prompt": "Corc message 1a2b3c4d5e6f7a8b … 0000beef0000beef"])
    for index in 0..<80 { try hook(folder, "PreToolUse", at: 3 + Double(index) / 100, ["tool_name": "Bash"]) }
    signals = drained(signals, at: 5).0
    XCTAssertEqual(signals.recordedAt(id), Clock.at(2.5))
    XCTAssertEqual(PromptRecordCheck.check(
      markers: ["1a2b3c4d5e6f7a8b", "0000beef0000beef"], writtenAt: Clock.at(2), signals: signals.machine.recentSignals,
      now: Clock.at(9)), .unconfirmed, "the machine's own window lost it, as review-s1 warned")
  }

  /// A prompt with only the preface's id is not the write's record: the body never arrived.
  func testThePrefaceAloneIsNotTheRecord() throws {
    let folder = try folder()
    let id = UUID()
    var signals = pane(folder).watchingRecord(id, markers: ["1a2b3c4d5e6f7a8b", "0000beef0000beef"], since: Clock.at(2))
    try hook(folder, "UserPromptSubmit", at: 2.5, ["prompt_id": "p1", "prompt": "Corc message 1a2b3c4d5e6f7a8b"])
    signals = drained(signals, at: 5).0
    XCTAssertNil(signals.recordedAt(id))
  }

  // MARK: The version gate, per generation (I1b #5)

  /// ⟲ The generation's own status line names the version that runs: a newer one than the launch read changes
  /// nothing for writes (Chase's 2026-10-23 ruling), and the self-check result travels with the gate. One CommandOS
  /// can't read pauses them.
  func testTheGenerationsOwnVersionGatesItsWrites() throws {
    let folder = try folder()
    var signals = pane(folder, launchVersion: "2.1.293")
    XCTAssertEqual(signals.writeGate(SignalSupport()), .allowed)
    try statusLine(folder, at: 2, version: "2.1.311", used: 5)
    signals = drained(signals, at: 3).0
    XCTAssertEqual(signals.cliVersion, "2.1.311")
    XCTAssertEqual(signals.writeGate(SignalSupport()), .allowed)
    guard case .pending = signals.selfCheck.result else { return XCTFail("\(signals.selfCheck.result)") }
    try statusLine(folder, at: 4, version: "dev", used: 5)
    signals = drained(signals, at: 5).0
    XCTAssertEqual(signals.writeGate(SignalSupport()), .paused(.versionUnknown(.claude)))
  }
}
