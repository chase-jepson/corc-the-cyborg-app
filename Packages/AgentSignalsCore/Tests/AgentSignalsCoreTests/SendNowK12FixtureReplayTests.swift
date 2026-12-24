import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// review-sendnow F4: V1k's seven K12 runs on Claude 2.1.310, replayed from the committed fixture itself
/// (`docs/evidence/v1k-claude-2-1-310/send-now-k12.json`) through the real `AgentPaneSignals`, as V1k's harness fed it:
/// every step of the run's recorded pane timeline, in its order and at its time — a hook line into the spool, a
/// transcript record where the hooks name it, the owner's sending key from the tap — a drain after each, and one more
/// at the fixture's final time.
///
/// The fixture keeps summaries, not raw lines, so each line is rebuilt from its summary in the shape V1k recorded for
/// 2.1.310 (`hook-stdin-2.1.310.jsonl`, `transcript-records.jsonl`): a hook's prompt id, prompt head, tool, command,
/// reply and background-shell count; a record's type, prompt id, source, origin and head. A notification's head is cut
/// short; it gets its closing tag back. Each record is written at the step of its own kind, in file order; the steps
/// name every attachment alike, so a queued command (the one attachment the summary keeps) takes the last attachment
/// step before the next record's. Lines the summary keeps nothing of (mode, other attachments, API requests, stop-hook
/// summaries) stay steps, drained over, but are not written. The text V1k typed before each key is not in the fixture,
/// so none is typed here: the owner's proof is `SendNowPaneReplayTests`' to show.
///
/// The rebuild is checked against the fixture: read as main 1a031635 read it (a send-now a plain key), the state, turn
/// settle and open turn after every hook and key, and the end, are the fixture's own. Not after every transcript line:
/// the summary keeps no record's own stamp, so each is stamped at its arrival — later than Claude stamped many — and a
/// record so stamped can confirm a waiting `Stop` sooner (the busy send-now runs' notification turn reads ended 0.11 s
/// early). Read as the tap reads it now, the Enter runs match the fixture at every step, and every send-now run ends
/// at the prompt with nothing unsent.
final class SendNowK12FixtureReplayTests: XCTestCase {
  private static let path = "docs/evidence/v1k-claude-2-1-310/send-now-k12.json"
  /// The probe keys the tap reads as the send-now chord (`SendNowKeyTests.testTheK12ProbeKeys` reads the fixture's
  /// keys through the real classifier): Ctrl-Return, and Ctrl-X Ctrl-S in one write. Return is an Enter.
  private static let sendNowKeys: Set<String> = ["\u{1B}[13;5u", "\u{1B}[120;5u\u{1B}[115;5u"]

  private enum Reading {
    /// As main 1a031635 read it when V1k recorded the fixture: a send-now is a plain key.
    case recorded
    /// As the tap reads it now.
    case now
  }

  private struct Replayed {
    /// Per step: its time and label, then the state's case, the turn settle and whether a turn is open.
    var steps: [String] = []
    /// The fixture's `final` keys, and its `final_with_empty_box_look` ones prefixed `look.`.
    var end: [String: String] = [:]
  }

  private static func runs() throws -> [String: [String: Any]] {
    try XCTUnwrap(try CaptureFile.object(path)["runs"] as? [String: [String: Any]])
  }

  // MARK: The checks

  /// ⟲ The rebuild is true to the fixture: read as main read it, each of the seven runs goes hook by hook and ends as
  /// V1k recorded — the Enter runs at the prompt, every send-now run `userDrafting`, holding a message (`userDraft`),
  /// with and without a look at an empty box.
  func testEveryRunReplaysAsTheFixtureRecordedIt() throws {
    let runs = try Self.runs()
    XCTAssertEqual(runs.count, 7)
    for (name, run) in runs.sorted(by: { $0.key < $1.key }) {
      let replayed = try replay(run, reading: .recorded)
      XCTAssertEqual(Self.hooksAndKeys(replayed.steps), Self.hooksAndKeys(Self.recordedSteps(run)), name)
      XCTAssertEqual(replayed.end, Self.recordedEnd(run), name)
    }
  }

  /// ⟲ Read as the tap reads it now, the three Enter runs are still step for step as recorded, and each of the four
  /// send-now runs ends at the prompt, its turn settled, nothing unsent, no message held — with and without a look at
  /// an empty box (MU12: the fix reverted leaves them as recorded).
  func testEverySendNowRunEndsAtThePrompt() throws {
    let sent: [String: String] = [
      "state": "atPrompt", "settle": "settled", "turn_open": "false", "unsent_input": "nil", "message_holds": "[]",
      "look.unsent_input": "nil", "look.message_holds": "[]",
    ]
    for (name, run) in try Self.runs().sorted(by: { $0.key < $1.key }) {
      let replayed = try replay(run, reading: .now)
      let key = try XCTUnwrap((run["probe"] as? [String: Any])?["key"] as? String)
      if Self.sendNowKeys.contains(key) {
        XCTAssertEqual(replayed.end, sent, name)
      } else {
        XCTAssertEqual(key, "\r", name)
        XCTAssertEqual(replayed.steps, Self.recordedSteps(run), name)
        XCTAssertEqual(replayed.end, sent, name)
      }
    }
  }

  // MARK: The fixture's own record

  /// The steps after a hook line or a key.
  private static func hooksAndKeys(_ steps: [String]) -> [String] {
    steps.filter { step in
      let event = step.split(separator: " ", maxSplits: 2)
      return event.count > 1 && (event[1] == "hook" || event[1] == "input")
    }
  }

  private static func recordedSteps(_ run: [String: Any]) -> [String] {
    let steps = (run["pane"] as? [String: Any])?["steps"] as? [[String: Any]] ?? []
    return steps.map { step in
      "\(step["t"] as? Double ?? -1) \(step["event"] as? String ?? ""): \(step["state"] as? String ?? "")"
        + " \(step["settle"] as? String ?? "") open=\(step["turn_open"] as? Bool ?? false)"
    }
  }

  private static func recordedEnd(_ run: [String: Any]) -> [String: String] {
    let pane = run["pane"] as? [String: Any]
    var end: [String: String] = [:]
    for (key, value) in pane?["final"] as? [String: Any] ?? [:] where key != "t" {
      end[key] = (value as? Bool).map { String($0) } ?? "\(value)"
    }
    for (key, value) in pane?["final_with_empty_box_look"] as? [String: Any] ?? [:] { end["look.\(key)"] = "\(value)" }
    return end
  }

  // MARK: The replay

  private func replay(_ run: [String: Any], reading: Reading) throws -> Replayed {
    let folder = try TempFolder()
    defer { folder.remove() }
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    // V1k's harness ran its pane as 2.1.308's launch; the version gate is gone, and nothing here reads it.
    var signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.308", expectsStatusLine: false))
    var hooks = run["hooks"] as? [[String: Any]] ?? []
    let key = (run["probe"] as? [String: Any])?["key"] as? String ?? ""
    let pane = try XCTUnwrap(run["pane"] as? [String: Any])
    let steps = pane["steps"] as? [[String: Any]] ?? []
    let records = Self.recordsByStep(run["records"] as? [[String: Any]] ?? [], steps: steps)
    var replayed = Replayed()
    var assistants = 0
    for (index, step) in steps.enumerated() {
      let t = try XCTUnwrap(step["t"] as? Double)
      let event = try XCTUnwrap(step["event"] as? String)
      let words = event.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
      switch words[0] {
      case "hook":
        let index = try XCTUnwrap(hooks.firstIndex { $0["event"] as? String == words[1] }, "no \(event) left")
        try folder.append("signals.jsonl", try hookLine(hooks.remove(at: index), folder: folder, at: t))
      case "tx":
        guard let record = records[index] else { break }
        if let line = try Self.recordLine(record, at: t, assistant: &assistants) { try folder.append("transcript.jsonl", line) }
      case "input":
        let isSendNow = Self.sendNowKeys.contains(key)
        signals = signals.recordingUserInput(
          isSubmitKey: key == "\r", isSendNow: isSendNow && reading == .now, at: Clock.at(t))
      default:
        XCTFail("an unknown step: \(event)")
      }
      signals = signals.draining(now: Clock.at(t + 0.001)).signals
      let machine = signals.machine
      let state = String(String(describing: machine.state).prefix { $0 != "(" })
      replayed.steps.append("\(t) \(event): \(state) \(machine.turnSettle(now: Clock.at(t + 0.001))) open=\(machine.isTurnOpen)")
    }
    let end = try XCTUnwrap((pane["final"] as? [String: Any])?["t"] as? Double)
    signals = signals.draining(now: Clock.at(end)).signals
    replayed.end = Self.end(signals.machine, at: end)
    return replayed
  }

  /// The end as V1k's harness read it: a message write's holds with the terminal quiet in paste mode, then the same with
  /// a look that found Claude's input box empty just before.
  private static func end(_ machine: AgentInputStateMachine, at seconds: TimeInterval) -> [String: String] {
    let now = Clock.at(seconds)
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004h❯ ".utf8), at: Clock.at(seconds - 1))
    let look = ClaudeBoxLook(box: .empty, at: Clock.at(seconds - 0.05))
    let plain = machine.injectionVerdict(for: .message, now: now, context: VerdictContext(writeGate: .allowed, terminal: terminal))
    let seen = machine.injectionVerdict(
      for: .message, now: now, context: VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: look))
    return [
      "state": String(String(describing: machine.state).prefix { $0 != "(" }),
      "settle": "\(machine.turnSettle(now: now))", "turn_open": String(machine.isTurnOpen),
      "unsent_input": String(describing: machine.unsentInput(now: now)), "message_holds": String(describing: plain.holds),
      "look.unsent_input": String(describing: machine.unsentInput(now: now, seen: look)),
      "look.message_holds": String(describing: seen.holds),
    ]
  }

  // MARK: Rebuilding the lines

  private static func label(_ record: [String: Any]) -> String {
    "\(record["type"] as? String ?? "")/\(record["sub"] as? String ?? "")"
  }

  private static func stepLabel(_ step: [String: Any]) -> String? {
    guard let event = step["event"] as? String, event.hasPrefix("tx ") else { return nil }
    return String(event.dropFirst(3))
  }

  /// Which step each record arrived at: the next step of its own label after the record before it, in file order; a
  /// queued command at the last attachment steps before the next record's. Records past the replay's last step are
  /// left out (V1k's runs drained none of them).
  private static func recordsByStep(_ records: [[String: Any]], steps: [[String: Any]]) -> [Int: [String: Any]] {
    var found: [Int: [String: Any]] = [:]
    var from = 0
    var attachments: [[String: Any]] = []
    let place = { (upTo: Int, found: inout [Int: [String: Any]]) in
      let slots = (from..<upTo).filter { stepLabel(steps[$0]) == "attachment/" }
      XCTAssertGreaterThanOrEqual(slots.count, attachments.count, "no attachment step for a queued command")
      for (slot, record) in zip(slots.suffix(attachments.count), attachments) { found[slot] = record }
      attachments = []
    }
    for record in records {
      if label(record).hasPrefix("attachment/") {
        attachments.append(record)
        continue
      }
      guard let at = (from..<steps.count).first(where: { stepLabel(steps[$0]) == label(record) }) else { break }
      place(at, &found)
      found[at] = record
      from = at + 1
    }
    if !attachments.isEmpty, (from..<steps.count).contains(where: { stepLabel(steps[$0]) == "attachment/" }) {
      place(steps.count, &found)
    }
    return found
  }

  /// A head as the line held it: a notification's cut-off head gets its closing tag back.
  private static func text(_ head: Any?) -> String {
    let head = head as? String ?? ""
    let isCutNotification =
      head.hasPrefix(ClaudeHookProjection.taskNotificationStart) && !head.contains(ClaudeHookProjection.taskNotificationEnd)
    return isCutNotification ? head + "\n" + ClaudeHookProjection.taskNotificationEnd : head
  }

  private func hookLine(_ hook: [String: Any], folder: TempFolder, at t: TimeInterval) throws -> String {
    let event = try XCTUnwrap(hook["event"] as? String)
    var stdin: [String: Any] = [
      "hook_event_name": event, "session_id": "s1", "transcript_path": folder.path("transcript.jsonl"), "cwd": "/private/tmp/k12",
    ]
    if let id = hook["prompt"] as? String { stdin["prompt_id"] = id }
    switch event {
    case "SessionStart":
      stdin["source"] = "startup"
    case "UserPromptSubmit":
      stdin["prompt"] = Self.text(hook["prompt_head"])
      stdin["permission_mode"] = "auto"
    case "PreToolUse", "PostToolUse":
      let tool = hook["tool"] as? String ?? ""
      let command = hook["command"] as? String
      stdin["tool_name"] = tool
      stdin["tool_use_id"] = "\(tool) \(command ?? "")"
      stdin["tool_input"] = command.map { ["command": $0] } ?? [:]
      stdin["permission_mode"] = "auto"
    case "Stop":
      let shells = hook["background_tasks"] as? Int ?? 0
      stdin["last_assistant_message"] = hook["reply"] as? String ?? ""
      stdin["background_tasks"] = (0..<shells).map { ["id": "task\($0)", "type": "shell", "status": "running", "description": "sleep"] }
      stdin["session_crons"] = [Any]()
      stdin["stop_hook_active"] = false
      stdin["permission_mode"] = "auto"
    default:
      XCTFail("no rebuild for a \(event) hook")
    }
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1, at: Clock.at(t))
    return String(decoding: line, as: UTF8.self)
  }

  /// A transcript line rebuilt from its summary, with its newline; nil for a user record that is neither a prompt nor a
  /// tool result.
  private static func recordLine(_ record: [String: Any], at t: TimeInterval, assistant: inout Int) throws -> String? {
    var line: [String: Any] = ["isSidechain": false, "timestamp": transcriptStamp(Clock.at(t))]
    let head = record["head"] as? String ?? ""
    switch label(record) {
    case "user/" where head == "<tool_result>":
      line["type"] = "user"
      line["promptId"] = record["prompt"] as? String
      line["message"] = ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": "ok"]]]
    case "user/":
      guard let origin = record["origin"] as? String, let source = record["promptSource"] as? String else { return nil }
      line["type"] = "user"
      line["promptId"] = record["prompt"] as? String
      line["promptSource"] = source
      line["origin"] = ["kind": origin]
      if origin == "human" { line["turnOrigin"] = "human" }
      line["message"] = ["role": "user", "content": text(head)]
    case "assistant/":
      assistant += 1
      let toolUse = head.hasPrefix("<tool_use ") ? String(head.dropFirst(10).dropLast()) : nil
      let block: [String: Any] =
        toolUse.map { ["type": "tool_use", "id": "tool\(assistant)", "name": $0, "input": [String: Any]()] }
        ?? ["type": "text", "text": head]
      line["type"] = "assistant"
      line["message"] = [
        "id": "m\(assistant)", "role": "assistant", "content": [block],
        "usage": ["input_tokens": 10, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 20, "output_tokens": 3],
      ]
    case "system/turn_duration":
      return turnDurationLine(at: Clock.at(t))
    case "attachment/queued_command":
      let origin = record["origin"] as? String ?? ""
      line["type"] = "attachment"
      line["attachment"] = [
        "type": "queued_command", "prompt": text(head), "origin": ["kind": origin],
        "commandMode": origin == "human" ? "prompt" : origin, "timestamp": line["timestamp"]!,
      ]
    case let kind where kind.hasPrefix("queue-operation/"):
      line = ["type": "queue-operation", "operation": record["sub"] as? String ?? "", "content": head, "timestamp": line["timestamp"]!]
    default:
      XCTFail("no rebuild for a \(label(record)) record")
      return nil
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]), as: UTF8.self) + "\n"
  }
}
