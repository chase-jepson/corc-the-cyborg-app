import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// V1j delta 1 and 3 (Claude Code 2.1.296, `docs/evidence/v1j-claude-self-started-2026-10-09.md`): a turn
/// Claude starts itself — a cron fire (`CronCreate`, `/loop`), a quota auto-resume — fires a plain
/// `UserPromptSubmit` that looks typed. Only its transcript user record, with the same prompt id, about
/// 0.1 s later, says who started it: `turnOrigin` "human" is a person; anything else is Claude. A cron
/// fire's record is `isMeta`, `promptSource` "system", with no `origin`. The fixtures are V1j's own
/// (`Fixtures/claude/v1j-*-2.1.296.jsonl`): the evidence keeps a user record's text as `content`, where
/// Claude writes `message.content`, and tags each row with its run.
final class ClaudeSelfStartedTurnTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: The fixtures

  /// The V1j transcript records of `run` as Claude writes them. Tool results (the evidence keeps only
  /// their head) are left out.
  private static func records(run: String) throws -> [[String: Any]] {
    try Fixture.lines("claude/v1j-transcript-records-2.1.296.jsonl").compactMap { line in
      guard var record = try JSONSerialization.jsonObject(with: line) as? [String: Any], record["run"] as? String == run,
        record["tool_result_head"] == nil
      else { return nil }
      record["run"] = nil
      if record["type"] as? String == "user", let content = record.removeValue(forKey: "content") {
        record["message"] = ["role": "user", "content": content]
      }
      return record
    }
  }

  private static func line(_ record: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self) + "\n"
  }

  private static func userRecord(run: String, promptID: String) throws -> [String: Any] {
    try XCTUnwrap(records(run: run).first { $0["type"] as? String == "user" && $0["promptId"] as? String == promptID })
  }

  private static func parse(_ record: [String: Any]) throws -> ClaudeTranscriptRecord {
    ClaudeTranscriptParser.parse(line: Data(try line(record).utf8))
  }

  /// The prompt id of one hook-timeline row of `run`, by event and time.
  private static func hookPromptID(run: String, event: String, at t: Double) throws -> String {
    let rows = try Fixture.lines("claude/v1j-hook-timeline-2.1.296.jsonl").compactMap {
      try JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    let row = rows.first { $0["run"] as? String == run && $0["event"] as? String == event && $0["t"] as? Double == t }
    return try XCTUnwrap(row?["prompt_id"] as? String)
  }

  // MARK: The parser

  /// ⟲ Every V1j user record, as the parser reads it: the typed control prompts are a person's; a cron
  /// fire's `isMeta` record with `turnOrigin` "scheduled" is a prompt Claude started — its signal says so,
  /// with its prompt id — where it used to be dropped as meta. The `isMeta` records with no `turnOrigin` (the
  /// local-command caveat, the `/loop` skill's companion text) stay meta, and the `/loop` command record names
  /// the prompt a person typed (lane-cl3c): no prompt itself. `/exit`'s record names no one: Claude's own.
  func testTheParserReadsWhoStartedEachV1jPrompt() throws {
    var cron = 0
    var typed = 0
    var commands = 0
    for run in ["iso1", "iso2fast", "live"] {
      for record in try Self.records(run: run) where record["type"] as? String == "user" {
        let parsed = try Self.parse(record)
        let id = record["promptId"] as? String
        let signal = parsed.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0))?.kind
        switch (record["turnOrigin"] as? String, record["isMeta"] as? Bool ?? false) {
        case ("scheduled", true):
          cron += 1
          guard case .userPrompt(let prompt) = parsed else { return XCTFail("\(run) \(record)") }
          XCTAssertEqual(prompt.promptID, id)
          XCTAssertFalse(prompt.isPersonTyped, "\(run)")
          XCTAssertEqual(signal, .automaticPromptRecorded(promptID: id), "\(run)")
        case ("human", false) where record["promptSource"] as? String == "typed":
          typed += 1
          guard case .userPrompt(let prompt) = parsed else { return XCTFail("\(run) \(record)") }
          XCTAssertTrue(prompt.isPersonTyped, "\(run)")
          XCTAssertEqual(signal, .promptRecorded(markers: []), "\(run)")
        case (nil, true):
          XCTAssertEqual(parsed, .other(type: "user/meta"), "\(run) \(record)")
        case ("human", false):
          // The typed `/loop` command's own record: it names its prompt, and is no prompt itself (lane-cl3c).
          XCTAssertEqual(parsed, .personCommand(promptID: id), "\(run) \(record)")
          commands += 1
        default:
          XCTAssertEqual(parsed, .other(type: "user/claude-own"), "\(run) \(record)")
        }
      }
    }
    XCTAssertEqual(cron, 5, "the 5 fires that ran (4 isolated, 1 live)")
    XCTAssertEqual(typed, 3)
    XCTAssertEqual(commands, 1, "the live `/loop 1m` command")
  }

  /// ⟲ V1j delta 1: a record that says who started its turn must say a person did to be one, whatever its
  /// `origin` and `promptSource` say.
  func testAPersonsPromptNeedsAHumanTurnOrigin() throws {
    var record = try Self.userRecord(run: "live", promptID: "00000000-0000-4000-8000-000000003003")
    for (turnOrigin, isPerson) in [("human", true), ("peer", false), ("scheduled", false), ("sdk", false)] {
      record["turnOrigin"] = turnOrigin
      guard case .userPrompt(let prompt) = try Self.parse(record) else { return XCTFail(turnOrigin) }
      XCTAssertEqual(prompt.isPersonTyped, isPerson, turnOrigin)
    }
    record["turnOrigin"] = nil
    guard case .userPrompt(let older) = try Self.parse(record) else { return XCTFail("no turnOrigin") }
    XCTAssertTrue(older.isPersonTyped, "a record with no turnOrigin goes by its origin and promptSource")
  }

  // MARK: A pane (the live run)

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    return folder
  }

  /// The live run's start: its first typed prompt's record (made 32 ms before its hook started at 4.046 s).
  private static let liveStart = SignalTime.isoDate("2026-10-09T21:03:14.685Z")!

  private static func live(_ seconds: TimeInterval) -> Date { liveStart.addingTimeInterval(seconds) }

  private func hook(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = folder.path("transcript.jsonl")
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
      at: Self.live(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
    // Claude writes `turn_duration` after a turn's final `Stop`: the word that the turn ended (V1l R1).
    if event == "Stop" { try folder.append("transcript.jsonl", turnDurationLine(at: Self.live(seconds))) }
  }

  private func pane(_ folder: TempFolder) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Self.liveStart, launchVersion: "2.1.296", expectsStatusLine: false))
  }

  private static let cronID = "00000000-0000-4000-8000-000000003010"
  private static let cronText = "v1j cron fired. Reply with exactly: cron-ok"

  /// The live run up to its cron fire: the owner's first turn (typed, its Enter 30 ms before its hook),
  /// ended; then, idle, the owner types `/cost` and presses Enter — a local command, no prompt — `costBefore`
  /// seconds before the cron fires (1.0 s by default).
  private func liveUntilTheCronFires(_ folder: TempFolder, costBefore: TimeInterval = 1.0) throws -> AgentPaneSignals {
    let typedID = try Self.hookPromptID(run: "live", event: "UserPromptSubmit", at: 4.046)
    try hook(folder, "SessionStart", at: 0.958, ["source": "startup"])
    var signals = pane(folder).draining(now: Self.live(1)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Self.live(3.5))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Self.live(4.016))
    try hook(folder, "UserPromptSubmit", at: 4.046, ["prompt_id": typedID, "prompt": "v1j probe."])
    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: typedID)))
    try hook(folder, "Stop", at: 17.48, ["prompt_id": typedID, "last_assistant_message": "armed"])
    signals = signals.draining(now: Self.live(18)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Self.live(69.927 - costBefore - 0.427))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Self.live(69.927 - costBefore))
    return signals
  }

  private func ownerProven(_ events: [PaneSignalEvent]) -> [String?] {
    events.compactMap { event in
      guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
      return prompt.promptID
    }
  }

  /// ⟲ V1j delta 1: the cron fire's `UserPromptSubmit` (the live 3010, 69.927 s) comes 1.0 s after the
  /// owner's `/cost` Enter, which no prompt took. It does not take that Enter: none is in its own short
  /// window, so the match waits for its transcript record — written 0.08 s later — which says Claude started
  /// it (`turnOrigin` "scheduled"). The Enter goes back untaken (it sent nothing anyone saw: it holds as
  /// unseen until the next prompt), the fire is never the owner's prompt, and its turn is Claude's own work
  /// while it runs.
  func testACronFireNeverTakesTheOwnersEnter() throws {
    let folder = try folder()
    var signals = try liveUntilTheCronFires(folder)
    XCTAssertEqual(try Self.hookPromptID(run: "live", event: "UserPromptSubmit", at: 69.927), Self.cronID)
    try hook(folder, "UserPromptSubmit", at: 69.927, ["prompt_id": Self.cronID, "prompt": Self.cronText])
    let fired = signals.draining(now: Self.live(69.95))
    signals = fired.signals
    XCTAssertEqual(ownerProven(fired.events), [], "no proof before the record says who")
    XCTAssertEqual(signals.machine.state, .working)

    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: Self.cronID)))
    let recorded = signals.draining(now: Self.live(70.05))
    signals = recorded.signals
    XCTAssertEqual(ownerProven(fired.events + recorded.events), [], "the fire is no prompt of the owner's")
    let automatic = recorded.events.compactMap { event -> AgentSignal.Kind? in
      guard case .signal(let signal) = event, case .automaticPromptRecorded = signal.kind else { return nil }
      return signal.kind
    }
    XCTAssertEqual(automatic, [.automaticPromptRecorded(promptID: Self.cronID)])
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(70.1)), .backgroundTaskTurnRunning)

    try hook(folder, "Stop", at: 72.136, ["prompt_id": Self.cronID, "last_assistant_message": "cron-ok"])
    signals = signals.draining(now: Self.live(72.2)).signals
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(72.2)), .settled)
    XCTAssertEqual(signals.machine.unsentInput(now: Self.live(75)), .unseenEnter, "the /cost Enter sent nothing seen")
  }

  /// ⟲ review-cl3b SHOULD-1: the same fire 0.3 s after the owner's `/cost` Enter — inside the half second that
  /// used to count as a typed prompt's own (its hook runs 25–36 ms after its Enter). It holds that Enter too: no
  /// owner proof at the line, and the record gives the Enter back. The fire is never the owner's prompt — no limit
  /// wait ends at its start, no loop guard starts over — and its turn is Claude's own work while it runs.
  func testACronFireRightAfterAnOwnersEnterNeverTakesIt() throws {
    let folder = try folder()
    var signals = try liveUntilTheCronFires(folder, costBefore: 0.3)
    try hook(folder, "UserPromptSubmit", at: 69.927, ["prompt_id": Self.cronID, "prompt": Self.cronText])
    let fired = signals.draining(now: Self.live(69.95))
    signals = fired.signals
    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: Self.cronID)))
    let recorded = signals.draining(now: Self.live(70.05))
    signals = recorded.signals
    XCTAssertEqual(ownerProven(fired.events + recorded.events), [], "the fire is no prompt of the owner's")
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(70.1)), .backgroundTaskTurnRunning)
    let waited = signals.draining(now: Self.live(71.5))
    signals = waited.signals
    XCTAssertEqual(ownerProven(waited.events), [], "nothing lapses into the owner's")
    try hook(folder, "Stop", at: 72.136, ["prompt_id": Self.cronID, "last_assistant_message": "cron-ok"])
    signals = signals.draining(now: Self.live(72.2)).signals
    XCTAssertEqual(signals.machine.unsentInput(now: Self.live(75)), .unseenEnter, "the /cost Enter sent nothing seen")
  }

  /// ⟲ The owner's Enter typed while their own turn ran sent nothing (an empty box, an accepted completion: no
  /// `UserPromptSubmit` came). A cron that came due meanwhile fires 40 ms after that turn's `Stop` — Claude's first
  /// idle moment — while that Enter is still fresh (`DraftTracker` keeps a mid-turn Enter until 2 s after the turn
  /// end). The fire holds it as it holds an idle one: its record gives it back, and the fire is never the owner's.
  func testACronFireRightAfterATurnNeverTakesAnEnterLeftFromIt() throws {
    let folder = try folder()
    let typedID = try Self.hookPromptID(run: "live", event: "UserPromptSubmit", at: 4.046)
    try hook(folder, "SessionStart", at: 0.958, ["source": "startup"])
    var signals = pane(folder).draining(now: Self.live(1)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Self.live(3.5))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Self.live(4.016))
    try hook(folder, "UserPromptSubmit", at: 4.046, ["prompt_id": typedID, "prompt": "v1j probe."])
    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: typedID)))
    signals = signals.draining(now: Self.live(4.2)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Self.live(10))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Self.live(10.2))
    try hook(folder, "Stop", at: 17.48, ["prompt_id": typedID, "last_assistant_message": "armed"])
    try hook(folder, "UserPromptSubmit", at: 17.52, ["prompt_id": Self.cronID, "prompt": Self.cronText])
    let fired = signals.draining(now: Self.live(17.55))
    signals = fired.signals
    var cron = try Self.userRecord(run: "live", promptID: Self.cronID)
    cron["timestamp"] = Self.stamp(17.54)
    try folder.append("transcript.jsonl", try Self.line(cron))
    let recorded = signals.draining(now: Self.live(17.65))
    signals = recorded.signals
    XCTAssertEqual(ownerProven(fired.events + recorded.events), [], "the fire is no prompt of the owner's")
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(17.65)), .backgroundTaskTurnRunning)
    try hook(folder, "Stop", at: 20, ["prompt_id": Self.cronID, "last_assistant_message": "cron-ok"])
    signals = signals.draining(now: Self.live(20.1)).signals
    XCTAssertEqual(signals.machine.unsentInput(now: Self.live(25)), .unseenEnter, "the mid-turn Enter sent nothing seen")
  }

  /// A user record Claude writes for the owner's own `!` command (its local-command shape).
  private static func shellRecord(_ text: String, at seconds: TimeInterval) -> [String: Any] {
    ["type": "user", "timestamp": stamp(seconds), "version": "2.1.296", "message": ["role": "user", "content": text]]
  }

  /// ⟲ review-cl3b round 2 LOW-A: the owner runs `!cat` on a big log 1.0 s before the cron fires (its Enter
  /// sends no prompt); its 4.5 MB of output lands in the transcript just before the fire's record. A timer drain
  /// reads 2 chunks of 1 MB (`timerReadsPerFile`), and a busy App's drains came 1 s apart: the record is read
  /// only by the third, 1.4 s after the line. While the reader is behind, the hold does not lapse: the record
  /// still gives the Enter back.
  func testAHoldOutwaitsATranscriptBacklog() throws {
    let folder = try folder()
    var signals = try liveUntilTheCronFires(folder)
    try folder.append("transcript.jsonl", try Self.line(Self.shellRecord("<bash-input>cat big.log</bash-input>", at: 69.0)))
    let output = "<bash-stdout>" + String(repeating: "log line\n", count: 4_500_000 / 9) + "</bash-stdout>"
    try folder.append("transcript.jsonl", try Self.line(Self.shellRecord(output, at: 69.0)))
    try hook(folder, "UserPromptSubmit", at: 69.927, ["prompt_id": Self.cronID, "prompt": Self.cronText])
    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: Self.cronID)))
    var events: [PaneSignalEvent] = []
    for at in [69.95, 71.0, 71.35] {
      let step = signals.draining(now: Self.live(at), maxReads: AgentPaneMonitor.timerReadsPerFile)
      signals = step.signals
      events += step.events
    }
    XCTAssertEqual(ownerProven(events), [], "the fire is no prompt of the owner's")
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(71.4)), .backgroundTaskTurnRunning)
    XCTAssertEqual(signals.machine.unsentInput(now: Self.live(71.4)), .unseenEnter, "the !cat Enter sent nothing seen")
  }

  /// ⟲ LOW-A: a pane's first prompt can come before its transcript exists (V1j C1). While there is no file, the
  /// owner's typed prompt waits past the second for its record — then is proven at it — and with no file at all
  /// it still ends: by `originWaitBehindSeconds` it takes its Enter, as at the plain lapse.
  func testAHoldWaitsForAMissingTranscriptButNotForever() throws {
    let typedID = try Self.hookPromptID(run: "live", event: "UserPromptSubmit", at: 4.046)
    for fileComes in [true, false] {
      let folder = try folder()
      try FileManager.default.removeItem(atPath: folder.path("transcript.jsonl"))
      try hook(folder, "SessionStart", at: 0.958, ["source": "startup"])
      var signals = pane(folder).draining(now: Self.live(1)).signals
      signals = signals.recordingUserInput(isSubmitKey: false, at: Self.live(3.5))
      signals = signals.recordingUserInput(isSubmitKey: true, at: Self.live(4.016))
      try hook(folder, "UserPromptSubmit", at: 4.046, ["prompt_id": typedID, "prompt": "v1j probe."])
      let line = signals.draining(now: Self.live(4.1))
      signals = line.signals
      var events = line.events
      let late = signals.draining(now: Self.live(5.5))
      signals = late.signals
      events += late.events
      XCTAssertEqual(ownerProven(events), [], "\(fileComes): no lapse while the file is missing")
      if fileComes {
        try folder.write("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: typedID)))
        let recorded = signals.draining(now: Self.live(5.7))
        XCTAssertEqual(ownerProven(recorded.events), [typedID, typedID], "proven at its record")
      } else {
        XCTAssertEqual(ownerProven(signals.draining(now: Self.live(9)).events), [], "\(fileComes)")
        XCTAssertEqual(ownerProven(signals.draining(now: Self.live(9.1)).events), [typedID], "it ends by 5 s")
      }
    }
  }

  /// ⟲ The owner types while the cron fire's turn runs: that prompt comes with the fire's turn id (V1j delta
  /// 2) and takes its own Enter at once — proven the owner's — never the older one the fire holds, which goes
  /// back untaken when the record says Claude started the turn. The owner's prompt sent the box: nothing is
  /// left unsent at the turn's end.
  func testAPromptTypedDuringACronTurnTakesItsOwnEnter() throws {
    let folder = try folder()
    var signals = try liveUntilTheCronFires(folder)
    try hook(folder, "UserPromptSubmit", at: 69.927, ["prompt_id": Self.cronID, "prompt": Self.cronText])
    signals = signals.draining(now: Self.live(69.94)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Self.live(69.95))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Self.live(69.96))
    try hook(folder, "UserPromptSubmit", at: 69.985, ["prompt_id": Self.cronID, "prompt": "and also this"])
    let typed = signals.draining(now: Self.live(70))
    signals = typed.signals
    XCTAssertEqual(ownerProven(typed.events), [Self.cronID], "the prompt typed mid-turn took its own Enter")

    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: Self.cronID)))
    try hook(folder, "Stop", at: 72.136, ["prompt_id": Self.cronID, "last_assistant_message": "cron-ok"])
    signals = signals.draining(now: Self.live(72.2)).signals
    XCTAssertNil(signals.machine.unsentInput(now: Self.live(72.2)), "the typed Enter went with its prompt")
  }

  /// ⟲ A typed prompt whose hook ran 0.7 s after its Enter (a slow hook): its Enter is not in its own window,
  /// so its match waits for the record — which says a person typed it. The prompt takes the Enter: its hook
  /// line's prompt event goes out then, proven the owner's, and so does its record's. Nothing stays unsent.
  func testAPersonsRecordGivesTheHeldEnterToItsPrompt() throws {
    let folder = try folder()
    let typedID = try Self.hookPromptID(run: "live", event: "UserPromptSubmit", at: 4.046)
    try hook(folder, "SessionStart", at: 0.958, ["source": "startup"])
    var signals = pane(folder).draining(now: Self.live(1)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Self.live(3))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Self.live(3.346))
    try hook(folder, "UserPromptSubmit", at: 4.046, ["prompt_id": typedID, "prompt": "v1j probe."])
    let line = signals.draining(now: Self.live(4.06))
    signals = line.signals
    XCTAssertEqual(ownerProven(line.events), [])
    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: typedID)))
    let record = signals.draining(now: Self.live(4.15))
    signals = record.signals
    let prompts = record.events.compactMap { event -> PanePrompt? in
      if case .prompt(let prompt) = event { prompt } else { nil }
    }
    XCTAssertEqual(prompts.map(\.source), [.hook, .transcript])
    XCTAssertEqual(prompts.map(\.isOwnerProven), [true, true])
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(4.2)), .turnRunning, "the owner's own turn")
    try hook(folder, "Stop", at: 17.48, ["prompt_id": typedID, "last_assistant_message": "armed"])
    signals = signals.draining(now: Self.live(18)).signals
    XCTAssertNil(signals.machine.unsentInput(now: Self.live(30)))
  }

  /// ⟲ A held match whose record does not come within `originWaitSeconds` (a transcript that is not read)
  /// ends as it would have begun: the prompt takes the Enter, and its prompt event goes out with today's
  /// proof. Until then the Enter holds the pane as a draft.
  func testAHeldEnterWithNoRecordGoesToItsPromptAfterTheWait() throws {
    let folder = try folder()
    var signals = try liveUntilTheCronFires(folder)
    try hook(folder, "UserPromptSubmit", at: 69.927, ["prompt_id": Self.cronID, "prompt": Self.cronText])
    let fired = signals.draining(now: Self.live(70.5))
    signals = fired.signals
    XCTAssertEqual(ownerProven(fired.events), [])
    XCTAssertEqual(signals.machine.unsentInput(now: Self.live(70.5)), .draft)
    let waited = signals.draining(now: Self.live(70.95))
    signals = waited.signals
    XCTAssertEqual(ownerProven(waited.events), [Self.cronID], "as before V1j: the owner's /cost keys and Enter")
    try hook(folder, "Stop", at: 72.136, ["prompt_id": Self.cronID, "last_assistant_message": "cron-ok"])
    signals = signals.draining(now: Self.live(72.2)).signals
    XCTAssertNil(signals.machine.unsentInput(now: Self.live(80)))
  }

  /// ⟲ The fire's record is read before its hook line (a drain of the transcript alone): the turn is Claude's
  /// own from its record, and the line read after it is that turn's own `UserPromptSubmit` — a second report:
  /// no prompt, no Enter taken.
  func testACronRecordReadFirstMakesItsLineNoPrompt() throws {
    let folder = try folder()
    var signals = try liveUntilTheCronFires(folder)
    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: Self.cronID)))
    try hook(folder, "UserPromptSubmit", at: 69.927, ["prompt_id": Self.cronID, "prompt": Self.cronText])
    let record = signals.drainingCLIFile(now: Self.live(70.05))
    signals = record.signals
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(70.05)), .backgroundTaskTurnRunning)
    let line = signals.drainingSpool(now: Self.live(70.06))
    signals = line.signals
    let prompts = (record.events + line.events).filter { if case .prompt = $0 { true } else { false } }
    XCTAssertEqual(prompts, [], "the fire is no prompt")
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(70.1)), .backgroundTaskTurnRunning)
    try hook(folder, "Stop", at: 72.136, ["prompt_id": Self.cronID, "last_assistant_message": "cron-ok"])
    signals = signals.draining(now: Self.live(72.2)).signals
    XCTAssertEqual(signals.machine.unsentInput(now: Self.live(75)), .unseenEnter, "the /cost Enter was never taken")
  }

  /// ⟲ V1j iso2fast: a durable task overdue at launch fires as the pane's first prompt, 43 ms after
  /// `SessionStart`, before any key; logged out, it fails 46 ms later, and its record lands after that. The
  /// record still says Claude started it — A9 hears it — but it reopens nothing: the pane stays where the
  /// failure left it.
  func testACronFireAsThePanesFirstPromptReopensNothing() throws {
    let folder = try folder()
    let fireID = try Self.hookPromptID(run: "iso2fast", event: "UserPromptSubmit", at: 0.301)
    let record = try Self.userRecord(run: "iso2fast", promptID: fireID)
    let start = try XCTUnwrap(SignalTime.isoDate(record["timestamp"] as? String)).addingTimeInterval(-0.279)
    func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    func hook(_ event: String, _ seconds: TimeInterval, _ fields: [String: Any]) throws {
      var stdin = fields
      stdin["hook_event_name"] = event
      stdin["session_id"] = "s1"
      stdin["transcript_path"] = folder.path("transcript.jsonl")
      let line = ClaudeHookProjection.line(
        stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1, at: at(seconds))
      try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
    }
    try hook("SessionStart", 0.258, ["source": "startup"])
    try hook("UserPromptSubmit", 0.301, ["prompt_id": fireID, "prompt": "v1j durable cron fired. Reply with exactly: cron-ok"])
    try hook("StopFailure", 0.347, ["prompt_id": fireID, "error": "authentication_failed"])
    var signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: start, launchVersion: "2.1.296", expectsStatusLine: false)
    ).draining(now: at(0.36)).signals
    let failed = signals.machine.state
    try folder.append("transcript.jsonl", try Self.line(record))
    let late = signals.draining(now: at(0.4))
    signals = late.signals
    let automatic = late.events.compactMap { event -> AgentSignal.Kind? in
      guard case .signal(let signal) = event, case .automaticPromptRecorded = signal.kind else { return nil }
      return signal.kind
    }
    XCTAssertEqual(automatic, [.automaticPromptRecorded(promptID: fireID)])
    XCTAssertEqual(signals.machine.state, failed)
    XCTAssertEqual(signals.machine.turnSettle(now: at(0.4)), .settled)
  }

  /// ⟲ review-cl3b LOW-1: the owner's turn fails on a full context (`StopFailure`, R-C8's "Prompt is too long"),
  /// and a background task that finished while it ran starts Claude's own turn 30 ms later — its
  /// `<task-notification>` (V1h's live prompt) fires at the first idle moment. The failed turn's own transcript
  /// record, stamped before the failure, lands after that line: one drain reads the spool first. That late
  /// failure is the older turn's: its block stands, but the notification's turn runs on as Claude's own work —
  /// never settled while it runs.
  func testALateFailureOfAnOlderTurnLeavesTheNextTurnRunning() throws {
    let folder = try folder()
    let typedID = try Self.hookPromptID(run: "live", event: "UserPromptSubmit", at: 4.046)
    try hook(folder, "SessionStart", at: 0.958, ["source": "startup"])
    try hook(folder, "UserPromptSubmit", at: 4.046, ["prompt_id": typedID, "prompt": "v1j probe."])
    try folder.append("transcript.jsonl", try Self.line(Self.userRecord(run: "live", promptID: typedID)))
    var signals = pane(folder).draining(now: Self.live(5)).signals
    let tooLong = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: try XCTUnwrap(Fixture.lines("claude/prompt-too-long.synthetic.jsonl").last))
        as? [String: Any])
    try hook(folder, "StopFailure", at: 17.48, [
      "prompt_id": typedID, "error": try XCTUnwrap(tooLong["error"]),
      "last_assistant_message": try XCTUnwrap(tooLong["last_assistant_message"]),
    ])
    let notification = try Fixture.lines("claude/v1h-hook-stdin-2.1.295.jsonl").compactMap { line -> String? in
      let row = try JSONSerialization.jsonObject(with: line) as? [String: Any]
      let prompt = (row?["stdin"] as? [String: Any])?["prompt"] as? String
      return prompt.flatMap { $0.hasPrefix("<task-notification>") ? $0 : nil }
    }.first
    try hook(folder, "UserPromptSubmit", at: 17.51, ["prompt_id": "p-tn", "prompt": try XCTUnwrap(notification)])
    var failure = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: try Fixture.lines("claude/prompt-too-long.synthetic.jsonl")[4]) as? [String: Any])
    failure["timestamp"] = Self.stamp(17.45)
    try folder.append("transcript.jsonl", try Self.line(failure))
    signals = signals.draining(now: Self.live(17.7)).signals
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(17.7)), .backgroundTaskTurnRunning)
    guard case .contextExhausted = signals.machine.state else {
      return XCTFail("the failed turn's block stands: \(signals.machine.state)")
    }
    XCTAssertFalse(signals.machine.injectionVerdict(for: .message, now: Self.live(17.7), context: openContext()).holds.isEmpty)
    try hook(folder, "PreToolUse", at: 18, ["tool_name": "Bash"])
    signals = signals.draining(now: Self.live(18.1)).signals
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(18.1)), .backgroundTaskTurnRunning, "its work goes on")
    try hook(folder, "Stop", at: 20, ["prompt_id": "p-tn", "last_assistant_message": "noted"])
    signals = signals.draining(now: Self.live(20.1)).signals
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(20.1)), .settled)
  }

  /// ⟲ The same at the machine, in the hooks' order (review-cl3b's sequence): the owner's turn fails at 7 s, the
  /// fire's line starts its turn at 8 s and its record makes it Claude's own; then the failed turn's transcript
  /// record, stamped 6.9 s, is read. Both the phase and the Claude-started mark stay: the fire's tool at 9 s is
  /// still Claude's own work.
  func testALateFailureKeepsThePhaseAndTheMarkAtTheMachine() {
    let tooLong = TurnFailure(error: "invalid_request", kind: .contextExhausted(ContextExhaustion(source: .failedTurn)))
    var machine = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.promptSubmitted(promptID: "p2", markers: []), at: 6),
      signal(.turnFailed(tooLong), at: 7),
      signal(.promptSubmitted(promptID: "c1", markers: []), at: 8),
    ])
    machine = machine.notingTurnStartedOnItsOwn(at: Clock.at(8))
    machine = machine.applying(signal(.turnFailed(tooLong), at: 6.9))
    XCTAssertEqual(machine.turnSettle(now: Clock.at(8.2)), .backgroundTaskTurnRunning)
    machine = machine.applying(signal(.toolStarted(name: "Bash"), at: 9))
    XCTAssertEqual(machine.turnSettle(now: Clock.at(9.1)), .backgroundTaskTurnRunning)
    XCTAssertFalse(machine.injectionVerdict(for: .message, now: Clock.at(9.1), context: openContext()).holds.isEmpty)
  }

  private static func stamp(_ seconds: TimeInterval) -> String {
    live(seconds).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }

  /// The wait covers every record V1j measured: each fire's user record reached the file 76–107 ms after a
  /// quick hook started, and 121–153 ms after the 1.5 s probe hook ended (`fire-timing.jsonl`).
  func testTheRecordWaitCoversEveryMeasuredFire() throws {
    var measured = 0
    for line in try Fixture.lines("claude/v1j-fire-timing-2.1.296.jsonl") {
      let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: line) as? [String: Any])
      guard let inFile = row["user_record_in_file_after_hook_start_ms"] as? Double, let hookRan = row["probe_hook_ran_s"] as? Double
      else { continue }
      measured += 1
      XCTAssertLessThan(inFile / 1000 - hookRan, AgentPaneSignals.originWaitSeconds / 4, "\(row)")
    }
    XCTAssertEqual(measured, 9, "the 9 prompts that ran: 5 cron fires, 4 typed")
  }

  // MARK: Auto-continuation (V1j delta 3)

  /// Claude's quota auto-resume prompt (the 2.1.296 default, V1j C2; binary only, live OWED).
  private static let autoResumeText =
    "Your claude.ai usage limit has reset. Continue the task you were working on when the limit was reached; do not repeat work that is already complete."

  private static func autoResumeRecord(promptID: String, at seconds: TimeInterval, isMeta: Bool) -> [String: Any] {
    var record: [String: Any] = [
      "type": "user", "uuid": "00000000-0000-4000-8000-000000004001", "promptId": promptID, "promptSource": "system",
      "origin": ["kind": "auto-continuation"], "turnOrigin": "auto_continuation", "version": "2.1.296",
      "timestamp": live(seconds).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)),
      "message": ["role": "user", "content": autoResumeText],
    ]
    if isMeta { record["isMeta"] = true }
    return record
  }

  /// ⟲ V1j delta 3: a quota auto-resume's record (`origin.kind` "auto-continuation", `turnOrigin`
  /// "auto_continuation") is a turn Claude started, whether `isMeta` or not.
  func testAnAutoContinuationRecordIsClaudes() throws {
    for isMeta in [false, true] {
      let parsed = try Self.parse(Self.autoResumeRecord(promptID: "p-auto", at: 10, isMeta: isMeta))
      guard case .userPrompt(let prompt) = parsed else { return XCTFail("\(isMeta) \(parsed)") }
      XCTAssertTrue(prompt.isClaudeStarted, "\(isMeta)")
      XCTAssertFalse(prompt.isPersonTyped, "\(isMeta)")
      XCTAssertEqual(
        parsed.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0))?.kind,
        .automaticPromptRecorded(promptID: "p-auto"), "\(isMeta)")
    }
  }

  /// ⟲ V1j delta 3: the auto-resume fires 1.2 s after the owner's `/cost` Enter. Its plain prompt never takes
  /// that Enter: its record says Claude continued on its own, so it is no prompt of the owner's, and its turn
  /// runs as Claude's own work.
  func testAnAutoContinuationNeverTakesTheOwnersEnter() throws {
    let folder = try folder()
    var signals = try liveUntilTheCronFires(folder)
    try hook(folder, "UserPromptSubmit", at: 70.127, ["prompt_id": "p-auto", "prompt": Self.autoResumeText])
    try folder.append("transcript.jsonl", try Self.line(Self.autoResumeRecord(promptID: "p-auto", at: 70.1, isMeta: false)))
    let resumed = signals.draining(now: Self.live(70.25))
    signals = resumed.signals
    XCTAssertEqual(ownerProven(resumed.events), [])
    XCTAssertEqual(signals.machine.turnSettle(now: Self.live(70.25)), .backgroundTaskTurnRunning)
  }
}
