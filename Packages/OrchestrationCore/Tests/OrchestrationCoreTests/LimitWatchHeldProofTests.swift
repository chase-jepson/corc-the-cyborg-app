import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import XCTest
@testable import OrchestrationCore

/// lane-cl3c (review-cl3b SHOULD-1 pair): a Claude prompt that looks typed holds its Enter until its transcript
/// record says who started its turn (V1j delta 1), so the owner's proof comes with that record, ~0.1 s (at most
/// `AgentPaneSignals.originWaitSeconds`) after the turn start — often in a later drain. The watch matches that
/// proof to the start by its prompt id and stamp: an owner's prompt at a usage limit still ends the wait at its
/// START, as when the proof came with it; a cron fire never does. Driven through a real pane's fold.
final class LimitWatchHeldProofTests: XCTestCase {
  private typealias Harness = LimitWatchHarness
  private var folders: [URL] = []

  override func tearDown() {
    folders.forEach { try? FileManager.default.removeItem(at: $0) }
    folders = []
    super.tearDown()
  }

  private struct Pane {
    let spool: URL
    let transcript: URL
    var signals: AgentPaneSignals
  }

  private static func stamp(_ date: Date) -> String {
    date.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }

  private func append(_ text: String, to file: URL) throws {
    if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
    try handle.close()
  }

  private func hook(_ pane: Pane, _ event: String, at date: Date, _ fields: [String: Any]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    stdin["transcript_path"] = pane.transcript.path
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: "agent-held", generation: 1, at: date)
    try append(String(decoding: line, as: UTF8.self), to: pane.spool)
    // Claude writes `turn_duration` after a turn's final `Stop`: the word that the turn ended (V1l R1).
    if event == "Stop" {
      try record(pane, ["type": "system", "subtype": "turn_duration", "isMeta": false, "timestamp": Self.stamp(date)])
    }
  }

  private func record(_ pane: Pane, _ record: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    try append(String(decoding: data, as: UTF8.self) + "\n", to: pane.transcript)
  }

  /// A typed prompt's record (V1j's live shape).
  private func typedRecord(_ id: String, at date: Date, text: String) -> [String: Any] {
    [
      "type": "user", "promptId": id, "promptSource": "typed", "origin": ["kind": "human"], "turnOrigin": "human",
      "timestamp": Self.stamp(date), "message": ["role": "user", "content": text],
    ]
  }

  /// A cron fire's record (V1j's live shape: `isMeta`, `promptSource` "system", `turnOrigin` "scheduled").
  private func cronRecord(_ id: String, at date: Date, text: String) -> [String: Any] {
    [
      "type": "user", "promptId": id, "promptSource": "system", "isMeta": true, "turnOrigin": "scheduled",
      "timestamp": Self.stamp(date), "message": ["role": "user", "content": text],
    ]
  }

  /// The transcript's limit record of a turn that failed on the 5-hour window.
  private func limitRecord(at date: Date) -> [String: Any] {
    [
      "type": "assistant", "isApiErrorMessage": true, "error": "rate_limit", "apiError": "usage_limit_reached",
      "apiErrorParams": ["rate_limit_info": ["resetsAt": Harness.resetAt.timeIntervalSince1970, "rateLimitType": "five_hour"]],
      "timestamp": Self.stamp(date),
      "message": ["role": "assistant", "content": [["type": "text", "text": "You've hit your session limit"]]],
    ]
  }

  /// A pane that ran one turn, then hit its 5-hour limit at `hitAt`. The watch waits.
  private func limitedPane(_ harness: Harness) throws -> Pane {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-held-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let start = Harness.hitAt.addingTimeInterval(-60)
    var pane = Pane(
      spool: folder.appendingPathComponent("signals.jsonl"), transcript: folder.appendingPathComponent("transcript.jsonl"),
      signals: AgentPaneSignals(
        .init(
          agent: "agent-held", generation: 1, subscription: .claudePersonal,
          spoolPath: folder.appendingPathComponent("signals.jsonl").path, launchedAt: start, launchVersion: "2.1.296",
          expectsStatusLine: false)))
    try hook(pane, "SessionStart", at: start.addingTimeInterval(1), ["source": "startup"])
    try hook(pane, "UserPromptSubmit", at: start.addingTimeInterval(10), ["prompt_id": "p1", "prompt": "first"])
    try hook(pane, "Stop", at: start.addingTimeInterval(15), ["prompt_id": "p1", "last_assistant_message": "ok"])
    try hook(pane, "UserPromptSubmit", at: Harness.hitAt.addingTimeInterval(-5), ["prompt_id": "p2", "prompt": "second"])
    try hook(pane, "StopFailure", at: Harness.hitAt, ["prompt_id": "p2", "error": "rate_limit"])
    try record(pane, limitRecord(at: Harness.hitAt.addingTimeInterval(0.2)))
    let step = pane.signals.draining(now: Harness.hitAt.addingTimeInterval(0.5))
    pane.signals = step.signals
    harness.drained(step, at: Harness.hitAt.addingTimeInterval(0.5))
    XCTAssertTrue(harness.watch.isWaiting)
    return pane
  }

  private func drain(_ pane: inout Pane, _ harness: Harness, at date: Date) -> [PaneSignalEvent] {
    let step = pane.signals.draining(now: date)
    pane.signals = step.signals
    harness.drained(step, at: date)
    return step.events
  }

  /// The owner types and presses Enter `enterBefore` seconds before its hook at `at` (prompt "p3").
  private func ownerTypes(_ pane: inout Pane, at date: Date, enterBefore: TimeInterval) throws {
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: false, at: date.addingTimeInterval(-enterBefore - 0.5))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: true, at: date.addingTimeInterval(-enterBefore))
    try hook(pane, "UserPromptSubmit", at: date, ["prompt_id": "p3", "prompt": "carry on"])
  }

  /// ⟲ After the reset the owner types a prompt — its hook 33 ms after its Enter (C0), or a slow one 0.7 s after;
  /// its record — and so its proof — lands in the drain after its line's. The wait ends then, as of the prompt's
  /// start: no "continued" (the owner did it), and the turn's clean end later adds none.
  func testAnOwnersPromptProvenInALaterDrainEndsTheWaitAtItsStart() throws {
    for enterBefore in [0.033, 0.7] {
      let harness = Harness()
      var pane = try limitedPane(harness)
      let at = Harness.resetAt.addingTimeInterval(30)
      harness.tick(at: at.addingTimeInterval(-2))
      try ownerTypes(&pane, at: at, enterBefore: enterBefore)
      _ = drain(&pane, harness, at: at.addingTimeInterval(0.05))
      XCTAssertTrue(harness.watch.isWaiting, "\(enterBefore): no proof yet")
      try record(pane, typedRecord("p3", at: at.addingTimeInterval(-0.02), text: "carry on"))
      _ = drain(&pane, harness, at: at.addingTimeInterval(0.15))
      XCTAssertFalse(harness.watch.isWaiting, "\(enterBefore): the owner's prompt resumed it, at its start")
      XCTAssertNil(harness.banner, "\(enterBefore)")
      try hook(pane, "Stop", at: at.addingTimeInterval(8), ["prompt_id": "p3", "last_assistant_message": "done"])
      _ = drain(&pane, harness, at: at.addingTimeInterval(8.1))
      XCTAssertEqual(harness.notices.filter { $0.kind == .continued }, [], "\(enterBefore): the owner did it")
      XCTAssertNil(harness.banner, "\(enterBefore)")
    }
  }

  /// ⟲ review-cl3b SHOULD-1 at a limit: the owner types `/cost` and presses Enter (nothing goes in); a cron fires
  /// 0.3 s later. Its line holds that Enter, and its record says Claude started it: the wait never ends at its
  /// start, and the loop guard never hears an owner's prompt. Its clean end resumes, with one "continued".
  func testACronFireRightAfterAnOwnersEnterNeverEndsTheWaitAtItsStart() throws {
    let harness = Harness()
    var pane = try limitedPane(harness)
    let fire = Harness.resetAt.addingTimeInterval(30)
    harness.tick(at: fire.addingTimeInterval(-2))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: false, at: fire.addingTimeInterval(-0.8))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: true, at: fire.addingTimeInterval(-0.3))
    try hook(pane, "UserPromptSubmit", at: fire, ["prompt_id": "c1", "prompt": "cron prompt"])
    var events = drain(&pane, harness, at: fire.addingTimeInterval(0.05))
    XCTAssertTrue(harness.watch.isWaiting)
    try record(pane, cronRecord("c1", at: fire.addingTimeInterval(-0.02), text: "cron prompt"))
    events += drain(&pane, harness, at: fire.addingTimeInterval(0.15))
    XCTAssertTrue(harness.watch.isWaiting, "Claude started it")
    let origins = MessagingEvidence.recordedPrompts(in: events, of: AgentRef(agentID: AgentID(), generation: .first)).map(\.origin)
    XCTAssertFalse(origins.contains(.owner), "no owner's prompt for the loop guard")
    try hook(pane, "Stop", at: fire.addingTimeInterval(6), ["prompt_id": "c1", "last_assistant_message": "done"])
    _ = drain(&pane, harness, at: fire.addingTimeInterval(6.1))
    XCTAssertFalse(harness.watch.isWaiting)
    XCTAssertEqual(harness.notices.filter { $0.kind == .continued }.count, 1)
  }

  /// The owner retries at the limit, before its reset; the retry fails on the limit again 40 ms after its hook —
  /// before its record lands (as the logged-out probes' prompts did). `samePoll`: the record is read in the same
  /// drain as the line.
  private func ownerRetryFailsOnTheLimit(samePoll: Bool, enterBefore: TimeInterval) throws -> Harness {
    let harness = Harness()
    var pane = try limitedPane(harness)
    let at = Harness.hitAt.addingTimeInterval(60)
    harness.tick(at: at.addingTimeInterval(-2))
    try ownerTypes(&pane, at: at, enterBefore: enterBefore)
    if samePoll { try record(pane, typedRecord("p3", at: at.addingTimeInterval(-0.02), text: "carry on")) }
    _ = drain(&pane, harness, at: at.addingTimeInterval(0.02))
    try hook(pane, "StopFailure", at: at.addingTimeInterval(0.04), ["prompt_id": "p3", "error": "rate_limit"])
    if !samePoll { try record(pane, typedRecord("p3", at: at.addingTimeInterval(-0.02), text: "carry on")) }
    try record(pane, limitRecord(at: at.addingTimeInterval(0.1)))
    _ = drain(&pane, harness, at: at.addingTimeInterval(0.2))
    harness.ticks(for: 60)
    return harness
  }

  /// ⟲ review-f4 MF1, with a later proof: the retry is the owner's, so the wait ended at its start, and its failure
  /// is a wait of its own — a new limit hit (the arbiter and a handoff hear it), one limit notification, no
  /// "continued" — exactly as when the proof came with the start.
  func testAnOwnersRetryThatFailsBeforeItsProofWaitsAnewAsWhenProvenAtOnce() throws {
    let failedAt = Harness.hitAt.addingTimeInterval(60.04)
    for enterBefore in [0.033, 0.7] {
      let later = try ownerRetryFailsOnTheLimit(samePoll: false, enterBefore: enterBefore)
      let atOnce = try ownerRetryFailsOnTheLimit(samePoll: true, enterBefore: enterBefore)
      for (name, harness) in [("later \(enterBefore)", later), ("at once \(enterBefore)", atOnce)] {
        XCTAssertTrue(harness.watch.isWaiting, name)
        XCTAssertEqual(harness.watch.hit?.observedAt, failedAt, "\(name): the retry's own wait")
        XCTAssertEqual(harness.limitHits.map(\.observedAt), [Harness.hitAt, failedAt], name)
        XCTAssertEqual(harness.notices.filter { $0.kind == .limitHit }.count, 1, name)
        XCTAssertEqual(harness.notices.filter { $0.kind == .continued }, [], name)
      }
      // The same banner after; proven at once, it went down for the 20 ms between the two drains.
      XCTAssertEqual(later.banner, atOnce.banner)
      XCTAssertNotNil(later.banner)
    }
  }

  /// ⟲ A cron fire after the reset holds an older `/cost` Enter of the owner's; the owner then types a prompt into
  /// the fire's running turn, before the fire's record lands. That prompt carries the fire's turn id and is proven
  /// the owner's — but it is no proof of the fire's start: the wait goes on, and the fire's record says Claude
  /// started it.
  func testAnOwnersPromptTypedIntoAHeldFiresTurnProvesNothingOfItsStart() throws {
    let harness = Harness()
    var pane = try limitedPane(harness)
    let fire = Harness.resetAt.addingTimeInterval(30)
    harness.tick(at: fire.addingTimeInterval(-2))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: false, at: fire.addingTimeInterval(-1.2))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: true, at: fire.addingTimeInterval(-0.7))
    try hook(pane, "UserPromptSubmit", at: fire, ["prompt_id": "c1", "prompt": "cron prompt"])
    _ = drain(&pane, harness, at: fire.addingTimeInterval(0.02))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: false, at: fire.addingTimeInterval(0.03))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: true, at: fire.addingTimeInterval(0.04))
    try hook(pane, "UserPromptSubmit", at: fire.addingTimeInterval(0.065), ["prompt_id": "c1", "prompt": "and this"])
    let typed = drain(&pane, harness, at: fire.addingTimeInterval(0.07))
    XCTAssertEqual(
      typed.compactMap { event -> String? in
        guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
        return prompt.promptID
      }, ["c1"], "the owner's mid-turn prompt is proven, under the fire's turn id")
    XCTAssertTrue(harness.watch.isWaiting, "no proof of the fire's start")
    try record(pane, cronRecord("c1", at: fire.addingTimeInterval(-0.02), text: "cron prompt"))
    _ = drain(&pane, harness, at: fire.addingTimeInterval(0.15))
    XCTAssertTrue(harness.watch.isWaiting, "Claude started it")
  }
}
