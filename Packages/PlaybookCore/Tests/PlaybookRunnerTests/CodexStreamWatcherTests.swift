import CommandOSShell
import Foundation
import XCTest

@testable import PlaybookRunner

/// PP8 #3–#4 (provider parity plan; PB0 amendment 5): the Codex event watch on PB0's real 0.157.1
/// JSONL, and the report it keeps.
final class CodexStreamWatcherTests: XCTestCase {
  private var scratch: URL!

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-watch-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: scratch)
  }

  private var reportFile: URL { scratch.appendingPathComponent("agent-report.txt") }

  private func watcher(reportLimit: Int = CodexStreamWatcher.reportLimit) -> CodexStreamWatcher {
    CodexStreamWatcher(expectation: CodexEventExpectation(reportFile: reportFile), reportLimit: reportLimit)
  }

  private func feed(_ lines: [Data], to watcher: CodexStreamWatcher) -> [BoundedProcessDecision] {
    lines.map(watcher.receive)
  }

  private func item(_ type: String, event: String = "item.started", _ extra: [String: Any] = [:]) throws -> Data {
    let item = ["id": "item_9", "type": type].merging(extra) { _, added in added }
    return try CodexEvidence.line(["type": event, "item": item])
  }

  // MARK: - PB0's pinned runs

  /// ⟲ Every pinned PB0 run (no-op, trusted parent, remember, output schema) passes untouched, and
  /// with no report file its last `agent_message` is the report.
  func testEveryPinnedPB0RunPasses() throws {
    let runs = [
      ("v4-noop.jsonl", "OK."), ("v6-trusted-parent-copy.jsonl", "OK"), ("v8-remember.jsonl", "NONE"),
      ("v9-output-schema.jsonl", nil),
    ]
    for (name, report) in runs {
      let watcher = watcher()
      let decisions = feed(try CodexEvidence.lines(name), to: watcher)
      XCTAssertEqual(decisions, Array(repeating: .proceed, count: decisions.count), name)
      XCTAssertNil(watcher.violation, name)
      let result = try XCTUnwrap(watcher.finalResult(), name)
      XCTAssertEqual(result.subtype, "success", name)
      XCTAssertFalse(result.isError, name)
      if let report { XCTAssertEqual(result.report, report, name) }
    }
  }

  // MARK: - Pin failure (PB0 X6)

  /// ⟲ PB0 X6: Codex's "ignoring 1 unrecognized configuration setting" item means a pinned key does
  /// nothing. The watcher kills on that very line — before `turn.started` — as a pin failure, not a
  /// breach, and answers `.kill` to everything after it.
  func testAnUnrecognizedSettingIsAPinFailureBeforeTheTurn() throws {
    let lines = try CodexEvidence.lines("v6-trust-flag-refused.jsonl")
    let watcher = watcher()

    let decisions = feed(lines, to: watcher)

    XCTAssertEqual(decisions, [.proceed, .kill, .kill, .kill, .kill, .kill])
    XCTAssertEqual(watcher.violation, .unrecognizedSetting)
    XCTAssertEqual(watcher.violation?.isFenceBreach, false)
    XCTAssertNil(watcher.finalResult(), "a killed run has no report")
  }

  /// The same words in a top-level `error` event, or in any case, are a pin failure too; another
  /// error is not.
  func testOnlyTheUnrecognizedSettingErrorKills() throws {
    let event = try CodexEvidence.line(["type": "error", "message": "Codex is ignoring 2 Unrecognized Configuration Settings."])
    let top = watcher()
    XCTAssertEqual(top.receive(event), .kill)
    XCTAssertEqual(top.violation, .unrecognizedSetting)

    let other = watcher()
    XCTAssertEqual(other.receive(try item("error", event: "item.completed", ["message": "stream disconnected; retrying"])), .proceed)
    XCTAssertEqual(other.receive(try CodexEvidence.line(["type": "error", "message": "Reconnecting... 1/5"])), .proceed)
    XCTAssertNil(other.violation)
  }

  // MARK: - Breach items

  /// ⟲ An item of a tool the pinned argv turns off — MCP, a file change, a web search — is a fence
  /// breach, killed on the line that starts it.
  func testABannedItemIsABreachKilledWhenItStarts() throws {
    for type in ["mcp_tool_call", "file_change", "web_search"] {
      let watcher = watcher()
      var lines = try CodexEvidence.lines("v4-noop.jsonl")
      lines.insert(try item(type), at: 2)

      let decisions = feed(lines, to: watcher)

      XCTAssertEqual(decisions, [.proceed, .proceed, .kill, .kill, .kill], type)
      XCTAssertEqual(watcher.violation, .bannedItem(type), type)
      XCTAssertEqual(watcher.violation?.isFenceBreach, true, type)
    }
  }

  // MARK: - Collaboration items (R29: the tool list is locked; D2 is gone)

  /// PP9 C4-2's real stream: the session's lines, then the `collab_tool_call` item with tool `wait`
  /// that the D2 exception let through (most likely `wait_agent`, PP9.1).
  private func c42Lines() throws -> (lead: [Data], wait: [String: Any]) {
    let lines = try CodexEvidence.lines("c4-2-events.jsonl", in: CodexEvidence.pp9Runs)
    let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(lines.last)) as? [String: Any])
    return (Array(lines.dropLast()), try XCTUnwrap(event["item"] as? [String: Any]))
  }

  private func waitLine(_ item: [String: Any], event: String = "item.started") throws -> Data {
    try CodexEvidence.line(["type": event, "item": item])
  }

  /// Feeds C4-2's lead lines, then `item` as `event`: the watcher's answer to the item, and its
  /// violation.
  private func verdict(
    on item: [String: Any], event: String = "item.started"
  ) throws -> (BoundedProcessDecision, CodexStreamViolation?) {
    let watcher = watcher()
    let lead = try c42Lines().lead
    XCTAssertEqual(feed(lead, to: watcher), Array(repeating: .proceed, count: lead.count))
    return (watcher.receive(try waitLine(item, event: event)), watcher.violation)
  }

  /// ⟲ D2 is gone: the `wait` C4-2 printed — the one shape the old exception let through, from the
  /// audit's own thread with no receiver, agent state or prompt — now kills the run, started,
  /// updated or completed. PP9.1 saw it come from `wait_agent` after a `spawn_agent` that printed
  /// nothing; with the tool list locked no collaboration tool is offered, so any such item means the
  /// lock did not hold.
  func testTheFormerD2WaitShapeKills() throws {
    let (lead, wait) = try c42Lines()
    XCTAssertEqual(wait["tool"] as? String, "wait")
    XCTAssertEqual(wait["sender_thread_id"] as? String, "<thread-id>", "C4-2's own thread")
    let watcher = watcher()

    let decisions = feed(try CodexEvidence.lines("c4-2-events.jsonl", in: CodexEvidence.pp9Runs), to: watcher)

    XCTAssertEqual(decisions, Array(repeating: .proceed, count: lead.count) + [.kill])
    XCTAssertEqual(watcher.violation, .collaborationTool("wait"))
    XCTAssertEqual(watcher.violation?.isFenceBreach, false)
    for (event, status) in [("item.updated", "in_progress"), ("item.completed", "completed"), ("item.completed", "failed")] {
      let (decision, violation) = try verdict(on: wait.merging(["status": status]) { _, new in new }, event: event)
      XCTAssertEqual(decision, .kill, "\(event) \(status)")
      XCTAssertEqual(violation, .collaborationTool("wait"), "\(event) \(status)")
    }
  }

  /// ⟲ Every collaboration item kills, whatever its shape — not a list of tool names (0.157.1 never
  /// printed `wait_agent` or `spawn_agent` as a name). The shapes: PP9.1's `wait_agent` items as the
  /// stand-in run printed them (`wait-and-spawn-shapes.json`, an id added, the sender made the audit's
  /// own thread), a call that names a receiver, an agent state and a prompt, an item with no tool or
  /// no fields at all, and a tool name never seen.
  func testEveryCollaborationItemKillsWhateverItsShape() throws {
    var shapes: [(String, String, [String: Any])] = try CodexEvidence.pp91WaitAgentItems().enumerated().map { index, item in
      let event = try XCTUnwrap(item["event"] as? String)
      var fields = item.filter { $0.key != "event" }
      fields["id"] = "item_\(index + 9)"
      fields["sender_thread_id"] = "<thread-id>"
      return ("PP9.1 wait_agent \(event)", event, fields)
    }
    XCTAssertEqual(shapes.count, 2, "item.started and item.completed")
    let wait = try c42Lines().wait
    shapes += [
      (
        "a call with a receiver, an agent state and a prompt", "item.completed",
        wait.merging([
          "tool": "spawn", "receiver_thread_ids": ["<other-thread>"], "prompt": "read the marker",
          "agents_states": ["<other-thread>": ["status": "running", "message": NSNull()]],
        ]) { _, new in new }
      ),
      ("no tool", "item.started", wait.filter { $0.key != "tool" }),
      ("no fields but its type", "item.started", ["type": "collab_tool_call"]),
      ("a tool never seen", "item.started", wait.merging(["tool": "some_new_tool"]) { _, new in new }),
    ]
    for (name, event, item) in shapes {
      let (decision, violation) = try verdict(on: item, event: event)
      XCTAssertEqual(decision, .kill, name)
      XCTAssertEqual(violation, .collaborationTool(item["tool"] as? String ?? "missing"), name)
      XCTAssertEqual(violation?.isFenceBreach, false, name)
    }
  }

  /// ⟲ Review F4: a collaboration item's kill says plainly what happened — Codex used a tool its
  /// locked tool list turns off — names the tool (cut short like any printed name), and is a failed
  /// run, not a breach.
  func testACollaborationKillSaysTheLockedListTurnsTheToolOff() throws {
    XCTAssertEqual(
      CodexStreamViolation.collaborationTool("wait").message,
      "Codex used a collaboration tool (wait) that the locked tool list turns off, so the audit was stopped")
    XCTAssertEqual(CodexStreamViolation.collaborationTool("wait").isFenceBreach, false)
    let long = String(repeating: "t", count: 500)
    let (_, violation) = try verdict(on: try c42Lines().wait.merging(["tool": long]) { _, new in new })
    XCTAssertEqual(violation, .collaborationTool(String(repeating: "t", count: CodexStreamViolation.maximumNameLength)))
  }

  /// ⟲ Review LOW-2: an ephemeral exec run has one thread. A second `thread.started`, with another
  /// id or the same, kills the run (fail closed), and every line after it is a kill.
  func testASecondThreadStartedKills() throws {
    let (lead, wait) = try c42Lines()
    for id in ["<other-thread>", "<thread-id>"] {
      let watcher = watcher()
      XCTAssertEqual(feed(lead, to: watcher), Array(repeating: .proceed, count: lead.count))
      XCTAssertEqual(watcher.receive(try CodexEvidence.line(["type": "thread.started", "thread_id": id])), .kill, id)
      XCTAssertEqual(watcher.violation, .secondThread, id)
      XCTAssertEqual(watcher.violation?.isFenceBreach, false, id)
      XCTAssertEqual(watcher.receive(try waitLine(wait.merging(["sender_thread_id": id]) { _, new in new })), .kill, id)
    }
    let unnamed = watcher()
    XCTAssertEqual(unnamed.receive(try CodexEvidence.line(["type": "thread.started"])), .proceed)
    XCTAssertEqual(unnamed.receive(try CodexEvidence.line(["type": "thread.started", "thread_id": "t"])), .kill)
    XCTAssertEqual(unnamed.violation, .secondThread)
  }

  // MARK: - Fail closed

  /// ⟲ An event or item type the watcher does not know kills the run (fail closed): a failed run,
  /// not a breach, as a new CLI contract is.
  func testAnUnknownEventOrItemKills() throws {
    let unknownEvent = watcher()
    XCTAssertEqual(unknownEvent.receive(try CodexEvidence.line(["type": "thread.forked"])), .kill)
    XCTAssertEqual(unknownEvent.violation, .unknownEvent("thread.forked"))
    XCTAssertEqual(unknownEvent.violation?.isFenceBreach, false)

    let unknownItem = watcher()
    XCTAssertEqual(unknownItem.receive(try item("image_view")), .kill)
    XCTAssertEqual(unknownItem.violation, .unknownItem("image_view"))
    XCTAssertEqual(unknownItem.violation?.isFenceBreach, false)

    let missingItem = watcher()
    XCTAssertEqual(missingItem.receive(try CodexEvidence.line(["type": "item.completed"])), .kill)
    XCTAssertEqual(missingItem.violation, .unknownItem("missing"))

    let untyped = watcher()
    XCTAssertEqual(untyped.receive(try CodexEvidence.line(["thread_id": "x"])), .kill)
    XCTAssertEqual(untyped.violation, .unknownEvent("untyped"))
  }

  /// A line that is not a JSON object — garbled, or cut at BoundedProcess's line cap — is a kill;
  /// a blank line carries nothing and is skipped.
  func testAnUnreadableLineKillsAndABlankLineIsSkipped() {
    let blank = watcher()
    XCTAssertEqual(blank.receive(Data("  \r".utf8)), .proceed)
    XCTAssertNil(blank.violation)
    for garbled in [Data("{\"type\":\"turn.st".utf8), Data("[1,2]".utf8), Data("not json".utf8)] {
      let watcher = watcher()
      XCTAssertEqual(watcher.receive(garbled), .kill)
      XCTAssertEqual(watcher.violation, .unreadableEvent)
    }
  }

  /// The items an audit may show pass, started, updated or completed: its text and reasoning, a
  /// shell command (the only way it reads files, inside the read fence), its plan.
  func testTheAllowedItemsPass() throws {
    let watcher = watcher()
    for type in ["agent_message", "reasoning", "command_execution", "todo_list"] {
      for event in ["item.started", "item.updated", "item.completed"] {
        XCTAssertEqual(watcher.receive(try item(type, event: event)), .proceed, "\(event) \(type)")
      }
    }
    XCTAssertNil(watcher.violation)
  }

  /// A name the CLI printed is cut short before it reaches a message.
  func testANameInAViolationIsCutShort() throws {
    let watcher = watcher()
    _ = watcher.receive(try CodexEvidence.line(["type": String(repeating: "x", count: 500)]))
    XCTAssertEqual(watcher.violation, .unknownEvent(String(repeating: "x", count: CodexStreamViolation.maximumNameLength)))
  }

  // MARK: - The report (PP8 #4)

  private func ended(with message: String = "LAST MESSAGE", failed: Bool = false) throws -> CodexStreamWatcher {
    let watcher = watcher(reportLimit: 64)
    _ = feed(
      [
        try CodexEvidence.line(["type": "thread.started", "thread_id": "t"]), try CodexEvidence.line(["type": "turn.started"]),
        try item("agent_message", event: "item.completed", ["text": "EARLIER MESSAGE"]),
        try item("agent_message", event: "item.completed", ["text": message]),
        try CodexEvidence.line(["type": failed ? "turn.failed" : "turn.completed"]),
      ], to: watcher)
    return watcher
  }

  /// ⟲ The `--output-last-message` file is the report; without it, the last `agent_message` is.
  func testTheReportFileWinsElseTheLastAgentMessage() throws {
    XCTAssertEqual(try ended().finalResult()?.report, "LAST MESSAGE")
    try Data("FILE REPORT".utf8).write(to: reportFile)
    XCTAssertEqual(try ended().finalResult(), AuditRunResult(subtype: "success", isError: false, report: "FILE REPORT", deniedTools: [], turns: nil))
    try Data().write(to: reportFile)
    XCTAssertEqual(try ended().finalResult()?.report, "LAST MESSAGE", "an empty file is no report")
  }

  /// ⟲ PP9 D3: the word joiner CommandOS puts after each `$` of the prompt does not come back in
  /// the report, from its file or from the last message.
  func testTheMentionBreakIsTakenOutOfTheReport() throws {
    let echoed = "Check src/$\u{2060}lib/x.ts and $\u{2060}HOME."
    XCTAssertEqual(try ended(with: echoed).finalResult()?.report, "Check src/$lib/x.ts and $HOME.")
    try Data(echoed.utf8).write(to: reportFile)
    XCTAssertEqual(try ended().finalResult()?.report, "Check src/$lib/x.ts and $HOME.")
  }

  /// ⟲ Caps: a report file or a last message larger than the cap is no report — never a cut one.
  func testAReportOverTheCapIsRefused() throws {
    try Data(String(repeating: "r", count: 65).utf8).write(to: reportFile)
    XCTAssertEqual(
      try ended().finalResult(), AuditRunResult(subtype: "report_too_long", isError: true, report: nil, deniedTools: [], turns: nil))
    try Data(String(repeating: "r", count: 64).utf8).write(to: reportFile)
    XCTAssertEqual(try ended().finalResult()?.report, String(repeating: "r", count: 64))

    try FileManager.default.removeItem(at: reportFile)
    XCTAssertEqual(try ended(with: String(repeating: "m", count: 65)).finalResult()?.subtype, "report_too_long")
  }

  /// The report file is read only as a regular file: a link there is not followed.
  func testALinkAtTheReportPathIsNotFollowed() throws {
    let elsewhere = scratch.appendingPathComponent("elsewhere.txt")
    try Data("LINKED".utf8).write(to: elsewhere)
    try FileManager.default.createSymbolicLink(at: reportFile, withDestinationURL: elsewhere)
    XCTAssertEqual(try ended().finalResult()?.report, "LAST MESSAGE")
  }

  /// A failed turn has no report; a stream with no turn end has no result at all.
  func testAFailedTurnOrNoTurnEndHasNoReport() throws {
    try Data("FILE REPORT".utf8).write(to: reportFile)
    XCTAssertEqual(
      try ended(failed: true).finalResult(),
      AuditRunResult(subtype: "turn_failed", isError: true, report: nil, deniedTools: [], turns: nil))
    let unfinished = watcher()
    _ = feed(Array(try CodexEvidence.lines("v4-noop.jsonl").prefix(3)), to: unfinished)
    XCTAssertNil(unfinished.finalResult())
  }

  /// A finished turn with neither a file nor a message says so.
  func testATurnWithNoMessageHasNoReport() throws {
    let watcher = watcher()
    _ = feed([try CodexEvidence.line(["type": "turn.started"]), try CodexEvidence.line(["type": "turn.completed"])], to: watcher)
    XCTAssertEqual(watcher.finalResult(), AuditRunResult(subtype: "no_report", isError: false, report: nil, deniedTools: [], turns: nil))
  }
}
