import Foundation
import XCTest
@testable import AgentSignalsCore

/// M3, #86 F1: a sub-agent's end is read from its own rollout. The failure this guards against is a live sub-agent that reads as ended, so
/// every case Corc can't prove holds. The own-file shapes are the same writer's `task_started`, `task_complete` and `turn_aborted` as a
/// main rollout (`cx1-0164-rollout-turns.jsonl`); no capture holds a sub-agent's own file.
final class CodexSubAgentFilesTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private static let child = "00000000-0000-4000-8000-00000000c9a4"
  private static let other = "00000000-0000-4000-8000-00000000c9b5"
  private static let launch = Clock.at(1000)

  private static func stamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  private static func line(_ type: String, _ payload: [String: Any], at: Date?) throws -> Data {
    var object: [String: Any] = ["type": type, "payload": payload]
    if let at { object["timestamp"] = stamp(at) }
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  }

  private static func item(_ item: [String: Any], at: Date?) throws -> Data {
    try line("event_msg", ["type": "item_completed", "item": item], at: at)
  }

  private static func activity(_ kind: String, _ thread: String = child, id: String = "call_1", at: Date?) throws -> Data {
    try item(["type": "SubAgentActivity", "id": id, "kind": kind, "agent_thread_id": thread], at: at)
  }

  private static func started(_ turn: String, at: Date?) throws -> Data {
    try line("event_msg", ["type": "task_started", "turn_id": turn, "root_turn_id": turn], at: at)
  }

  private static func completed(_ turn: String, at: Date?) throws -> Data {
    try line("event_msg", ["type": "task_complete", "turn_id": turn, "last_agent_message": "done"], at: at)
  }

  private static func aborted(_ turn: String, at: Date?) throws -> Data {
    try line("event_msg", ["type": "turn_aborted", "turn_id": turn], at: at)
  }

  private func ledger(_ lines: [Data]) -> CodexSubAgentLedger {
    lines.reduce(CodexSubAgentLedger()) { ledger, line in
      let parsed = CodexRolloutRecordParser.parse(line: line)
      return parsed.record == .subAgentThread ? ledger.noting(parsed.subAgentLife, at: parsed.at) : ledger
    }
  }

  private func turns(_ lines: [Data]) -> CodexSubAgentFileRead {
    .read(lines.reduce(CodexSubAgentTurns()) { $0.noting(CodexRolloutRecordParser.parse(line: $1)) })
  }

  /// Well after every end, unless a test says when it read.
  private func liveness(
    _ lines: [Data], files: [String: CodexSubAgentFileRead], readAt: Date = launch.addingTimeInterval(3600), launchedAt: Date = launch
  ) -> CodexSubAgentLiveness {
    ledger(lines).liveness(launchedAt: launchedAt, files: files, readAt: readAt)
  }

  private func at(_ seconds: TimeInterval) -> Date { Self.launch.addingTimeInterval(seconds) }

  // MARK: Its own file decides

  /// ⟲ A sub-agent that errors, is interrupted or shuts down writes no `completed`. Its own end ends the hold.
  func testItsOwnEndEndsTheHoldWithNoCompletedFromTheParent() throws {
    let main = [try Self.activity("started", at: at(1))]
    XCTAssertEqual(liveness(main, files: [Self.child: turns([try Self.started("a", at: at(2))])]), .running)
    for end in [try Self.completed("a", at: at(5)), try Self.aborted("a", at: at(5))] {
      XCTAssertEqual(liveness(main, files: [Self.child: turns([try Self.started("a", at: at(2)), end])]), .none)
    }
  }

  /// ⟲ The parent's `completed` alone proves nothing: the sub-agent's own file still has to say so.
  func testTheParentsCompletedAloneEndsNothing() throws {
    let main = [try Self.activity("started", at: at(1)), try Self.activity("completed", id: "done", at: at(5))]
    XCTAssertEqual(liveness(main, files: [:]), .cantTell)
    XCTAssertEqual(liveness(main, files: [Self.child: turns([try Self.started("a", at: at(2))])]), .running)
  }

  /// ⟲ Mutant "an unreadable file reads as ended": a file not read, not found, that failed, or still being read holds, with and without the parent's `completed`.
  func testAFileCorcCantFinishReadingHolds() throws {
    let started = [try Self.activity("started", at: at(1))]
    let done = started + [try Self.activity("completed", id: "done", at: at(5))]
    for main in [started, done] {
      XCTAssertEqual(liveness(main, files: [:]), .cantTell)
      for read in [CodexSubAgentFileRead.unread, .missing, .failed(CodexSubAgentTurns()), .reading(CodexSubAgentTurns())] {
        XCTAssertEqual(liveness(main, files: [Self.child: read]), .cantTell, "\(read)")
      }
    }
  }

  /// ⟲ Mutant "a later `task_started` in its file ignored": a sibling or a queued message restarts a finished sub-agent, and only its own file shows it (review F2).
  func testALaterStartInItsFileIsRunning() throws {
    let main = [try Self.activity("started", at: at(1))]
    let lines = [try Self.started("a", at: at(2)), try Self.completed("a", at: at(5)), try Self.started("b", at: at(9))]
    XCTAssertEqual(liveness(main, files: [Self.child: turns(lines)]), .running)
    XCTAssertEqual(liveness(main, files: [Self.child: turns(lines + [try Self.completed("b", at: at(12))])]), .none)
  }

  /// ⟲ Mutant "two sub-agents with one ended": one still running holds, and it wins over one Corc can't tell of, so Deliver Now can't pass it.
  func testTwoSubAgentsWithOneEnded() throws {
    let main = [try Self.activity("started", at: at(1)), try Self.activity("started", Self.other, id: "call_2", at: at(1))]
    let ended = turns([try Self.started("a", at: at(2)), try Self.completed("a", at: at(5))])
    let running = turns([try Self.started("b", at: at(2))])
    XCTAssertEqual(liveness(main, files: [Self.child: ended, Self.other: running]), .running)
    XCTAssertEqual(liveness(main, files: [Self.child: ended, Self.other: ended]), .none)
    XCTAssertEqual(liveness(main, files: [Self.child: ended, Self.other: .missing]), .cantTell)
    XCTAssertEqual(liveness(main, files: [Self.child: running, Self.other: .missing]), .running)
  }

  /// ⟲ Named this launch with no turn yet: its first one is about to start, or never will. That is not "ended".
  func testASubAgentWithNoTurnYetHolds() throws {
    XCTAssertEqual(liveness([try Self.activity("started", at: at(1))], files: [Self.child: turns([])]), .cantTell)
  }

  /// ⟲ For a moment after an end, it proves nothing: queued mail starts the next turn right away.
  func testAnEndSettlesBeforeItCounts() throws {
    let main = [try Self.activity("started", at: at(1))]
    let file = [Self.child: turns([try Self.started("a", at: at(2)), try Self.completed("a", at: at(5))])]
    XCTAssertEqual(liveness(main, files: file, readAt: at(5.5)), .cantTell)
    XCTAssertEqual(liveness(main, files: file, readAt: at(5 + CodexSubAgentLedger.endSettleSeconds)), .none)
  }

  /// ⟲ An end of another turn doesn't close the open one; one with no id does, as Codex reads it; a broken line is a doubt until the next turn record.
  func testHowTheTurnsFold() throws {
    let open = [try Self.started("a", at: at(2))]
    XCTAssertEqual(liveness([try Self.activity("started", at: at(1))], files: [Self.child: turns(open + [try Self.completed("x", at: at(3))])]), .running)
    let noID = try Self.line("event_msg", ["type": "turn_aborted"], at: at(3))
    XCTAssertEqual(liveness([try Self.activity("started", at: at(1))], files: [Self.child: turns(open + [noID])]), .none)
    let broken = CodexSubAgentTurns().noting(CodexRolloutRecordParser.parse(line: Data("not json".utf8)))
    XCTAssertTrue(broken.hasDoubt)
    XCTAssertEqual(liveness([try Self.activity("started", at: at(1))], files: [Self.child: .read(broken)]), .cantTell)
    XCTAssertFalse(broken.noting(CodexRolloutRecordParser.parse(line: try Self.started("a", at: at(9)))).hasDoubt)
  }

  // MARK: Tools that reach it

  /// ⟲ `followup_task`: no more `cantTell` for good. It may run again, so its own file decides: held until a start shows, then running, then over.
  func testAFollowupWaitsForItsOwnFileThenEnds() throws {
    let main = [try Self.activity("started", at: at(1)), try Self.activity("interacted", id: "call_2", at: at(20))]
    let first = [try Self.started("a", at: at(2)), try Self.completed("a", at: at(5))]
    XCTAssertEqual(liveness(main, files: [Self.child: turns(first)]), .cantTell, "nothing came since the tool reached it")
    let second = first + [try Self.started("b", at: at(19.999))]
    XCTAssertEqual(liveness(main, files: [Self.child: turns(second)]), .running, "a start stamped just before the item")
    XCTAssertEqual(liveness(main, files: [Self.child: turns(second + [try Self.completed("b", at: at(30))])]), .none)
  }

  /// ⟲ `interrupt_agent`: not `cantTell`. Its own file says the turn was aborted.
  func testAnInterruptIsReadFromItsOwnFile() throws {
    let main = [try Self.activity("started", at: at(1)), try Self.activity("interrupted", id: "call_2", at: at(20))]
    let lines = [try Self.started("a", at: at(2))]
    XCTAssertEqual(liveness(main, files: [Self.child: turns(lines)]), .running)
    XCTAssertEqual(liveness(main, files: [Self.child: turns(lines + [try Self.aborted("a", at: at(21))])]), .none)
  }

  /// ⟲ `send_message` asks for no turn, so an idle sub-agent stays idle. Codex may still wake one at once (durable sleep, wake on message), so it
  /// holds for a moment, and any start then shows. A server's own tool of that name, or a call Corc can't pair, counts as a wake for good.
  func testASendMessageToAnIdleSubAgentSettles() throws {
    let call = try Self.line("response_item", ["type": "function_call", "namespace": "collaboration", "name": "send_message", "call_id": "call_2"], at: at(19))
    let main = [try Self.activity("started", at: at(1)), call, try Self.activity("interacted", id: "call_2", at: at(20))]
    let file = [Self.child: turns([try Self.started("a", at: at(2)), try Self.completed("a", at: at(5))])]
    XCTAssertEqual(liveness(main, files: file, readAt: at(21)), .cantTell)
    XCTAssertEqual(liveness(main, files: file, readAt: at(20 + CodexSubAgentLedger.queueOnlySettleSeconds)), .none)
    let serversTool = try Self.line("response_item", ["type": "function_call", "namespace": "mcp__commandos", "name": "send_message", "call_id": "call_2"], at: at(19))
    let unpaired = [try Self.activity("started", at: at(1)), serversTool, try Self.activity("interacted", id: "call_2", at: at(20))]
    XCTAssertEqual(liveness(unpaired, files: file, readAt: at(3000)), .cantTell)
  }

  /// ⟲ V1 (gpt-5.5, gpt-5.6-luna): the capture's item names its thread, and that file decides. A failed spawn has no file: `cantTell`.
  func testAV1SubAgentsOwnFileDecides() throws {
    let lines = try Fixture.lines("codex/cx9-subagent-rollout.jsonl").compactMap { raw -> Data? in
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
      guard object["cx9"] as? String == "v1" else { return nil }
      return try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["line"]), options: [.sortedKeys])
    }
    let spawned = "00000000-0000-4000-8000-00000000c9ac"
    let launchedAt = Clock.at(0)
    let captured = try XCTUnwrap(CodexRolloutRecordParser.parse(line: lines[3]).at)
    let readAt = captured.addingTimeInterval(3600)
    let running = turns([try Self.started("a", at: captured)])
    let ended = turns([try Self.started("a", at: captured), try Self.completed("a", at: captured.addingTimeInterval(9))])
    XCTAssertEqual(liveness(lines, files: [spawned: running], readAt: readAt, launchedAt: launchedAt), .running)
    XCTAssertEqual(liveness(lines, files: [spawned: ended], readAt: readAt, launchedAt: launchedAt), .none)
    XCTAssertEqual(liveness(lines, files: [:], readAt: readAt, launchedAt: launchedAt), .cantTell)

    let call = try Self.line("response_item", ["type": "function_call", "name": "spawn_agent", "call_id": "call_9"], at: at(1))
    let failed = try Self.item(["type": "CollabAgentToolCall", "id": "call_9", "tool": "spawn_agent", "status": "failed", "receiver_thread_ids": []], at: at(2))
    XCTAssertEqual(liveness([call, failed], files: [:]), .cantTell)
    XCTAssertEqual(liveness([call], files: [:]), .cantTell, "a call with no item: a failed V2 spawn")
  }

  /// ⟲ The 0.164 capture on the stand-in (`rows/m3-resume.py`, redacted): killed with its sub-agent's turn open, then resumed. Nothing ran by
  /// itself after the resume. Then the resumed main's `followup_task` and `send_message`, and the sub-agent's own new turn and its end.
  func testTheCapturedResumeSaysSoAtEachStep() throws {
    let records = try Fixture.lines("codex/m3-0164-subagent-own-rollout.jsonl").map { raw -> (tag: String, line: Data) in
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
      return (try XCTUnwrap(object["m3"] as? String), try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["line"]), options: [.sortedKeys]))
    }
    let main = records.filter { $0.tag == "main" }.map(\.line)
    let own = records.filter { $0.tag == "own" }.map(\.line)
    XCTAssertEqual([main.count, own.count], [11, 3])
    let thread = "00000000-0000-4000-8000-0000000d0001"
    let resumedAt = try XCTUnwrap(CodexRolloutRecordParser.parse(line: main[4]).at).addingTimeInterval(-10)
    let endAt = try XCTUnwrap(CodexRolloutRecordParser.parse(line: own[2]).at)
    func say(_ mainCount: Int, _ ownCount: Int, readAt: Date = endAt.addingTimeInterval(-0.5)) -> CodexSubAgentLiveness {
      liveness(Array(main[..<mainCount]), files: [thread: turns(Array(own[..<ownCount]))], readAt: readAt, launchedAt: resumedAt)
    }
    XCTAssertEqual(say(5, 1), .none, "killed with a turn open, resumed, nothing typed: history")
    XCTAssertEqual(say(7, 1), .cantTell, "followup_task reached it; its file has nothing new yet")
    XCTAssertEqual(say(7, 2), .running, "its new turn")
    XCTAssertEqual(say(9, 2), .running, "send_message while it runs")
    XCTAssertEqual(say(11, 3), .cantTell, "its end, for a moment")
    XCTAssertEqual(say(11, 3, readAt: endAt.addingTimeInterval(CodexSubAgentLedger.endSettleSeconds)), .none)
    // The launch before the kill: its open turn is this launch's, so it runs.
    XCTAssertEqual(liveness(Array(main[..<4]), files: [thread: turns(Array(own[..<1]))], readAt: resumedAt, launchedAt: Clock.at(0)), .running)
  }

  // MARK: History

  /// ⟲ A session killed with a sub-agent running: a Relaunch starts with nothing running. Nor does a failed spawn or an unreadable record of then hold it.
  func testHistoryFromBeforeThisLaunchIsNotRunning() throws {
    let main = [try Self.activity("started", at: at(-100))]
    XCTAssertEqual(liveness(main, files: [Self.child: turns([try Self.started("a", at: at(-90))])]), .none)
    let call = try Self.line("response_item", ["type": "function_call", "name": "spawn_agent", "call_id": "call_9"], at: at(-50))
    XCTAssertEqual(liveness([call], files: [:]), .none)
    XCTAssertEqual(liveness([try Self.item(["type": "SubAgentActivity", "id": "x", "kind": "paused"], at: at(-50))], files: [:]), .none)
    XCTAssertEqual(liveness([try Self.activity("interacted", id: "call_2", at: at(-50))], files: [Self.child: turns([try Self.started("a", at: at(-90))])]), .none)
  }

  /// ⟲ Unless Codex really restarts it: a new start in its file is running. A missing file of then still holds, and a record of this launch counts.
  func testARestartAfterTheLaunchShowsInItsFile() throws {
    let main = [try Self.activity("started", at: at(-100))]
    let lines = [try Self.started("a", at: at(-90)), try Self.started("b", at: at(3))]
    XCTAssertEqual(liveness(main, files: [Self.child: turns(lines)]), .running)
    XCTAssertEqual(liveness(main, files: [Self.child: .missing]), .cantTell)
    let wokenNow = main + [try Self.activity("interacted", id: "call_2", at: at(5))]
    XCTAssertEqual(liveness(wokenNow, files: [Self.child: turns([try Self.started("a", at: at(-90))])]), .cantTell)
    let unstamped = main + [try Self.item(["type": "SubAgentActivity", "id": "x", "kind": "paused"], at: nil)]
    XCTAssertEqual(liveness(unstamped, files: [Self.child: turns([try Self.started("a", at: at(-90))])]), .cantTell)
  }

  /// ⟲ A scan and the tail read the same lines in either order: a record read twice changes nothing.
  func testTheScanAndTheTailMergeInEitherOrder() throws {
    let call = try Self.line("response_item", ["type": "function_call", "name": "spawn_agent", "call_id": "call_1"], at: at(1))
    let both = ledger([call, try Self.activity("started", at: at(2)), try Self.activity("completed", id: "done", at: at(5))])
    let tail = ledger([try Self.activity("completed", id: "done", at: at(5))])
    let file = [Self.child: turns([try Self.started("a", at: at(2)), try Self.completed("a", at: at(5))])]
    for merged in [tail.merged(with: both), both.merged(with: tail), both.merged(with: both)] {
      XCTAssertEqual(merged.liveness(launchedAt: Self.launch, files: file, readAt: at(3600)), .none)
    }
    let late = ledger([call]).merged(with: both)
    XCTAssertEqual(late.liveness(launchedAt: Self.launch, files: file, readAt: at(3600)), .none)
  }

  /// ⟲ The CX7a review's gap (mutant "the scan overwrites the tail"): what the tail read before the scan ended stays known.
  func testTheScanNeverOverwritesTheTail() throws {
    var watch = CodexThreadWatch(launchedAt: Self.launch).following("/private/tmp/rollout.jsonl")
    watch = watch.notingSubAgent(.started(thread: Self.child), at: at(1))
    watch = watch.withHistory(ofFollow: watch.follow, subAgents: CodexSubAgentLedger())
    XCTAssertEqual(watch.subAgentThreads.map(\.id), [Self.child])
    XCTAssertEqual(watch.subAgentLiveness, .cantTell)
  }

  /// ⟲ History the scan can't read holds, whatever the time.
  func testAHistoryCorcCantReadHolds() {
    XCTAssertEqual(CodexSubAgentLedger.unreadable.liveness(launchedAt: Self.launch, files: [:], readAt: at(9)), .cantTell)
  }

  // MARK: The files on disk

  private struct Home {
    let folder: TempFolder
    let rollout: String
    let day: String
  }

  private static let mainID = "00000000-0000-4000-8000-00000000c9a0"

  private func home(at date: Date = Clock.at(1000)) throws -> Home {
    let folder = try TempFolder()
    folders.append(folder)
    let day = "sessions/" + CodexSubAgentFilesTail.days(around: date)[0]
    try FileManager.default.createDirectory(atPath: folder.path(day), withIntermediateDirectories: true)
    try folder.write("\(day)/rollout-2026-11-03T10-00-00-\(Self.mainID).jsonl", "")
    return Home(folder: folder, rollout: folder.path("\(day)/rollout-2026-11-03T10-00-00-\(Self.mainID).jsonl"), day: day)
  }

  private static func body(_ lines: [Data]) -> String {
    lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined()
  }

  /// ⟲ Found by its id in the sessions folder, read on as it grows. Nothing there, then there: `missing` until the next search.
  func testAFileIsFoundByItsIDAndReadOnAsItGrows() throws {
    let home = try home()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    var tail = CodexSubAgentFilesTail()
    let open = CodexThreadFiles.openOnDisk
    func look() -> CodexSubAgentFileRead? { tail.look(at: [ref], rollout: home.rollout, open: open, list: CodexThreadFiles.listOnDisk).reads[Self.child] }
    XCTAssertEqual(look(), .missing)
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2))]))
    for _ in 0..<CodexSubAgentFilesTail.looksBetweenSearches { XCTAssertEqual(look(), .missing) }
    XCTAssertEqual(look(), turns([try Self.started("a", at: at(2))]))
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))]))
    XCTAssertEqual(look(), turns([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))]))
  }

  /// ⟲ A line still being written is `reading`, and it counts once its newline comes. A file that shrank is read again. A file gone holds.
  func testAPartLineARewriteAndAFileGone() throws {
    let home = try home()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    let whole = Self.body([try Self.started("a", at: at(2))])
    try home.folder.write(name, String(whole.dropLast(10)))
    var tail = CodexSubAgentFilesTail()
    func look() -> CodexSubAgentFileRead? { tail.look(at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk).reads[Self.child] }
    XCTAssertEqual(look(), .reading(CodexSubAgentTurns()))
    try home.folder.write(name, whole)
    XCTAssertEqual(look(), turns([try Self.started("a", at: at(2))]))
    try home.folder.write(name, "")
    XCTAssertEqual(look(), turns([]))
    try FileManager.default.removeItem(atPath: home.folder.path(name))
    XCTAssertEqual(look(), .missing)
  }

  /// ⟲ Mutant "half a line after an open turn passes Deliver Now" (review-m3 F1): a known open turn of this launch runs while its file is still being read or a read failed, so Deliver
  /// Now can't pass it. An end among what was read, or a turn from before this launch, can't say so yet: `cantTell`.
  func testAFileMidReadStillSaysItsOpenTurnRuns() throws {
    let main = [try Self.activity("started", at: at(1))]
    let open = [try Self.started("a", at: at(2))]
    guard case .read(let opened) = turns(open), case .read(let ended) = turns(open + [try Self.completed("a", at: at(3))]),
      case .read(let old) = turns([try Self.started("z", at: at(-90))])
    else { return XCTFail("turns") }
    for read in [CodexSubAgentFileRead.reading(opened), .failed(opened)] {
      XCTAssertEqual(liveness(main, files: [Self.child: read]), .running, "\(read)")
    }
    for read in [CodexSubAgentFileRead.reading(ended), .failed(ended), .reading(old), .failed(old)] {
      XCTAssertEqual(liveness(main, files: [Self.child: read]), .cantTell, "\(read)")
    }
    let home = try home()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    let whole = Self.body(open) + String(Self.body([try Self.completed("a", at: at(3))]).dropLast(12))
    try home.folder.write(name, whole)
    var tail = CodexSubAgentFilesTail()
    let report = tail.look(at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk)
    XCTAssertEqual(report.reads[Self.child], .reading(opened), "half a line after the open turn")
    XCTAssertEqual(liveness(main, files: report.reads), .running)
  }

  /// ⟲ Mutant "`hasDoubt` ignored" (review-m3 K3): a broken or too-long line after an end may have been a `task_started`. That reads `cantTell`, never ended, until the next turn record.
  func testADoubtAfterAnEndHolds() throws {
    let main = [try Self.activity("started", at: at(1))]
    let lines = [try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))]
    guard case .read(let ended) = turns(lines) else { return XCTFail("turns") }
    XCTAssertEqual(liveness(main, files: [Self.child: .read(ended)]), .none)
    let broken = ended.noting(CodexRolloutRecordParser.parse(line: Data("not json".utf8)))
    XCTAssertEqual(liveness(main, files: [Self.child: .read(broken)]), .cantTell)
    XCTAssertEqual(liveness(main, files: [Self.child: .read(ended.doubting())]), .cantTell)
    let next = broken.noting(CodexRolloutRecordParser.parse(line: try Self.started("b", at: at(9))))
    XCTAssertEqual(liveness(main, files: [Self.child: .read(next)]), .running)

    // The whole read: an end, then a line too long to decode.
    let home = try home()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    try home.folder.write("\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl", Self.body(lines) + String(repeating: "x", count: 500) + "\n")
    var tail = CodexSubAgentFilesTail()
    var reads: [String: CodexSubAgentFileRead] = [:]
    for _ in 0..<5 {
      reads = tail.look(
        at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk, readBytes: 300, maximumLineBytes: 200
      ).reads
    }
    XCTAssertEqual(liveness(main, files: reads), .cantTell)
  }

  /// ⟲ Mutant "the second file ignored" (review-m3 F4): a thread reverted goes on in `rollout-<time>-<id>_<rollout id>.jsonl`, with the first file left ended. Found at the next search,
  /// at any time after the first file was, and its open turn runs. The newest wins, and the search stays bounded per look.
  func testAThreadRevertedGoesOnInItsSecondFile() throws {
    let home = try home()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    let main = [try Self.activity("started", at: at(1))]
    try home.folder.write(
      "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl", Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))]))
    var tail = CodexSubAgentFilesTail()
    func look(_ now: Date = Clock.at(1000)) -> [String: CodexSubAgentFileRead] {
      tail.look(at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk, now: now).reads
    }
    XCTAssertEqual(liveness(main, files: look()), .none)
    try home.folder.write("\(home.day)/rollout-2026-11-03T10-05-00-\(Self.child)_0193aaaa-0000-7000-8000-000000000001.jsonl", Self.body([try Self.started("b", at: at(20))]))
    for _ in 0..<CodexSubAgentFilesTail.looksBetweenSearches { XCTAssertEqual(liveness(main, files: look()), .none, "until the next search") }
    XCTAssertEqual(liveness(main, files: look()), .running)
    let older = "\(home.day)/rollout-2026-11-03T10-04-00-\(Self.child)_0193aaaa-0000-7000-8000-000000000002.jsonl"
    try home.folder.write(older, Self.body([try Self.started("c", at: at(10)), try Self.completed("c", at: at(11))]))
    for _ in 0...CodexSubAgentFilesTail.looksBetweenSearches { XCTAssertEqual(liveness(main, files: look()), .running, "the newest wins") }

    // Today's folder: a second file made days after the first record.
    let later = Clock.at(1000).addingTimeInterval(5 * 86_400)
    let today = "sessions/" + CodexSubAgentFilesTail.days(around: later)[0]
    try FileManager.default.createDirectory(atPath: home.folder.path(today), withIntermediateDirectories: true)
    try home.folder.write("\(today)/rollout-2099-01-01T10-00-00-\(Self.other)_0193aaaa-0000-7000-8000-000000000003.jsonl", "")
    XCTAssertTrue(
      CodexSubAgentFilesTail.path(of: CodexSubAgentRef(id: Self.other, firstAt: Clock.at(1000)), rollout: home.rollout, list: CodexThreadFiles.listOnDisk, now: later)?
        .contains(today) == true)

    // Bounded: many due at once, only `searchesPerLook` searches, each folder listed once in a look.
    let counter = Counter()
    let refs = (0..<20).map { CodexSubAgentRef(id: String(format: "00000000-0000-4000-8000-0000000e%04x", $0), firstAt: nil) }
    var many = CodexSubAgentFilesTail()
    let report = many.look(
      at: refs, rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: { folder in counter.add(); return CodexThreadFiles.listOnDisk(folder) }, now: Clock.at(1000))
    XCTAssertEqual(report.reads.count, 20)
    XCTAssertLessThanOrEqual(counter.count, 2, "each folder once")
  }

  /// ⟲ A file that can't be opened, or reads short, is a failure. Bytes past a look's budget read as `reading`: no look reads a huge file whole.
  func testAFailedOpenAShortReadAndTheBudget() throws {
    let home = try home()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    let name = "rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    let list: @Sendable (String) -> [String]? = { _ in [name] }
    var failing = CodexSubAgentFilesTail()
    XCTAssertEqual(failing.look(at: [ref], rollout: home.rollout, open: { _ in .failed }, list: list).reads[Self.child], .failed(CodexSubAgentTurns()))
    var short = CodexSubAgentFilesTail()
    let shortFile = StubFile(size: 100, returned: 3)
    XCTAssertEqual(short.look(at: [ref], rollout: home.rollout, open: { _ in .opened(shortFile) }, list: list).reads[Self.child], .failed(CodexSubAgentTurns()))

    let body = Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))])
    try home.folder.write("\(home.day)/\(name)", body)
    var bounded = CodexSubAgentFilesTail()
    let step = 50
    var reads: [CodexSubAgentFileRead?] = []
    for _ in 0..<(body.utf8.count / step + 2) {
      reads.append(bounded.look(at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk, readBytes: step).reads[Self.child])
    }
    XCTAssertEqual(reads.first, .reading(CodexSubAgentTurns()))
    XCTAssertEqual(reads.last, turns([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))]))
  }

  /// ⟲ A line too long to decode is a doubt until the next turn record: it may have been one. Past the file limit, a sub-agent stays unread, and holds.
  func testALongLineAndTooManyFiles() throws {
    let home = try home()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    let long = String(repeating: "x", count: 500) + "\n"
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2))]) + long)
    var tail = CodexSubAgentFilesTail()
    func look() -> CodexSubAgentFileRead? {
      tail.look(at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk, readBytes: 300, maximumLineBytes: 200).reads[Self.child]
    }
    var last = look()
    for _ in 0..<4 { last = look() }
    guard case .read(let doubted)? = last else { return XCTFail("\(String(describing: last))") }
    XCTAssertTrue(doubted.hasDoubt)
    let main = [try Self.activity("started", at: at(1))]
    XCTAssertEqual(liveness(main, files: [Self.child: .read(doubted)]), .running, "a known open turn still runs")

    var capped = CodexSubAgentFilesTail()
    let report = capped.look(
      at: [ref, CodexSubAgentRef(id: Self.other, firstAt: nil)], rollout: home.rollout, open: CodexThreadFiles.openOnDisk,
      list: CodexThreadFiles.listOnDisk, maximumFiles: 1)
    XCTAssertNil(report.reads[Self.other])
  }

  /// ⟲ Nested sub-agents (review F2): a child's own file names its child, and that file then decides, so a finished child with a running grandchild holds.
  func testANestedSubAgentIsFoundInItsParentsFile() throws {
    let home = try home()
    let child = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    try home.folder.write(
      child,
      Self.body([try Self.started("a", at: at(2)), try Self.activity("started", Self.other, at: at(3)), try Self.completed("a", at: at(5))]))
    try home.folder.write("\(home.day)/rollout-2026-11-03T10-00-02-\(Self.other).jsonl", Self.body([try Self.started("b", at: at(4))]))
    var watch = CodexThreadWatch(launchedAt: Self.launch).following(home.rollout)
    watch = watch.withHistory(ofFollow: watch.follow, subAgents: ledger([try Self.activity("started", at: at(1))]))
    var tail = CodexSubAgentFilesTail()
    for _ in 0..<2 {
      let report = tail.look(at: watch.subAgentThreads, rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk)
      watch = watch.withSubAgentFiles(report, at: at(3600))
    }
    XCTAssertEqual(watch.subAgentThreads.map(\.id), [Self.child, Self.other])
    XCTAssertEqual(watch.subAgentLiveness, .running)
  }

  // MARK: The pane

  private func configuration(spool: String) -> AgentPaneSignals.Configuration {
    .init(
      agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: spool, launchedAt: Self.launch,
      launchVersion: "0.164.0", expectsStatusLine: false)
  }

  // MARK: Thirty quiet minutes (Chase, 2026-11-05: "Let go after 30 quiet min")

  private final class MovingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
  }

  private static let quiet = CodexSubAgentDoubt.quietSeconds

  /// A real pane whose rollout names a sub-agent, its file `name` in `home` not there yet: Corc can't tell of it.
  private func paneWithADoubt(clock: MovingClock, asleep: MovingClock? = nil, terminal: inout FakeTerminal?) throws -> (AgentPaneMonitor, Home, String) {
    let home = try home()
    let spool = home.folder.path("signals.jsonl")
    try home.folder.write("signals.jsonl", "")
    try Data(Self.body([try Self.activity("started", at: at(1))]).utf8).write(to: URL(fileURLWithPath: home.rollout))
    let made = FakeTerminal(spoolPath: spool)
    terminal = made
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration(spool: spool), source: made,
      spool: SharedSpool(path: spool, rolledPath: home.folder.path("signals.1.jsonl"), capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { clock.now }, sleptSeconds: { asleep?.now.timeIntervalSince1970 ?? 0 })
    monitor.followCLIFile(home.rollout)
    monitor.waitForCodexThreadReads()
    settle(monitor)
    XCTAssertEqual(monitor.current.signals.codexThread.subAgentLiveness, .cantTell)
    return (monitor, home, "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl")
  }

  /// One way the App reads the doubt, asked first after a wake. Each is its own path in the monitor.
  private static let doubtReads: [(name: String, isLetGo: @Sendable (AgentPaneMonitor, Date) async -> Bool)] = [
    ("the monitor's own word", { monitor, _ in monitor.isCodexSubAgentDoubtLetGo }),
    ("a poll", { monitor, now in monitor.poll().signals.machine.isCodexSubAgentDoubtLetGo(now: now) }),
    ("a write's drain", { monitor, _ in
      let drain = await monitor.drainForWrite()
      return drain.signals.machine.isCodexSubAgentDoubtLetGo(now: drain.now)
    }),
    ("the state as it stands", { monitor, now in monitor.current.signals.machine.isCodexSubAgentDoubtLetGo(now: now) }),
  ]

  /// ⟲ Mutants "sleep counts as quiet", and each read that doesn't look for it first (Chase, 2026-11-05: sleep is not quiet). No activity, 8 hours asleep, wake: the doubt holds at wake and at wake + 29 minutes, and lets go at wake + 30, whichever way it is read first.
  func testWakingStartsTheThirtyMinutesAgain() async throws {
    for read in Self.doubtReads {
      let clock = MovingClock(Clock.at(2000))
      let asleep = MovingClock(Clock.at(0))
      var terminal: FakeTerminal?
      let (monitor, _, _) = try paneWithADoubt(clock: clock, asleep: asleep, terminal: &terminal)
      clock.advance(8 * 3600)
      asleep.advance(8 * 3600)
      let atWake = await read.isLetGo(monitor, clock.now)
      XCTAssertFalse(atWake, "\(read.name): at wake")
      clock.advance(29 * 60)
      let at29 = await read.isLetGo(monitor, clock.now)
      XCTAssertFalse(at29, "\(read.name): wake + 29 minutes")
      clock.advance(60)
      let at30 = await read.isLetGo(monitor, clock.now)
      XCTAssertTrue(at30, "\(read.name): wake + 30 minutes")
    }
  }

  /// ⟲ The hold itself, on a write's own drain: a message holds through the wake, and goes at wake + 30.
  func testAWritesVerdictHoldsThroughTheWake() async throws {
    let clock = MovingClock(Clock.at(2000))
    let asleep = MovingClock(Clock.at(0))
    var terminal: FakeTerminal?
    let (monitor, _, _) = try paneWithADoubt(clock: clock, asleep: asleep, terminal: &terminal)
    func holds() async -> [InjectionHold] {
      let drain = await monitor.drainForWrite()
      let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), codexScreen: .mainConversation)
      return drain.signals.machine.injectionVerdict(for: .message, checkpoint: .beforePaste, now: drain.now, context: context).holds
    }
    clock.advance(8 * 3600)
    asleep.advance(8 * 3600)
    let atWake = await holds()
    XCTAssertTrue(atWake.contains(.codexSubAgentUnclear), "\(atWake)")
    clock.advance(30 * 60 - 1)
    let justShort = await holds()
    XCTAssertTrue(justShort.contains(.codexSubAgentUnclear), "\(justShort)")
    clock.advance(1)
    let at30 = await holds()
    XCTAssertFalse(at30.contains(.codexSubAgentUnclear), "\(at30)")
  }

  /// ⟲ Mutant "the awake time adds up": waking starts the 30 minutes again, whatever came before it. 29 quiet minutes, a sleep, and one more minute isn't 30. A doubt Corc had let go of holds again too.
  func testWakingStartsThemOverAndADoubtLetGoHoldsAgain() throws {
    let clock = MovingClock(Clock.at(2000))
    let asleep = MovingClock(Clock.at(0))
    var terminal: FakeTerminal?
    let (monitor, _, _) = try paneWithADoubt(clock: clock, asleep: asleep, terminal: &terminal)
    clock.advance(29 * 60)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo)
    clock.advance(3600)
    asleep.advance(3600)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo)
    clock.advance(60)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "one minute after the wake")
    clock.advance(Self.quiet - 60)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo, "let go")
    clock.advance(3600)
    asleep.advance(3600)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "another sleep, and it holds again")
  }

  /// ⟲ Mutant "any gap is sleep". App Nap stretches a tick and the Mac stays awake: that's quiet. A sleep under a minute needn't count.
  func testAppNapAndAShortSleepDoNotCount() throws {
    let clock = MovingClock(Clock.at(2000))
    let asleep = MovingClock(Clock.at(0))
    var terminal: FakeTerminal?
    let (monitor, _, _) = try paneWithADoubt(clock: clock, asleep: asleep, terminal: &terminal)
    clock.advance(Self.quiet - 59)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo)
    clock.advance(59)
    asleep.advance(59)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)
  }

  /// ⟲ Mutant "the wall clock alone": on an awake Mac the real reading holds still while the time goes by, and that is all a sleep has to move.
  func testTheRealSleepReadingHoldsStillOnAnAwakeMac() {
    let first = CodexSubAgentDoubt.sleptSeconds()
    Thread.sleep(forTimeInterval: 0.6)
    XCTAssertEqual(CodexSubAgentDoubt.sleptSeconds(), first, accuracy: 0.3)
  }

  private func settle(_ monitor: AgentPaneMonitor) {
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
  }

  /// A file with no turn in it yet, so each read of it stays `cantTell` for the whole test.
  private static let filler = #"{"type":"response_item","payload":{"type":"reasoning"}}"# + "\n"

  /// ⟲ Mutants "the main rollout counts for nothing", "a sub-agent's file counts for nothing", "a key counts for nothing": each starts the 30 minutes again, and the doubt holds again. Real files, an injected clock.
  /// What's in the file doesn't matter: a line with no turn record in it is a change too.
  func testEachKindOfActivityStartsTheThirtyMinutesAgain() throws {
    let clock = MovingClock(Clock.at(2000))
    var terminal: FakeTerminal?
    let (monitor, home, name) = try paneWithADoubt(clock: clock, terminal: &terminal)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "the record it just read")
    clock.advance(Self.quiet - 1)
    settle(monitor)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "one second short")
    clock.advance(1)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo, "30 quiet minutes")

    // A sub-agent's file appears.
    try home.folder.write(name, Self.filler)
    clock.advance(1)
    for _ in 0...CodexSubAgentFilesTail.looksBetweenSearches { settle(monitor) }
    XCTAssertEqual(monitor.current.signals.codexThread.subAgentLiveness, .cantTell)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "its file appeared")
    clock.advance(Self.quiet)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)

    // It grows, by a line that says nothing of a turn.
    try home.folder.append(name, Self.filler)
    clock.advance(1)
    settle(monitor)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "its file grew")
    clock.advance(Self.quiet)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)

    // A record in the main rollout.
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: home.rollout))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((String(decoding: try Self.line("event_msg", ["type": "agent_reasoning"], at: nil), as: UTF8.self) + "\n").utf8))
    try handle.close()
    clock.advance(1)
    settle(monitor)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "a record in the main rollout")
    clock.advance(Self.quiet)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)

    // An owner's key.
    clock.advance(1)
    monitor.recordUserInput(isSubmitKey: false)
    XCTAssertFalse(monitor.isCodexSubAgentDoubtLetGo, "an owner's key")
    clock.advance(Self.quiet)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)
  }

  /// ⟲ Pins the ruling: PTY frames are not activity. An idle TUI can repaint for good, and that must not hold the doubt.
  func testAFrameIsNotActivity() throws {
    let clock = MovingClock(Clock.at(2000))
    var terminal: FakeTerminal?
    let (monitor, _, _) = try paneWithADoubt(clock: clock, terminal: &terminal)
    clock.advance(Self.quiet - 10)
    settle(monitor)
    terminal?.print("a repaint", at: clock.now)
    settle(monitor)
    clock.advance(10)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)
  }

  /// ⟲ Mutant "the time counts from nothing": a session with no record since its launch counts from the launch. A resumed one's doubt may have no new record at all (F6 in the M3 evidence).
  func testTheTimeCountsFromTheLaunch() {
    let launched = AgentPaneSignals(configuration(spool: "/private/tmp/no-such-spool-\(UUID().uuidString)"))
    let doubt = launched.machine.seeingCodexSubAgents(.cantTell)
    XCTAssertFalse(doubt.isCodexSubAgentDoubtLetGo(now: Self.launch.addingTimeInterval(Self.quiet - 1)))
    XCTAssertTrue(doubt.isCodexSubAgentDoubtLetGo(now: Self.launch.addingTimeInterval(Self.quiet)))
  }

  /// ⟲ Mutant "the ask stays": a doubt Corc let go of asks nothing, and with new activity its minute starts again.
  func testALetGoDoubtAsksNothing() throws {
    let clock = MovingClock(Clock.at(2000))
    var terminal: FakeTerminal?
    let (monitor, _, _) = try paneWithADoubt(clock: clock, terminal: &terminal)
    clock.advance(CodexSubAgentAskGate.askAfterSeconds)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentAskDue, "a minute in, it asks")
    clock.advance(Self.quiet)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentDoubtLetGo)
    XCTAssertFalse(monitor.isCodexSubAgentAskDue)
    monitor.recordUserInput(isSubmitKey: false)
    settle(monitor)
    XCTAssertFalse(monitor.isCodexSubAgentAskDue, "its minute starts again")
    clock.advance(CodexSubAgentAskGate.askAfterSeconds)
    settle(monitor)
    XCTAssertTrue(monitor.isCodexSubAgentAskDue)
  }

  /// ⟲ Chase's ruling of 11-03, pinned: an open turn of this launch reads `running`, however long it stands, and `running` is never passed.
  func testAnOpenTurnStaysRunningAndIsNeverPassed() throws {
    let main = [try Self.activity("started", at: at(1))]
    let open = turns([try Self.started("a", at: at(2))])
    let longAfter = at(100 * 3600)
    XCTAssertEqual(liveness(main, files: [Self.child: open], readAt: longAfter), .running)
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).notingCodexActivity(at: at(2))
    for held in [CodexSubAgentLiveness.running, .checking] {
      let seen = machine.seeingCodexSubAgents(held)
      XCTAssertFalse(seen.isCodexSubAgentDoubtLetGo(now: longAfter), "\(held)")
    }
  }

  /// ⟲ The tail says what changed: bytes, not turns. A look with nothing new says nothing.
  func testATailLookSaysWhetherAFileChanged() throws {
    let home = try home()
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    try home.folder.write(name, Self.filler)
    var tail = CodexSubAgentFilesTail()
    let ref = CodexSubAgentRef(id: Self.child, firstAt: at(1))
    let look = { tail.look(at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk).hasChanged }
    XCTAssertTrue(look(), "found")
    XCTAssertFalse(look(), "nothing new")
    try home.folder.append(name, Self.filler)
    XCTAssertTrue(look(), "a line that says nothing of a turn")
    XCTAssertFalse(look())
  }

  /// ⟲ The whole path on real files, with the clock past the settle: a poll reads the own file and it runs; its end, read by a poll, lets go.
  /// A drain for a write looks again and waits for it, so a restart a sibling made just now holds that write. Mutant: the drain doesn't look.
  func testThePanesPollAndItsDrainReadTheOwnFile() async throws {
    let home = try home()
    let spool = home.folder.path("signals.jsonl")
    try home.folder.write("signals.jsonl", "")
    try Data(Self.body([try Self.activity("started", at: at(1))]).utf8).write(to: URL(fileURLWithPath: home.rollout))
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2))]))
    let terminal = FakeTerminal(spoolPath: spool)
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration(spool: spool), source: terminal,
      spool: SharedSpool(path: spool, rolledPath: home.folder.path("signals.1.jsonl"), capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { Clock.at(5000) })
    monitor.followCLIFile(home.rollout)
    monitor.waitForCodexThreadReads()
    XCTAssertEqual(monitor.current.signals.codexThread.subAgentLiveness, .cantTell, "nothing read of its own file yet")
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    XCTAssertEqual(monitor.current.signals.codexThread.subAgentLiveness, .running)
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))]))
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    XCTAssertEqual(monitor.current.signals.codexThread.subAgentLiveness, .none)
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3)), try Self.started("b", at: at(9))]))
    let drained = await monitor.drainForWrite()
    XCTAssertEqual(drained.signals.codexThread.subAgentLiveness, .running)
  }

  /// ⟲ Review-m3 F2, F3: typing off, a poll reads no sub-agent's file, what it had read no longer stands, and no ask comes. Typing on, the reads go on, the hold is right, and the ask's
  /// wait starts over. A write's own drain reads fresh either way. Mutants: the poll reads with typing off; the ask with typing off; a stale read standing.
  func testTypingOffReadsNothingAndAsksNothing() async throws {
    let home = try home()
    let spool = home.folder.path("signals.jsonl")
    try home.folder.write("signals.jsonl", "")
    try Data(Self.body([try Self.activity("started", at: at(1))]).utf8).write(to: URL(fileURLWithPath: home.rollout))
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3))]))
    let opened = Counter()
    let child = Self.child
    let files = CodexThreadFiles(open: { path in
      if path.contains(child) { opened.add() }
      return CodexThreadFiles.openOnDisk(path)
    })
    let time = TimeBox(Clock.at(5000))
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration(spool: spool), source: FakeTerminal(spoolPath: spool),
      spool: SharedSpool(path: spool, rolledPath: home.folder.path("signals.1.jsonl"), capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { time.now }, codexFiles: files)
    monitor.followCLIFile(home.rollout)
    monitor.waitForCodexThreadReads()
    func poll(_ reads: Bool) {
      _ = monitor.poll(readsCodexSubAgents: reads)
      monitor.waitForCodexThreadReads()
    }
    func says() -> CodexSubAgentLiveness { monitor.current.signals.codexThread.subAgentLiveness }

    poll(true)
    XCTAssertEqual(says(), .none)
    let before = opened.count
    poll(false)
    XCTAssertEqual(says(), .cantTell, "what was read no longer stands")
    for _ in 0..<5 {
      time.advance(CodexSubAgentAskGate.askAfterSeconds)
      poll(false)
    }
    XCTAssertEqual(opened.count, before, "no read with typing off")
    XCTAssertFalse(monitor.isCodexSubAgentAskDue, "no ask with typing off")

    // It restarted while typing was off. A write's own drain reads fresh, typing off or on.
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3)), try Self.started("b", at: at(9))]))
    let drained = await monitor.drainForWrite()
    XCTAssertEqual(drained.signals.codexThread.subAgentLiveness, .running)
    XCTAssertGreaterThan(opened.count, before)

    // Typing on: the reads go on from where they stopped, and the ask's wait starts over.
    poll(false)
    let off = opened.count
    poll(true)
    XCTAssertGreaterThan(opened.count, off)
    XCTAssertEqual(says(), .running)
    try home.folder.write(name, Self.body([try Self.started("a", at: at(2)), try Self.completed("a", at: at(3)), try Self.started("b", at: at(9)), try Self.completed("b", at: at(10))]))
    poll(true)
    XCTAssertEqual(says(), .none)
    XCTAssertFalse(monitor.isCodexSubAgentAskDue)
  }

  /// A look over a big file: what it costs, printed for the report. Budget, not a promise: a look past 500 ms over 4 MB is broken.
  func testALookIsBoundedAndCheap() throws {
    let home = try home()
    let name = "\(home.day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl"
    let filler = String(repeating: "y", count: 2000)
    let line = "{\"timestamp\":\"2026-11-03T10:00:00.000Z\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"text\":\"\(filler)\"}}\n"
    try home.folder.write(name, String(repeating: line, count: 16 * 1024))
    let ref = CodexSubAgentRef(id: Self.child, firstAt: Clock.at(1000))
    var tail = CodexSubAgentFilesTail()
    func look() -> CodexSubAgentFileRead? { tail.look(at: [ref], rollout: home.rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk).reads[Self.child] }
    let started = Date()
    XCTAssertEqual(look(), .reading(CodexSubAgentTurns()))
    let chunk = Date().timeIntervalSince(started)
    var reads = 1
    while look() == .reading(CodexSubAgentTurns()), reads < 100 { reads += 1 }
    let idleStart = Date()
    for _ in 0..<1000 { _ = look() }
    let idle = Date().timeIntervalSince(idleStart) / 1000
    print("M3 cost: 4 MB look \(chunk * 1000) ms; caught-up look \(idle * 1_000_000) us per file; looks to finish \(reads)")
    XCTAssertLessThan(chunk, 0.5)
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  var count: Int { lock.withLock { value } }
  func add() { lock.withLock { value += 1 } }
}

private final class TimeBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Date
  init(_ start: Date) { value = start }
  var now: Date { lock.withLock { value } }
  func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

private final class StubFile: CodexFileReading, @unchecked Sendable {
  let fileSize: UInt64
  let returned: Int

  init(size: UInt64, returned: Int) {
    fileSize = size
    self.returned = returned
  }

  func size() throws -> UInt64 { fileSize }
  func read(at offset: UInt64, count: Int) throws -> Data { Data(repeating: 0x41, count: returned) }
}
