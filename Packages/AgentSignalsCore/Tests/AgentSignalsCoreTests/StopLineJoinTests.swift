import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// One `Stop` line carries what two lanes each read from it (lane-rot4b): the session's teammates and scheduled
/// tasks (lane-cl4, review-install S1) and the file that keeps the whole reply (lane-rot4, MUST-2). Both lanes
/// added them at the same place — the line's projection, `ClaudeHookEvent`'s `Stop` case, `TurnEnd.init` — so
/// these pin that one line gives BOTH facts, as a team lead's handoff `Stop` must: the hold needs the first, the
/// capture the second.
final class StopLineJoinTests: XCTestCase {
  private static let nonce = "0123456789abcdef"
  private static let token = "00112233445566778899aabbccddeeff"

  /// A handoff of about 2.4 KB between its marker lines.
  private static let handoff = (["\(ReplyCapture.handoffBeginWord) \(nonce)"]
    + Array(repeating: "Next: a line of the handoff that is long enough to matter.", count: 40)
    + ["STATUS: working", "\(ReplyCapture.handoffEndWord) \(nonce)"]).joined(separator: "\n")

  /// A handoff that is whole on its `Stop` line: under 1 KB, so no file is ever kept for it.
  private static let shortHandoff = [
    "\(ReplyCapture.handoffBeginWord) \(nonce)", "Next: one step.", "STATUS: working", "\(ReplyCapture.handoffEndWord) \(nonce)",
  ].joined(separator: "\n")

  /// What the keeper was asked to keep.
  private final class Kept {
    var replies: [Data] = []
  }

  /// The spool line of a team lead's `Stop` with `reply`, the keeper answering `token` (and noting what it was
  /// asked to keep in `kept`); `extra` adds stdin keys.
  private func stopLine(_ reply: String, extra: [String: Any] = [:], kept: Kept? = nil) throws -> Data {
    var stdin: [String: Any] = [
      "hook_event_name": "Stop", "session_id": "s1", "transcript_path": "/private/tmp/no-such-transcript.jsonl",
      "prompt_id": "req", "last_assistant_message": reply, "stop_hook_active": false,
      "background_tasks": [["id": "t00000001", "type": "teammate", "status": "running", "description": "lane 2"]],
      "session_crons": [["id": "c0000001", "schedule": "*/5 * * * *", "recurring": true, "prompt": "check the lanes"]],
    ]
    stdin.merge(extra) { $1 }
    return ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: "Stop", agent: testAgent, generation: 1,
      at: Clock.at(1),
      keepReply: { reply in
        kept?.replies.append(reply)
        return Self.token
      })
  }

  private func hookEvent(of line: Data) throws -> ClaudeHookEvent {
    let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
    guard case .hook(let event) = reader.read(line: Data(line.dropLast()), now: Clock.at(2)) else {
      XCTFail("not a hook line: \(String(decoding: line, as: UTF8.self))")
      throw CancellationError()
    }
    return event
  }

  /// ⟲ The team lead's handoff `Stop`: its turn end lists the teammate and the scheduled task AND names the kept
  /// reply, whose bytes read back as the whole handoff. The line fits one atomic append untrimmed, with its 1 KB
  /// head and the nonce among its markers (the look finds the answered turn end by it).
  func testATeamLeadsHandoffStopCarriesItsDependentsAndItsKeptReply() throws {
    let line = try stopLine(Self.handoff)

    XCTAssertLessThanOrEqual(line.count, SignalSpool.maxLineBytes + 1)
    let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: line) as? [String: Any])
    XCTAssertNil(fields["trimmed"], "nothing was cut to make the two lanes' keys fit")
    let event = try hookEvent(of: line)
    XCTAssertNil(event.agentID, "the lead's own line")
    guard case .stop(let end) = event.kind else { return XCTFail("\(event.kind)") }
    XCTAssertEqual(end.dependents, SessionDependents(teammates: 1, scheduledTasks: 1))
    let digest = ReplyCapture.digest(of: Data(Self.handoff.utf8))
    XCTAssertEqual(end.capture, ReplyCapture.Reference(file: Self.token, digest: digest))
    XCTAssertEqual(end.capturedReply(from: Data(Self.handoff.utf8)), Self.handoff)
    XCTAssertEqual(end.replyHead?.utf8.count, SignalSpool.replyHeadBytes)
    XCTAssertTrue(end.replyMarkers.contains(Self.nonce))
    XCTAssertTrue(ReplyCapture.isRotationReply(end))
    // The signal the machine applies holds the same turn end: what the hold and the look read.
    guard case .turnEnded(let applied) = event.signal.kind else { return XCTFail("\(event.signal.kind)") }
    XCTAssertEqual(applied, end)
  }

  /// ⟲ The same line with an agent id. Claude 2.1.296 sends no `Stop` for a sub-agent; one that came would keep
  /// its agent id through the helper and the reader, and read as a signal CommandOS does not expect (fail closed)
  /// — never the pane's own turn end, whatever reply it holds.
  func testTheSameStopWithAnAgentIDIsNoTurnEndOfThePane() throws {
    let event = try hookEvent(of: try stopLine(Self.handoff, extra: ["agent_id": "fake-teammate-0002", "agent_type": "lane-x"]))

    XCTAssertEqual(event.agentID, "fake-teammate-0002")
    guard case .unrecognized = event.signal.kind else { return XCTFail("read as the pane's own: \(event.signal.kind)") }
  }

  /// ⟲ review-rot4b: the helper keeps no reply of a `Stop` line with an agent id — the pane never hands such a
  /// line on, so no one would come for the file. The keeper is not even asked, and the line names no file. The
  /// same stdin with no agent id keeps the reply, once.
  func testAStopLineWithAnAgentIDKeepsNoReply() throws {
    let agents = Kept()
    let line = try stopLine(Self.handoff, extra: ["agent_id": "fake-teammate-0002", "agent_type": "lane-x"], kept: agents)

    XCTAssertEqual(agents.replies, [], "the keeper was asked to keep a sub-agent's reply")
    let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: line) as? [String: Any])
    XCTAssertNil(fields["reply_file"])
    XCTAssertNil(fields["reply_sha256"])
    XCTAssertEqual(fields["agent_id"] as? String, "fake-teammate-0002")
    XCTAssertEqual(fields["reply_length"] as? Int, Self.handoff.utf8.count, "the line still says what the reply was")

    let leads = Kept()
    _ = try stopLine(Self.handoff, kept: leads)
    XCTAssertEqual(leads.replies, [Data(Self.handoff.utf8)], "the control: the pane's own Stop keeps its reply, once")
  }

  /// ⟲ The order of the two lanes' lines in the pane's fold: a `Stop` line with an agent id is set aside BEFORE
  /// rotation replies are handed on (`PaneSignalEvent.stopReply`). Such a line that quotes the lead's handoff —
  /// whole on the line, markers and all — is never handed to the rotation; the lead's own lines are.
  func testAStopLineWithAnAgentIDIsNeverHandedOnAsARotationReply() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    try folder.write("signals.jsonl", "")
    var signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.296", expectsStatusLine: false))
    func stopReplies(afterAppending line: Data, at seconds: TimeInterval) throws -> [TurnEnd] {
      try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
      let step = signals.draining(now: Clock.at(seconds))
      signals = step.signals
      return step.events.compactMap { if case .stopReply(let end, _) = $0 { end } else { nil } }
    }

    // A reply that is whole on its line is a rotation reply by its text alone (`ReplyCapture.isRotationReply`).
    let teammates = try stopReplies(
      afterAppending: try stopLine(Self.shortHandoff, extra: ["agent_id": "fake-teammate-0002", "agent_type": "lane-x"]), at: 2)
    XCTAssertEqual(teammates, [], "a line with an agent id is no reply of the pane")
    XCTAssertNil(signals.machine.lastTurnEnd, "and no turn end of it")

    let short = try stopReplies(afterAppending: try stopLine(Self.shortHandoff), at: 3)
    XCTAssertEqual(short.map(\.replyHead), [Self.shortHandoff], "the control: the lead's own line is handed on")
    let long = try stopReplies(afterAppending: try stopLine(Self.handoff), at: 4)
    XCTAssertEqual(long.map(\.capture?.file), [Self.token], "and so is one whose reply is in a kept file")
  }
}
