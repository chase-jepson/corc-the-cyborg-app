import Foundation
import SessionAllocation
@testable import AgentSignalsCore

/// A fake Codex 0.157.1 pane for the injector tests, played as C0b saw the real one (no real CLI, no
/// model call): it turns bracketed paste on; a short paste is drawn inline, a multi-line one as
/// `[Pasted Content N chars]` (N: its Unicode scalars) right after what the composer holds, with no space
/// (C0b-4). It has no
/// rollout until its first prompt (C0b-1). A CR at idle starts a turn: `task_started`, then ONE user
/// message holding everything pasted, joined with no separator (C0b-4). A CR while a turn runs joins
/// that turn as a steer: a user message and no new `task_started` (C0b-2). At an approval dialog only
/// the `exec` call and its `token_usage_record` are written (C0b-2/-6). Records use the live shapes
/// (`codex/c0b-rollout-turns.jsonl`) with the fake clock's times. Time moves only with the runner's
/// sleeps.
actor FakeCodexPane: InjectionPane {
  static let launchedAt = Clock.at(0)

  nonisolated let folder: TempFolder
  let rolloutPath: String
  private(set) var now: Date
  private(set) var signals: AgentPaneSignals
  /// Every byte the injector wrote, write by write.
  private(set) var writes: [Data] = []
  private(set) var breakerReasons: [String] = []
  /// What the composer holds now.
  private var composer = ""
  private var isTurnRunning = false
  private var ordinal = 0
  private var turnCount = 0

  var gate: WriteGate = .allowed
  /// The gate once a write's first byte went in (the toggle turned off mid-write, CX7).
  var gateOnceWritten: WriteGate?
  var isRotationHold = false
  var isInputLocked = false
  /// Which conversation the screen shows (CT-122): before the first write, and once one went in.
  var screen: CodexScreenReading? = .mainConversation
  var screenOnceWritten: CodexScreenReading?
  /// The pane's size settles at this time: until then the screen reads as the reader reads a look across a resize (CX8g).
  var sizeSettlesAt: Date?
  /// The same, set by the first byte: this many seconds on.
  var sizeSettlesOnceWritten: TimeInterval?
  /// Codex redraws the new size: until this time every drain sees one more frame of it, whatever `sizeSettlesAt` says. The quiet rule counts from the last (CX8h).
  var redrawPrintsUntil: Date?
  /// A sub-agent starts once a write's first byte went in (M3).
  var startsSubAgentOnceWritten = false
  /// The look at the input box the verdict stands on (CX7): nil, no look.
  var boxLook: ClaudeBoxLook?
  /// Read the gate from the pane's own self-check, as the monitor does, with writes on (A4, CX6). Off: `gate` alone.
  var readsItsOwnGate = false

  init(generation: UInt64 = 1) throws {
    folder = try TempFolder()
    rolloutPath = folder.path("rollout.jsonl")
    try folder.write("signals.jsonl", "")
    now = Self.launchedAt
    signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: generation, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Self.launchedAt, launchVersion: "0.157.1", expectsStatusLine: false))
  }

  // MARK: The fake CLI

  /// Codex starts in a trusted folder: paste mode on, its composer drawn. No rollout yet.
  func start() {
    output("\u{1B}[?2004h› Ask Codex to do anything")
  }

  /// Codex starts in a folder its config does not trust: the trust dialog (C0b-6), nothing else.
  func startAtTrustDialog() throws {
    output("\u{1B}[?2004h" + (try C0bFixture.screen("Trust dialog")))
  }

  /// One whole owner turn: typed, sent, answered.
  func ownerTurn(_ text: String = "fix the bug") throws {
    try type(text)
    try enter()
    advance(2)
    try finishTurn(reply: "Done.")
  }

  func type(_ text: String) throws {
    for character in text {
      signals = signals.recordingUserInput(isSubmitKey: false, at: now)
      composer.append(character)
      output(String(character))
      advance(0.05)
    }
  }

  /// An Enter Codex takes with no prompt: the trust dialog's, `/side` (live recheck, 2026-11-03).
  func enterWithNoPrompt() {
    signals = signals.recordingUserInput(isSubmitKey: true, at: now)
  }

  /// A key that is no text edit and no Enter, with what the screen showed as it went in: ^c on a `/side` box (live run, 2026-11-03), Shift-Tab on main.
  func otherKey(on screen: PaneScreen?) {
    signals = signals.recordingUserInput(isSubmitKey: false, codexLook: CodexOverlayLook(on: screen), at: now)
  }

  func enter() throws {
    signals = signals.recordingUserInput(isSubmitKey: true, at: now)
    try submit()
  }

  /// A token count, as a real turn has before it ends: what the self-check rests on (CX6).
  func tokenCount() throws {
    try record("event_msg", ["type": "token_count", "info": ["model_context_window": 258_400, "last_token_usage": ["total_tokens": 10]], "rate_limits": NSNull()])
  }

  /// One `subAgentThread` record's payload, as the rollout has it (M3).
  func subAgentRecord(_ type: String, _ payload: [String: Any]) throws {
    try record(type, payload)
  }

  /// What a look at the sub-agents' own files found, read now (M3).
  func subAgentFiles(_ reads: [String: CodexSubAgentFileRead]) {
    let report = CodexSubAgentFilesReport(reads: reads, nested: CodexSubAgentLedger())
    signals = signals.withCodexThread(signals.codexThread.withSubAgentFiles(report, at: now))
  }

  /// The running turn ends: the final answer, then `task_complete` last (C0b-1).
  func finishTurn(reply: String) throws {
    try record("response_item", ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": reply]]])
    advance(0.1)
    try record("event_msg", ["type": "task_complete", "turn_id": "t\(turnCount)", "last_agent_message": reply])
    isTurnRunning = false
    output("\r\n› Ask Codex to do anything")
  }

  /// The running turn ends as a goal turn does on 0.161.0 (C0b2 R1, R5): the screen draws the composer
  /// `quietFor` seconds before `task_complete`, and nothing after it. Codex shows its goal in the footer.
  func finishTurn(reply: String, quietFor seconds: TimeInterval) throws {
    output("\r\n• \(reply)\r\n› Ask Codex to do anything   Pursuing goal (0s)")
    advance(seconds)
    try record("response_item", ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": reply]]])
    try record("event_msg", ["type": "task_complete", "turn_id": "t\(turnCount)", "last_agent_message": reply])
    isTurnRunning = false
  }

  /// A goal continuation: `after` seconds past the last `task_complete`, with no input, Codex starts a
  /// turn whose root is the goal's turn and opens it with its own template (C0b2 R5, G2).
  func goalContinuation(after seconds: TimeInterval) throws {
    advance(seconds)
    let root = "t\(turnCount)"
    isTurnRunning = true
    turnCount += 1
    try record("event_msg", ["type": "task_started", "turn_id": "t\(turnCount)", "root_turn_id": root, "model_context_window": 258_400])
    try record(
      "response_item",
      [
        "type": "message", "role": "user",
        "content": [["type": "input_text", "text": "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal."]],
        "internal_chat_message_metadata_passthrough": ["content_item_kinds": ["goal.internal_context"]],
      ])
    output("\r\n• Working (0s • esc to interrupt)")
  }

  /// The running turn asks to run a command: the `exec` call and its `token_usage_record`, then nothing
  /// while the dialog waits (C0b-2, T3).
  func showApprovalDialog() throws {
    try record(
      "response_item",
      ["type": "custom_tool_call", "status": "completed", "call_id": "call_FAKE", "name": "exec", "input": "await tools.exec_command({cmd:\"pwd\"})"])
    advance(0.007)
    try record("token_usage_record", nil)
    output(try C0bFixture.screen("T3: approval dialog"))
  }

  func output(_ text: String) {
    signals = signals.feedingOutput(Data(text.utf8), at: now)
  }

  func advance(_ seconds: TimeInterval) {
    now = now.addingTimeInterval(seconds)
  }

  private func submit() throws {
    guard !composer.isEmpty else { return }
    let text = composer
    composer = ""
    if !isTurnRunning {
      isTurnRunning = true
      turnCount += 1
      advance(0.02)
      try record("event_msg", ["type": "task_started", "turn_id": "t\(turnCount)", "root_turn_id": "t\(turnCount)", "model_context_window": 258_400])
    }
    try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]])
    output("\r\n• Working (0s • esc to interrupt)")
  }

  /// Appends one rollout record; the first prompt creates the rollout (with `session_meta`), and the
  /// pane follows it from then on, as the App does once it finds it open.
  private func record(_ type: String, _ payload: [String: Any]?) throws {
    if !FileManager.default.fileExists(atPath: rolloutPath) {
      try folder.write("rollout.jsonl", "")
      try append("session_meta", ["id": "r1", "cwd": "/private/tmp/x", "cli_version": "0.157.1"])
      signals = signals.followingCLIFile(rolloutPath).withHistoryScanned()
    }
    try append(type, payload)
  }

  private func append(_ type: String, _ payload: [String: Any]?) throws {
    ordinal += 1
    var object: [String: Any] = ["timestamp": Self.iso.format(now), "ordinal": ordinal, "type": type]
    if let payload { object["payload"] = payload }
    let line = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try folder.append("rollout.jsonl", String(decoding: line, as: UTF8.self) + "\n")
  }

  private static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  // MARK: InjectionPane

  func drain() async -> InjectionPaneState {
    if let until = redrawPrintsUntil, now < until { output("a redraw's frame") }
    signals = signals.draining(now: now).signals
    let context = VerdictContext(
      writeGate: readsItsOwnGate ? signals.writeGate(SignalSupport(isCodexWriteEnabled: true)) : writes.isEmpty ? gate : gateOnceWritten ?? gate, terminal: signals.terminal, isRotationHold: isRotationHold, isInputLocked: isInputLocked,
      claudeBox: boxLook, codexScreen: sizeSettlesAt.map { now < $0 } == true ? .cannotTell(.sizeSettling) : writes.isEmpty ? screen : screenOnceWritten ?? screen)
    return InjectionPaneState(now: now, signals: signals, context: context)
  }

  func write(_ bytes: Data) async throws {
    writes.append(bytes)
    if let seconds = sizeSettlesOnceWritten {
      sizeSettlesOnceWritten = nil
      sizeSettlesAt = now.addingTimeInterval(seconds)
    }
    if startsSubAgentOnceWritten {
      startsSubAgentOnceWritten = false
      try subAgentRecord("event_msg", ["type": "item_completed", "item": ["type": "SubAgentActivity", "id": "c", "kind": "started", "agent_thread_id": "t"]])
    }
    let text = String(decoding: bytes, as: UTF8.self)
    if bytes == Data([0x0D]) {
      try submit()
    } else if text.hasPrefix("\u{1B}[200~"), text.hasSuffix("\u{1B}[201~") {
      let pasted = String(text.dropFirst(6).dropLast(6))
      composer += pasted
      output(MonitorInjectionPane.drawn(ofPaste: bytes))
    }
    advance(0.01)
  }

  func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool {
    if let typed = signals.machine.lastUserInputAt, typed >= decidedAt { return false }
    try await write(bytes)
    return true
  }

  func noteBytesWentIn() async { signals = signals.notingBytesWentIn() }

  func noteAutomationWrite(at time: Date) async {
    signals = signals.notingAutomationWrite(at: time)
  }

  func openBreaker(at time: Date, reason: String) async {
    breakerReasons.append(reason)
    signals = signals.openingBreaker(at: time, reason: reason)
  }

  func watchRecord(_ id: UUID, markers: [String], since: Date) async {
    signals = signals.watchingRecord(id, markers: markers, since: since)
  }

  func endWatch(_ id: UUID) async {
    signals = signals.endingWatch(id)
  }

  // MARK: Test controls

  func set(_ change: @Sendable (isolated FakeCodexPane) -> Void) {
    change(self)
  }

  /// The rollout as written so far.
  func rollout() throws -> String {
    String(decoding: try Data(contentsOf: URL(fileURLWithPath: rolloutPath)), as: UTF8.self)
  }

  nonisolated func runner() -> PaneInjectionRunner {
    PaneInjectionRunner { [self] seconds in await self.advance(seconds) }
  }

  deinit {
    folder.remove()
  }
}

extension AgentPaneSignals {
  /// The monitor's scan of the followed rollout's earlier records has ended, and found no sub-agent (`CodexThreadFiles`). A pane with
  /// no monitor never gets it, and until then a Codex write holds (M3).
  func withHistoryScanned() -> AgentPaneSignals {
    withCodexThread(codexThread.withHistory(ofFollow: codexThread.follow, hasSubAgent: false))
  }
}
