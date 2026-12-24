import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-sendnow through the real `AgentPaneSignals`, as the App feeds it: hook lines into a spool, transcript records
/// where the hooks name them, the owner's keys from the tap, a drain after each. The owner's prompt proof with a
/// send-now and with Claude's Ctrl-X chord prefix; and corc's A1 — an Enter that queued a prompt, then a send-now on
/// the empty box: two Enters for one submission. A1's timelines are K12-like, not K12's: they borrow the busy and
/// hooks windows' start from V1k's runs and add what the fixture never had (the replay of the runs themselves is
/// `SendNowK12FixtureReplayTests`).
final class SendNowPaneReplayTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// One moment of a run.
  private enum Step {
    case hook(String, [String: Any])
    /// A transcript line, its newline included.
    case record(String)
    case text
    case key
    case enter
    case sendNow
    /// Ctrl-X: a key to the draft, no typed key to the proof.
    case chordPrefix
  }

  private typealias Timeline = [(at: TimeInterval, step: Step)]

  private struct Replayed {
    let signals: AgentPaneSignals
    /// The prompt ids of the prompt events proven the owner's.
    let ownerPrompts: [String]
  }

  /// `timeline` in order, a drain after each step; then a drain at `end`.
  private func replay(_ timeline: Timeline, end: TimeInterval) throws -> Replayed {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    var signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.310", expectsStatusLine: false))
    var owners: [String] = []
    for (at, step) in timeline {
      let time = Clock.at(at)
      switch step {
      case .hook(let event, let fields):
        var stdin = fields
        stdin["hook_event_name"] = event
        stdin["session_id"] = "s1"
        stdin["transcript_path"] = folder.path("transcript.jsonl")
        let line = ClaudeHookProjection.line(
          stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1, at: time)
        try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
      case .record(let line): try folder.append("transcript.jsonl", line)
      case .text: signals = signals.recordingUserInput(isSubmitKey: false, isTextEdit: true, at: time)
      case .key: signals = signals.recordingUserInput(isSubmitKey: false, at: time)
      case .enter: signals = signals.recordingUserInput(isSubmitKey: true, at: time)
      case .sendNow: signals = signals.recordingUserInput(isSubmitKey: false, isSendNow: true, at: time)
      case .chordPrefix: signals = signals.recordingUserInput(isSubmitKey: false, isChordPrefix: true, at: time)
      }
      let step = signals.draining(now: time.addingTimeInterval(0.001))
      signals = step.signals
      owners += step.events.compactMap { event in
        guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
        return prompt.promptID
      }
    }
    return Replayed(signals: signals.draining(now: Clock.at(end)).signals, ownerPrompts: owners)
  }

  // MARK: The steps

  private static let owner = "Reply with the single word owner-ok instead."

  private func prompt(_ id: String, _ text: String) -> Step { .hook("UserPromptSubmit", ["prompt_id": id, "prompt": text]) }

  private func tool(_ event: String, _ id: String, _ name: String, _ command: String? = nil) -> Step {
    var fields: [String: Any] = ["prompt_id": id, "tool_name": name, "tool_use_id": "\(name)-\(command ?? "")"]
    if let command { fields["tool_input"] = ["command": command] }
    return .hook(event, fields)
  }

  private func stop(_ id: String) -> Step {
    .hook("Stop", ["prompt_id": id, "last_assistant_message": "owner-ok", "background_tasks": []])
  }

  /// A prompt's transcript user record: `source` "typed" or "queued", a person's.
  private func userRecord(_ id: String, _ text: String, source: String, at seconds: TimeInterval) -> Step {
    .record(
      #"{"type":"user","isSidechain":false,"promptId":"\#(id)","promptSource":"\#(source)","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"},"timestamp":""#
        + transcriptStamp(Clock.at(seconds)) + "\"}\n")
  }

  private func turnDuration(at seconds: TimeInterval) -> Step { .record(turnDurationLine(at: Clock.at(seconds))) }

  /// The owner's typing: ten text keys, ending `before` the key that sends it.
  private func typing(before key: TimeInterval) -> Timeline {
    (0..<10).map { (key - 0.9 + Double($0) * 0.06, Step.text) }
  }

  /// A busy run's start: the probe prompt (P1) at 0.24 s, its tools, and `sleep 12` from 0.88 s.
  private var busyStart: Timeline {
    [
      (0.2, .hook("SessionStart", ["source": "startup"])), (0.24, prompt("p1", "CommandOS probe")),
      (0.3, userRecord("p1", "CommandOS probe", source: "typed", at: 0.3)),
      (0.34, tool("PreToolUse", "p1", "ToolSearch")), (0.37, tool("PostToolUse", "p1", "ToolSearch")),
      (0.4, tool("PreToolUse", "p1", "mcp__v1probe__ping")), (0.44, tool("PostToolUse", "p1", "mcp__v1probe__ping")),
      (0.49, tool("PreToolUse", "p1", "Bash", "sleep 30")), (0.49, tool("PreToolUse", "p1", "Bash", "sleep 3")),
      (0.85, tool("PostToolUse", "p1", "Bash", "sleep 30")), (0.85, tool("PostToolUse", "p1", "Bash", "sleep 3")),
      (0.88, tool("PreToolUse", "p1", "Bash", "sleep 12")),
    ]
  }

  /// A Claude message's verdict, held only by what was typed: the terminal quiet and in paste mode.
  private func draftHolds(_ replayed: Replayed, at end: TimeInterval) -> [InjectionHold] {
    let context = openContext(terminal: .readyForPaste(lastOutput: end - 2))
    return replayed.signals.machine.injectionVerdict(for: .message, now: Clock.at(end), context: context).holds
      .filter { [.userTyping, .userDraft, .unseenEnter].contains($0) }
  }

  /// The hooks window's start: the probe prompt's hook runs 3 s; its tools from 3.32 s.
  private var hooksStart: Timeline {
    [
      (0.2, .hook("SessionStart", ["source": "startup"])), (0.25, prompt("p1", "CommandOS probe")),
      (3.32, tool("PreToolUse", "p1", "ToolSearch")), (3.35, tool("PostToolUse", "p1", "ToolSearch")),
      (3.42, userRecord("p1", "CommandOS probe", source: "typed", at: 3.42)),
      (3.45, tool("PreToolUse", "p1", "Bash", "sleep 30")), (3.45, tool("PreToolUse", "p1", "Bash", "sleep 3")),
    ]
  }

  /// The owner's prompt (P2) cuts the turn at 3.80 s and runs `sleep 12` to one `Stop`.
  private var hooksEnd: Timeline {
    [
      (3.8, prompt("p2", Self.owner)), (3.83, tool("PreToolUse", "p2", "Bash", "sleep 12")),
      (3.9, userRecord("p2", Self.owner, source: "queued", at: 3.9)),
      (15.89, tool("PostToolUse", "p2", "Bash", "sleep 12")), (15.93, stop("p2")), (16.01, turnDuration(at: 16.01)),
    ]
  }

  // MARK: The owner's prompt proof

  /// ⟲ A Claude send-now is an Enter to the owner's prompt proof too, never a typed key: after a send-now that sent
  /// nothing and a later Enter alone, a submission is not proven the owner's — nothing was typed — exactly as after
  /// two Enters (the control). Counted as a key, the send-now alone would prove it (MU15).
  /// (review-sendnow MUST-2) Nor is Ctrl-X, which types nothing: Ctrl-X Ctrl-S on an empty box (a Corc body
  /// withheld there, say) is not the owner's prompt, nor is Ctrl-X Return, Claude's queue-submit (MX2).
  func testASendNowIsNoTypedKeyToTheOwnersProof() throws {
    let start: Timeline = [(0.2, .hook("SessionStart", ["source": "startup"]))]
    let end: Timeline = [
      (5, .enter), (5.05, prompt("p1", "who")), (5.1, userRecord("p1", "who", source: "typed", at: 5.1)),
    ]
    XCTAssertEqual(try replay(start + [(2, .sendNow)] + end, end: 10).ownerPrompts, [])
    let sent: Timeline = [(3, prompt("p1", "who")), (3.1, userRecord("p1", "who", source: "typed", at: 3.1))]
    XCTAssertEqual(try replay(start + [(2, .chordPrefix), (2.05, .sendNow)] + sent, end: 10).ownerPrompts, [], "Ctrl-X Ctrl-S")
    XCTAssertEqual(try replay(start + [(2, .chordPrefix), (2.05, .enter)] + sent, end: 10).ownerPrompts, [], "Ctrl-X Return")
    XCTAssertEqual(try replay(start + [(2, .enter)] + end, end: 10).ownerPrompts, [], "the control")
    XCTAssertEqual(
      try replay(start + [(2, .text)] + end, end: 10).ownerPrompts, ["p1", "p1"], "a typed key proves it: its line and its record")
  }

  // MARK: corc's A1 — two Enters, one submission

  /// ⟲ (A1, busy) The owner types and presses Enter while `sleep 12` runs (P1's hook at the key: the text waits for
  /// the tool's end), then send-now on the EMPTY box at 6 s, which sends the waiting text now: the cut turn ends as
  /// P2 at 7.6 s with no hook of its own. One submission took the Enter; the send-now no submission took is left, so
  /// messages hold as an unseen Enter until the owner's next prompt — reported, not widened (corc). Then that prompt.
  func testA1BusyEnterThenSendNowOnTheEmptyBoxLeavesAnUnseenEnter() throws {
    var timeline = busyStart + typing(before: 3.34) + [(3.34, .enter), (3.36, prompt("p1", Self.owner)), (6.0, .sendNow)]
    timeline += [
      (7.6, stop("p2")), (7.7, userRecord("p2", Self.owner, source: "queued", at: 7.7)), (7.7, turnDuration(at: 7.7)),
    ]
    let held = try replay(timeline, end: 30)
    XCTAssertEqual(held.signals.machine.unsentInput(now: Clock.at(30)), .unseenEnter)
    XCTAssertEqual(draftHolds(held, at: 30), [.unseenEnter])
    timeline += typing(before: 32) + [
      (32, .enter), (32.02, prompt("p4", "next")), (32.1, userRecord("p4", "next", source: "typed", at: 32.1)),
      (34, stop("p4")), (34.1, turnDuration(at: 34.1)),
    ]
    let next = try replay(timeline, end: 40)
    XCTAssertNil(next.signals.machine.unsentInput(now: Clock.at(40)), "the owner's next prompt ends the hold")
    XCTAssertEqual(draftHolds(next, at: 40), [])
  }

  /// ⟲ (A1, hooks) Enter at 1.92 s while the probe prompt's hook runs (no hook at the key), send-now on the empty box at
  /// 2.5 s, then the queued prompt's one hook at 3.80 s: it takes the OLDER Enter, first in first out. The send-now is
  /// left; it lapses 2 s after the turn's end and holds as an unseen Enter.
  func testA1HooksEnterThenSendNowOnTheEmptyBoxLeavesAnUnseenEnter() throws {
    let timeline = hooksStart.filter { $0.at < 1.92 } + typing(before: 1.92) + [(1.92, .enter), (2.5, .sendNow)]
      + hooksStart.filter { $0.at >= 1.92 } + hooksEnd
    let held = try replay(timeline, end: 31.0)
    XCTAssertEqual(held.signals.machine.unsentInput(now: Clock.at(31)), .unseenEnter)
    XCTAssertEqual(draftHolds(held, at: 31), [.unseenEnter])
    XCTAssertEqual(held.signals.machine.lastSubmission?.userEnterAt, Clock.at(1.92), "the queued prompt took its own Enter")
  }
}
