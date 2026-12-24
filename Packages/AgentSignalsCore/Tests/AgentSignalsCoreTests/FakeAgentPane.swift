import Foundation
import SessionAllocation
@testable import AgentSignalsCore

/// A fake Claude 2.1.293 pane for the injector and pane-signal tests: no real CLI, no model call. It
/// writes its hook lines into a real `signals.jsonl` (built with the helper's own projection, so the
/// format is the one the app reads), keeps a real transcript file, and plays the PTY: it turns
/// bracketed paste on, echoes a pasted line, collapses a multi-line paste into `[Pasted text #1 …]`,
/// and on a CR records the prompt (`UserPromptSubmit` with every marker of what was pasted). Time is a
/// fake clock that only the runner's sleeps move.
actor FakeAgentPane: InjectionPane {
  static let launchedAt = Clock.at(0)

  nonisolated let folder: TempFolder
  let spoolPath: String
  let transcriptPath: String
  private(set) var now: Date
  private(set) var signals: AgentPaneSignals
  /// Every byte the injector wrote, write by write.
  private(set) var writes: [Data] = []
  private(set) var breakerReasons: [String] = []
  /// What the pane's prompt holds now.
  private var prompt = ""
  private var pasteCount = 0
  private var promptCount = 0
  private var scheduledHooks: [(at: Date, event: String, fields: [String: String])] = []

  // What the fake CLI does; a test changes these.
  var echoesPastes = true
  var recordsPrompts = true
  var gate: WriteGate = .allowed
  var isRotationHold = false
  var isInputLocked = false
  var arbiter: ArbiterGrant = .granted
  /// Runs after each write the injector makes (the CLI's reaction), with the write's index.
  var afterWrite: (@Sendable (FakeAgentPane, Int) async -> Void)?

  init(generation: UInt64 = 1, launchVersion: String? = "2.1.293") throws {
    folder = try TempFolder()
    spoolPath = folder.path("signals.jsonl")
    transcriptPath = folder.path("transcript.jsonl")
    try folder.write("signals.jsonl", "")
    now = Self.launchedAt
    signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: generation, subscription: testAccount, spoolPath: spoolPath,
        launchedAt: Self.launchedAt, launchVersion: launchVersion, expectsStatusLine: true))
  }

  // MARK: The fake CLI

  /// Claude starts: paste mode on, its prompt drawn, `SessionStart(startup)`.
  func start() throws {
    output("\u{1B}[?2004h❯ ")
    try hook("SessionStart", ["source": "startup"])
  }

  /// One whole owner turn: a prompt typed and sent, a tool, the reply; the prompt redrawn after.
  func ownerTurn(_ text: String = "fix the bug") throws {
    try type(text)
    try enter()
    advance(0.5)
    try hook("PreToolUse", ["tool_name": "Bash"])
    advance(2)
    try hook("Stop", ["prompt_id": "p\(promptCount)", "last_assistant_message": "Done.", "background_tasks": []])
    try turnDuration()
    output("\r\n❯ ")
  }

  /// The transcript's `turn_duration`, as Claude writes it after a turn's final `Stop` (V1l R1: that confirms the
  /// turn ended).
  func turnDuration() throws {
    if !FileManager.default.fileExists(atPath: transcriptPath) { try folder.write("transcript.jsonl", "") }
    try folder.append("transcript.jsonl", turnDurationLine(at: now))
  }

  /// The owner types `text` (each key through the tap, echoed).
  func type(_ text: String) throws {
    for character in text {
      signals = signals.recordingUserInput(isSubmitKey: false, at: now)
      prompt.append(character)
      output(String(character))
      advance(0.05)
    }
  }

  /// The owner presses Return: the tap records it (after draining the spool, as the App does), then
  /// the CLI submits the prompt.
  func enter() throws {
    signals = signals.drainingSpool(now: now).signals
    signals = signals.recordingUserInput(isSubmitKey: true, at: now)
    try submit()
  }

  func hook(_ event: String, _ fields: [String: Any] = [:]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = transcriptPath
    let data = try JSONSerialization.data(withJSONObject: stdin)
    let line = ClaudeHookProjection.line(stdin: data, event: event, agent: testAgent, generation: signals.configuration.generation, at: now)
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  func output(_ text: String) {
    signals = signals.feedingOutput(Data(text.utf8), at: now)
  }

  /// Moves the clock; a hook scheduled inside the step fires at its own time.
  func advance(_ seconds: TimeInterval) {
    let target = now.addingTimeInterval(seconds)
    while let next = scheduledHooks.indices.min(by: { scheduledHooks[$0].at < scheduledHooks[$1].at }),
      scheduledHooks[next].at <= target
    {
      let due = scheduledHooks.remove(at: next)
      now = max(now, due.at)
      try? hook(due.event, due.fields)
    }
    now = target
  }

  /// A hook line the CLI writes `seconds` from now, while the runner sleeps.
  func schedule(_ event: String, in seconds: TimeInterval, _ fields: [String: String] = [:]) {
    scheduledHooks.append((now.addingTimeInterval(seconds), event, fields))
  }

  private func submit() throws {
    guard !prompt.isEmpty, recordsPrompts else { return }
    promptCount += 1
    advance(0.02)
    try hook("UserPromptSubmit", ["prompt_id": "p\(promptCount)", "prompt": prompt])
    try record(prompt, promptID: "p\(promptCount)")
    prompt = ""
    output("\r\n⏺ working")
  }

  /// The prompt's transcript user record, as Claude writes a typed or pasted prompt's (C0's 2.1.293 shape):
  /// it says a person started the turn, so a held Enter goes to the prompt (V1j delta 1).
  private func record(_ text: String, promptID: String) throws {
    let record: [String: Any] = [
      "type": "user", "isSidechain": false, "promptId": promptID, "promptSource": "typed", "origin": ["kind": "human"],
      "turnOrigin": "human", "version": "2.1.293",
      "timestamp": now.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)),
      "message": ["role": "user", "content": text],
    ]
    let line = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self) + "\n"
    if !FileManager.default.fileExists(atPath: transcriptPath) { try folder.write("transcript.jsonl", "") }
    try folder.append("transcript.jsonl", line)
  }

  // MARK: InjectionPane

  func drain() async -> InjectionPaneState {
    signals = signals.draining(now: now).signals
    let context = VerdictContext(
      writeGate: gate, terminal: signals.terminal, isRotationHold: isRotationHold, isInputLocked: isInputLocked,
      arbiter: arbiter)
    let undrained = undrainedFromWrite.map { writes.count >= $0 } == true ? "The signal file was being rolled." : nil
    return InjectionPaneState(now: now, signals: signals, context: context, undrained: undrained)
  }

  func write(_ bytes: Data) async throws {
    writes.append(bytes)
    let text = String(decoding: bytes, as: UTF8.self)
    if bytes == Data([0x0D]) {
      try submit()
    } else if text.hasPrefix("\u{1B}[200~"), text.hasSuffix("\u{1B}[201~") {
      let pasted = String(text.dropFirst(6).dropLast(6))
      prompt += pasted
      if echoesPastes {
        pasteCount += 1
        output(pasted.contains("\n") ? "[Pasted text #\(pasteCount) +\(pasted.split(separator: "\n").count) lines]" : pasted)
      }
    }
    advance(0.01)
    if let afterWrite { await afterWrite(self, writes.count - 1) }
  }

  /// The decision times the runner passed with each CR.
  private(set) var enterDecisions: [Date] = []
  /// From this write on, every drain reports a source it could not read (a spool roll stuck).
  var undrainedFromWrite: Int?
  /// Runs right before the CR is written (the owner typing in the last instant).
  var beforeEnterWrite: (@Sendable (FakeAgentPane) async -> Void)?

  func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool {
    enterDecisions.append(decidedAt)
    if let beforeEnterWrite { await beforeEnterWrite(self) }
    if let typed = signals.machine.lastUserInputAt, typed >= decidedAt { return false }
    try await write(bytes)
    return true
  }

  /// How many writes ended with bytes in (`noteBytesWentIn`).
  private(set) var bytesWentIn = 0
  func noteBytesWentIn() async { bytesWentIn += 1 }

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

  func set(_ change: @Sendable (isolated FakeAgentPane) -> Void) {
    change(self)
  }

  func setAfterWrite(_ react: (@Sendable (FakeAgentPane, Int) async -> Void)?) {
    afterWrite = react
  }

  nonisolated func runner() -> PaneInjectionRunner {
    PaneInjectionRunner { [self] seconds in await self.advance(seconds) }
  }

  deinit {
    folder.remove()
  }
}

extension TempFolder: @unchecked Sendable {}

/// A write-ahead record kept in memory: what was recorded, and how many bytes were out when.
actor RecordingWriteAhead: AutomationWriteAhead {
  private(set) var entries: [String] = []
  private let pane: FakeAgentPane
  var failsTyping = false
  /// Runs while "typing" is being recorded (e.g. a signal that lands meanwhile).
  var duringTyping: (@Sendable (FakeAgentPane) async throws -> Void)?

  init(pane: FakeAgentPane) {
    self.pane = pane
  }

  func typing(_ write: AutomationWrite) async throws {
    entries.append("typing after \(await pane.writes.count) writes")
    if let duringTyping { try await duringTyping(pane) }
    if failsTyping { throw CocoaError(.fileWriteNoPermission) }
  }

  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {
    entries.append("finished after \(await pane.writes.count) writes")
  }

  func set(failsTyping: Bool = false, duringTyping: (@Sendable (FakeAgentPane) async throws -> Void)? = nil) {
    self.failsTyping = failsTyping
    self.duringTyping = duringTyping
  }
}

/// A message write as F2 composes it (§16): the sanitized body, framed with its nonce, after the preface.
///
/// `legacy`: in the words an older build typed ("CommandOS message", "CommandOS body"), for a test that replays a capture of them.
func messageWrite(kind: WriteKind = .message, id: String = "1a2b3c4d5e6f7a8b", nonce: String = "0000beef0000beef", legacy: Bool = false) throws
  -> AutomationWrite
{
  let sanitized = try PromptSanitizer.sanitizeBody("please review\nthe diff").get()
  let body = try (legacy ? LegacyWords.framing(sanitized, nonce: nonce) : PromptBody.framing(sanitized, nonce: nonce)).get()
  let line = try (legacy ? LegacyWords.preface(id: id, sender: "claude·personal·opus 2") : PromptLine.messagePreface(id: id, sender: "claude·personal·opus 2")).get()
  return AutomationWrite(kind: kind, injection: try PromptInjection.make(line: line, body: body).get())
}

/// A one-line write (the handoff request, "Continue").
func lineWrite(kind: WriteKind = .handoffRequest, marker: String = "c0ffee00c0ffee00") throws -> AutomationWrite {
  let line = try PromptLine.request("Corc handoff \(marker): write the handoff now.", marker: marker).get()
  return AutomationWrite(kind: kind, injection: PromptInjection(line: line))
}
