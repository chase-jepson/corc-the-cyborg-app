import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// MUST-2 (review-install, 2026-10-11; plan R-C1b): a rotation's handoff is read at the request turn's `Stop`,
/// with no `turn_duration` — a record the owner's orchestrator sessions never write while teammates run. Each
/// `Stop` here goes through the helper's own projection and the kept-reply store, AgentSignalsCore's pane fold
/// and `RotationTurnWatch`, as in the app. The transcript's turn stays the fallback for a reply with no usable
/// file, and a request gets one answer.
final class RotationReplyCaptureTests: XCTestCase {
  private static let nonce = "0123456789abcdef"
  private static let base = Date(timeIntervalSince1970: 1_800_000_000)

  private var folder: URL!
  private var layout: AgentDataLayout!
  private let agentID = AgentID()
  private var agent: AgentRef { AgentRef(agentID: agentID, generation: .first) }
  private var successor: AgentRef { AgentRef(agentID: agentID, generation: Generation(rawValue: 2)!) }

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-rot4-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
    layout = try AgentDataLayout(dataFolder: folder.appendingPathComponent("data", isDirectory: true))
    try layout.makeAgentFolders(agentID)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  // MARK: Fixtures

  /// A handoff of about 2.4 KB, as the request asks for it.
  private static let handoff = handoff("Next: a line of the handoff that is long enough to matter.")

  private static func handoff(_ line: String, lines: Int = 40) -> String {
    ([RotationTemplates.handoffBegin(nonce)] + Array(repeating: line, count: lines)
      + ["STATUS: working", RotationTemplates.handoffEnd(nonce)]).joined(separator: "\n")
  }

  private var store: ReplyCaptureStore { ReplyCaptureStore(layout: layout, agent: agentID) }
  private var keptFiles: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: layout.repliesFolder(agentID).path)) ?? []).sorted()
  }

  private func keptFile(_ name: String) -> URL {
    layout.repliesFolder(agentID).appendingPathComponent(name, isDirectory: false)
  }

  /// One spool line exactly as `commandos-agent hook` writes it from this stdin: the same projection, and the
  /// same store keeping the reply it asks to keep.
  private func line(
    _ fields: [String: Any], at seconds: TimeInterval, generation: Generation = .first, transcript: URL? = nil,
    base: Date = RotationReplyCaptureTests.base
  ) throws -> Data {
    var stdin = fields
    stdin["session_id"] = "s\(generation)"
    stdin["transcript_path"] = (transcript ?? folder.appendingPathComponent("no-such-transcript.jsonl")).path
    let data = try JSONSerialization.data(withJSONObject: stdin)
    let replies = store
    return ClaudeHookProjection.line(
      stdin: data, event: fields["hook_event_name"] as? String ?? "", agent: agentID.description,
      generation: generation.rawValue, at: base.addingTimeInterval(seconds),
      keepReply: { replies.keep($0, generation: generation) })
  }

  private func stop(_ reply: String, promptID: String = "req", isHookContinuation: Bool = false) -> [String: Any] {
    // A teammate still runs: the session of MUST-2, where Claude writes no `turn_duration`.
    ["hook_event_name": "Stop", "prompt_id": promptID, "last_assistant_message": reply,
     "stop_hook_active": isHookContinuation, "background_tasks": [["id": "t1", "type": "in_process_teammate"]]]
  }

  /// A session start, the handoff request's prompt record and the `Stop` with `reply`, as spool lines.
  private func requestTurn(reply: String) throws -> Data {
    try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0)
      + line(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: Self.nonce)],
        at: 1)
      + line(stop(reply), at: 20)
  }

  /// What the pane's fold reads from `spool`, drained once. The hooks name a transcript that is not there, so
  /// no `turn_duration` can come and no transcript turn does.
  private func events(of spool: Data, generation: Generation = .first) throws -> [PaneSignalEvent] {
    let file = folder.appendingPathComponent("signals-\(generation)-\(UUID().uuidString.prefix(6)).jsonl")
    try spool.write(to: file)
    let signals = AgentPaneSignals(
      AgentPaneSignals.Configuration(
        agent: agentID.description, generation: generation.rawValue, subscription: .claudePersonal, spoolPath: file.path,
        launchedAt: Self.base.addingTimeInterval(-1), launchVersion: "2.1.296", expectsStatusLine: false))
    let events = signals.draining(now: Self.base.addingTimeInterval(40)).events
    XCTAssertFalse(events.contains { if case .turn = $0 { true } else { false } }, "no transcript turn in this session")
    return events
  }

  private func watch() -> RotationTurnWatch {
    RotationTurnWatch(replies: LayoutCapturedReplies(layout: layout))
  }

  /// The end of `turn`, or nil when the wait is still open after `seconds` (it is then cancelled).
  private func end(
    of turn: TurnSelector, _ watch: RotationTurnWatch, agent: AgentRef? = nil, within seconds: TimeInterval = 10
  ) async -> SessionRotation.TurnEnd? {
    await Self.end(of: turn, watch, agent: agent ?? self.agent, within: seconds)
  }

  private nonisolated static func end(
    of turn: TurnSelector, _ watch: RotationTurnWatch, agent: AgentRef, within seconds: TimeInterval = 10
  ) async -> SessionRotation.TurnEnd? {
    let waiting = Task { try await watch.turnEnd(of: agent, turn) }
    let lapse = Task {
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      waiting.cancel()
    }
    defer { lapse.cancel() }
    return try? await waiting.value
  }

  private func transcriptTurn(reply: String) throws -> PaneSignalEvent {
    .turn(
      try RotationSignalsTests.claudeTurn(
        prompt: RotationTemplates.handoffRequest(nonce: Self.nonce), promptID: "req", reply: reply))
  }

  // MARK: The handoff at the Stop

  /// ⟲ MUST-2's probe, turned right: the request's turn ends with a 2.4 KB handoff while a teammate runs, and no
  /// `turn_duration` ever comes. The `Stop` alone ends the wait with the WHOLE handoff — the very text the
  /// rotation's own marker and nonce check then takes — and the kept file is gone once it is read.
  func testAHandoffLongerThanOneKilobyteIsCapturedAtTheStopWithNoTurnDuration() async throws {
    XCTAssertGreaterThan(Self.handoff.utf8.count, 2 * SignalSpool.replyHeadBytes)
    let events = try events(of: try requestTurn(reply: Self.handoff))
    XCTAssertEqual(keptFiles.count, 1, "the helper kept the whole reply")
    let watch = watch()

    watch.feed(events, of: agent)
    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .finished(Self.handoff), "the turn's Stop alone captured the handoff")
    guard case .finished(let reply)? = end else { return }
    let captured = try XCTUnwrap(HandoffCapture.extract(from: reply, nonce: Self.nonce))
    XCTAssertEqual(captured.status, .working)
    XCTAssertTrue(captured.text.hasPrefix("Next: a line of the handoff"))
    XCTAssertEqual(keptFiles, [], "a taken reply is removed")
  }

  /// ⟲ The ask may come after the `Stop` was fed and its file read: the answer is the same.
  func testAWaitThatStartsAfterTheStopGetsTheCapturedHandoff() async throws {
    let watch = watch()
    watch.feed(try events(of: try requestTurn(reply: Self.handoff)), of: agent)
    watch.waitForReplyReads()

    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .finished(Self.handoff))
  }

  /// ⟲ A handoff over the 24 KB a kickoff holds inline (run sheet F3.6: about 34 KB) is captured whole too; the
  /// kickoff then names its saved file, as before.
  func testAHandoffOverTheInlineLimitIsCapturedWhole() async throws {
    let long = Self.handoff("Notes: " + String(repeating: "x", count: 80), lines: 400)
    XCTAssertGreaterThan(long.utf8.count, RotationTemplates.handoffInlineLimitBytes)
    let watch = watch()

    watch.feed(try events(of: try requestTurn(reply: long)), of: agent)
    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .finished(long))
  }

  /// ⟲ A reply with no rotation marker is not the rotation's to keep: no file is written for it, however long.
  func testAStopWithNoRotationMarkerWritesNoFile() async throws {
    let plain = String(repeating: "Fixed the parser, commit 0123456789abcdef.\n", count: 80)
    let spool = try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0)
      + line(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "fix the parser"], at: 1)
      + line(stop(plain, promptID: "p1"), at: 20)

    _ = try events(of: spool)

    XCTAssertEqual(keptFiles, [])
  }

  // MARK: Not whole: the transcript is the fallback

  /// ⟲ A reply over the store's cap is not kept: its `Stop` reads as it did before (1 KB, partial), the wait stays
  /// open, and the transcript's turn — when it comes — answers.
  func testAReplyOverTheCapWaitsForTheTranscriptTurn() async throws {
    let huge = Self.handoff("Notes: " + String(repeating: "x", count: 120), lines: 2_200)
    XCTAssertGreaterThan(huge.utf8.count, ReplyCaptureStore.maximumBytes)
    let events = try events(of: try requestTurn(reply: huge))
    XCTAssertEqual(keptFiles, [], "over the cap: nothing kept")
    let watch = watch()
    watch.feed(events, of: agent)
    watch.waitForReplyReads()

    let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
    XCTAssertNil(early, "a partial reply is never the handoff")

    watch.feed([try transcriptTurn(reply: huge)], of: agent)
    let end = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(end, .finished(huge))
  }

  /// What can go wrong with a kept file between the helper and the app.
  private enum Damage: String, CaseIterable {
    case missing, truncated, unreadable, changed, grown
  }

  private func damage(_ damage: Damage) throws {
    let file = keptFile(try XCTUnwrap(keptFiles.first))
    let bytes = try Data(contentsOf: file)
    switch damage {
    case .missing: try FileManager.default.removeItem(at: file)
    case .truncated: try rewrite(file, bytes.prefix(bytes.count / 2))
    case .unreadable: XCTAssertEqual(chmod(file.path, 0o000), 0)
    case .changed:
      let other = Self.handoff.replacingOccurrences(of: Self.nonce, with: "fedcba9876543210")
      XCTAssertEqual(other.utf8.count, bytes.count)
      try rewrite(file, Data(other.utf8))
    case .grown: try rewrite(file, bytes + Data("\nSTATUS: done".utf8))
    }
  }

  private func rewrite(_ file: URL, _ bytes: Data) throws {
    try bytes.write(to: file)
    XCTAssertEqual(chmod(file.path, 0o600), 0)
  }

  /// ⟲ A kept file that is missing, cut, unreadable, changed or grown is never read as the handoff, and nothing
  /// is guessed from it: the wait stays open for the transcript's turn, which then answers. The bad file is
  /// removed either way.
  func testADamagedFileIsNeverTheHandoffAndTheTranscriptAnswers() async throws {
    for damage in Damage.allCases {
      let events = try events(of: try requestTurn(reply: Self.handoff))
      XCTAssertEqual(keptFiles.count, 1, damage.rawValue)
      try self.damage(damage)
      let watch = watch()
      watch.feed(events, of: agent)
      watch.waitForReplyReads()

      let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.2)
      XCTAssertNil(early, "\(damage.rawValue): not whole, so no answer at the Stop")
      XCTAssertEqual(keptFiles, [], "\(damage.rawValue): a refused file is removed")

      watch.feed([try transcriptTurn(reply: Self.handoff)], of: agent)
      let end = await end(of: .promptHolding(Self.nonce), watch)
      XCTAssertEqual(end, .finished(Self.handoff), damage.rawValue)
    }
  }

  /// ⟲ With no place to read kept replies from, a `Stop` that names one reads as partial, as every long reply
  /// did before.
  func testAWatchWithNoReplySourceLeavesTheStopPartial() async throws {
    let watch = RotationTurnWatch()
    watch.feed(try events(of: try requestTurn(reply: Self.handoff)), of: agent)

    let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.2)

    XCTAssertNil(early)
    XCTAssertEqual(keptFiles.count, 1, "nothing read, nothing removed")
  }

  // MARK: One request, one answer

  /// ⟲ The `Stop` answered. The transcript's turn for the same request then lands — late, as it does once the
  /// teammates are done — with the same text: nothing more is delivered, and a second ask gets the same answer.
  func testALaterTranscriptTurnWithTheSameTextChangesNothing() async throws {
    let watch = watch()
    watch.feed(try events(of: try requestTurn(reply: Self.handoff)), of: agent)
    let first = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(first, .finished(Self.handoff))

    watch.feed([try transcriptTurn(reply: Self.handoff)], of: agent)

    let second = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(second, .finished(Self.handoff))
  }

  /// ⟲ The same, with a transcript turn whose text differs: the answer the request already got stands. The
  /// transcript's text is never delivered as a second handoff.
  func testALaterTranscriptTurnWithAnotherTextIsNeverASecondHandoff() async throws {
    let other = Self.handoff("Other: the transcript's turn says something else here.")
    let watch = watch()
    watch.feed(try events(of: try requestTurn(reply: Self.handoff)), of: agent)
    let first = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(first, .finished(Self.handoff))

    watch.feed([try transcriptTurn(reply: other)], of: agent)

    let second = await end(of: .promptHolding(Self.nonce.uppercased()), watch)
    XCTAssertEqual(second, .finished(Self.handoff), "the Stop's handoff answered this request; it stays the answer")
  }

  /// ⟲ A transcript turn that comes while the request's `Stop` is only read, not yet confirmed, answers nothing:
  /// a transcript turn follows confirmed ends only (review-rot4 hole 2). Once the `Stop` is confirmed both sources
  /// are known, and the transcript's turn answers, as in one drain. The kept file is taken off the disk.
  func testATranscriptTurnBeforeItsStopIsConfirmedWaitsForIt() async throws {
    let other = Self.handoff("Other: the transcript's turn says something else here.")
    let events = try events(of: try requestTurn(reply: Self.handoff))
    let stop = events.filter { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } }
    XCTAssertEqual(stop.count, 1)
    let watch = watch()
    watch.feed(events.filter { !stop.contains($0) } + [try transcriptTurn(reply: other)], of: agent)
    watch.waitForReplyReads()
    let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
    XCTAssertNil(early, "the Stop's line was read, its turn end is not confirmed")
    XCTAssertEqual(keptFiles, [])

    watch.feed(stop, of: agent)

    let end = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(end, .finished(other))
  }

  /// ⟲ Both known in one drain (a plain session: the `Stop` passes on at its `turn_duration`, with the turn): the
  /// transcript's turn answers, as it did before files were kept.
  func testWithBothInOneDrainTheTranscriptTurnAnswers() async throws {
    let other = Self.handoff("Other: the transcript's turn says something else here.")
    let watch = watch()
    watch.feed(try events(of: try requestTurn(reply: Self.handoff)) + [try transcriptTurn(reply: other)], of: agent)
    watch.waitForReplyReads()

    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .finished(other))
  }

  // MARK: Read at the Stop line, taken at the turn's end

  /// One Claude pane's fold over a spool and a transcript the test appends to, drained at chosen times: the
  /// real `ClaudeStopConfirmation` decides which `Stop` passes on, and when. The transcript is there and gets no
  /// `turn_duration` unless the test writes one, so a `Stop` waits its 10 s.
  private final class LivePane {
    let spool: URL
    let transcript: URL
    let base: Date
    private var signals: AgentPaneSignals

    init(in folder: URL, agent: String, base: Date) throws {
      let name = UUID().uuidString.prefix(6)
      spool = folder.appendingPathComponent("live-\(name).jsonl")
      transcript = folder.appendingPathComponent("transcript-\(name).jsonl")
      self.base = base
      try Data().write(to: spool)
      try Data("{\"type\":\"summary\"}\n".utf8).write(to: transcript)
      signals = AgentPaneSignals(
        AgentPaneSignals.Configuration(
          agent: agent, generation: 1, subscription: .claudePersonal, spoolPath: spool.path,
          launchedAt: base.addingTimeInterval(-1), launchVersion: "2.1.296", expectsStatusLine: false))
    }

    func append(_ bytes: Data, to file: URL? = nil) throws {
      let handle = try FileHandle(forWritingTo: file ?? spool)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: bytes)
    }

    func record(_ fields: [String: Any], at seconds: TimeInterval) throws {
      var record = fields
      record["isSidechain"] = false
      record["timestamp"] = RotationReplyCaptureTests.stamp(base.addingTimeInterval(seconds))
      try append(try JSONSerialization.data(withJSONObject: record) + Data("\n".utf8), to: transcript)
    }

    func drain(at seconds: TimeInterval) -> [PaneSignalEvent] {
      let step = signals.draining(now: base.addingTimeInterval(seconds))
      signals = step.signals
      return step.events
    }

    var state: AgentInputState { signals.machine.state }
  }

  /// A transcript timestamp as Claude writes one.
  fileprivate static func stamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  private func turnEnds(in events: [PaneSignalEvent]) -> Int {
    events.filter { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } }.count
  }

  /// A pane at the handoff request: its session start and the request's prompt record.
  private func paneAtTheRequest(base: Date = RotationReplyCaptureTests.base) throws -> LivePane {
    let pane = try LivePane(in: folder, agent: agentID.description, base: base)
    try pane.append(
      try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0, transcript: pane.transcript, base: base)
        + line(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: Self.nonce)],
          at: 1, transcript: pane.transcript, base: base))
    return pane
  }

  /// ⟲ review-rot4 S4 (a), with the REAL wait: the transcript is there and never gets a `turn_duration`, so the
  /// handoff's `Stop` waits its 10 s. Its file is read at once, at the `Stop` line — and the wait is NOT answered
  /// then: lane-cl4's look reads the turn as running until the `Stop` is applied. The answer comes when the 10 s
  /// lapse confirms the turn's end.
  func testTheHandoffIsReadAtItsStopLineAndAnsweredWhenItsTurnEndIsConfirmed() async throws {
    let pane = try paneAtTheRequest()
    let watch = watch()
    try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript))
    let atTheLine = pane.drain(at: 20.3)
    watch.feed(atTheLine, of: agent)
    watch.waitForReplyReads()

    XCTAssertEqual(keptFiles, [], "read at its Stop line")
    XCTAssertEqual(turnEnds(in: atTheLine), 0, "the Stop still waits")
    XCTAssertEqual(pane.state, .working)
    let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
    XCTAssertNil(early, "never answered before the Stop is applied")

    let afterTheWait = pane.drain(at: 31)
    XCTAssertEqual(turnEnds(in: afterTheWait), 1)
    watch.feed(afterTheWait, of: agent)
    let end = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(end, .finished(Self.handoff))
  }

  /// ⟲ review-rot4 S4 (b), MUST-1 and corc's ruling. V1n live (Claude 2.1.296, a teammate alive): the lead's
  /// `Stop` with the handoff; the teammate goes idle; its idle notice makes Claude run one more model turn under
  /// the SAME prompt id, with no `UserPromptSubmit`, and a second `Stop` comes 2.8 s after the first. The notice
  /// put the teammate's last report into the lead after it wrote its handoff, so that handoff is stale. It is
  /// NOT taken: the turn's confirmed end holds no handoff, an earlier `Stop` of the prompt did, so the agent went
  /// on after its handoff. Nothing is answered before that end.
  func testAnIdleNoticeInsideTheWaitMeansTheAgentWentOnAfterItsHandoff() async throws {
    let pane = try paneAtTheRequest()
    let watch = watch()
    try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript))
    watch.feed(pane.drain(at: 20.3), of: agent)
    try pane.append(try line(stop("peer-ok"), at: 22.83, transcript: pane.transcript))
    let atTheSecondStop = pane.drain(at: 23)
    watch.feed(atTheSecondStop, of: agent)
    watch.waitForReplyReads()

    XCTAssertEqual(keptFiles, [], "the stale handoff's file is gone")
    XCTAssertEqual(turnEnds(in: atTheSecondStop), 0)
    let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
    XCTAssertNil(early, "no turn end is confirmed yet")

    let afterTheWait = pane.drain(at: 33)
    XCTAssertEqual(turnEnds(in: afterTheWait), 1, "the prompt's one turn end: its last Stop")
    watch.feed(afterTheWait, of: agent)
    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .wentOnAfterItsReply, "neither the stale handoff nor \"peer-ok\" is handed over")
  }

  /// ⟲ cl5a, backlog "S4 family" item 1: the same, with what V1o recorded between the two `Stop`s — the teammate's
  /// `TeammateIdle` and the idle notice's transcript record, under the request's own prompt id with no `turnOrigin`
  /// (V1n delta 5). The record makes the first `Stop` go on into the notice turn, and it is no turn Claude started
  /// for a background task: the capture still reads the turn's confirmed end, holding no handoff after a `Stop` that
  /// did, as "went on". Read as a turn of its own (`.automaticPrompt`), the capture would never answer.
  func testAnIdleNoticesRecordInsideTheWaitStillReadsAsWentOn() async throws {
    let pane = try paneAtTheRequest()
    let watch = watch()
    try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript))
    watch.feed(pane.drain(at: 20.3), of: agent)
    try pane.append(
      try line(
        ["hook_event_name": "TeammateIdle", "prompt_id": "req", "agent_id": "av1o-mate-FAKE000000000001",
         "teammate_name": "v1o-mate"],
        at: 22, transcript: pane.transcript))
    try pane.record(
      ["type": "user", "promptId": "req",
       "message": ["role": "user", "content": "Another Claude session sent a message:\n<teammate-message teammate_id=\"v1o-mate\" color=\"blue\">\n{\"type\":\"idle_notification\"}\n</teammate-message>"]],
      at: 22.4)
    watch.feed(pane.drain(at: 22.5), of: agent)
    XCTAssertEqual(pane.state, .working, "the notice turn runs")
    try pane.append(try line(stop("peer-ok"), at: 22.83, transcript: pane.transcript))
    watch.feed(pane.drain(at: 23), of: agent)
    watch.waitForReplyReads()
    let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
    XCTAssertNil(early, "no turn end is confirmed yet")

    let afterTheWait = pane.drain(at: 33)
    XCTAssertEqual(turnEnds(in: afterTheWait), 1, "the prompt's one turn end: its last Stop")
    watch.feed(afterTheWait, of: agent)
    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .wentOnAfterItsReply, "neither the stale handoff nor \"peer-ok\" is handed over")
  }

  /// ⟲ review-rot4 S4 (c): the idle notice AFTER the wait. The handoff's `Stop` passed at its 10 s lapse, so the
  /// handoff is taken; the notice's `Stop` comes later and changes nothing for the request (one request, one
  /// answer). This pins what the build does today. That the lead's prompt went on after an end CommandOS already
  /// read is for the cutover's last look to catch (lane-cl4, review-install S4), not for the capture.
  func testAnIdleNoticeAfterTheWaitLeavesTheHandoffTaken() async throws {
    let pane = try paneAtTheRequest()
    let watch = watch()
    try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript))
    watch.feed(pane.drain(at: 20.3), of: agent)
    watch.feed(pane.drain(at: 31), of: agent)
    let first = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(first, .finished(Self.handoff))

    try pane.append(try line(stop("peer-ok"), at: 35, transcript: pane.transcript))
    watch.feed(pane.drain(at: 35.3), of: agent)
    watch.feed(pane.drain(at: 46), of: agent)

    let second = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(second, .finished(Self.handoff))
  }

  /// ⟲ review-rot4 S4 (d): a short `Stop`, then the handoff's `Stop` inside the wait. The first is dropped (the
  /// prompt went on), the second ends the turn, and its OWN reply holds the handoff: taken.
  func testAShortStopThenTheHandoffInsideTheWaitIsTaken() async throws {
    let pane = try paneAtTheRequest()
    let watch = watch()
    try pane.append(try line(stop("One moment."), at: 20, transcript: pane.transcript))
    watch.feed(pane.drain(at: 20.3), of: agent)
    try pane.append(try line(stop(Self.handoff), at: 22.83, transcript: pane.transcript))
    watch.feed(pane.drain(at: 23), of: agent)
    watch.feed(pane.drain(at: 33), of: agent)

    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .finished(Self.handoff))
  }

  /// ⟲ review-rot4 MUST-1 (its probe, turned right): the lead writes its handoff; the same prompt goes on with no
  /// `UserPromptSubmit`; the lead works on the main chain — a tool call here, a merge and a dispatched lane in the
  /// review's scenario — and ends with a plain reply. The handoff knows nothing of that work and is NOT taken,
  /// whether a Stop hook led to the later end (`stop_hook_active`) or not.
  func testAHandoffWrittenBeforeMoreWorkInTheSameTurnIsNeverTaken() async throws {
    for isHookContinuation in [false, true] {
      let pane = try paneAtTheRequest()
      let watch = watch()
      try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript))
      watch.feed(pane.drain(at: 20.3), of: agent)
      try pane.append(
        try line(["hook_event_name": "PreToolUse", "prompt_id": "req", "tool_name": "Bash"], at: 25, transcript: pane.transcript)
          + line(["hook_event_name": "PostToolUse", "prompt_id": "req", "tool_name": "Bash"], at: 26, transcript: pane.transcript)
          + line(
            stop("Merged the branch and dispatched the lane.", isHookContinuation: isHookContinuation), at: 300,
            transcript: pane.transcript))
      watch.feed(pane.drain(at: 301), of: agent)
      watch.feed(pane.drain(at: 311), of: agent)

      let end = await end(of: .promptHolding(Self.nonce), watch)

      XCTAssertEqual(end, .wentOnAfterItsReply, "stop_hook_active \(isHookContinuation)")
    }
  }

  /// ⟲ review-rot4 hole 1: the rule does not depend on a file. A handoff of 1 KB or less is whole on its `Stop`
  /// line and has none; a plain end after it is the same case.
  func testAShortHandoffThenAPlainEndIsTheSameCase() async throws {
    let short = Self.handoff("Next: step two.", lines: 3)
    XCTAssertLessThan(short.utf8.count, SignalSpool.replyHeadBytes)
    let pane = try paneAtTheRequest()
    let watch = watch()
    try pane.append(try line(stop(short), at: 20, transcript: pane.transcript))
    watch.feed(pane.drain(at: 20.3), of: agent)
    XCTAssertEqual(keptFiles, [], "no file for a reply that fits its line")
    try pane.append(try line(stop("peer-ok"), at: 22.83, transcript: pane.transcript))
    watch.feed(pane.drain(at: 23), of: agent)
    watch.feed(pane.drain(at: 33), of: agent)

    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .wentOnAfterItsReply)
  }

  /// ⟲ Rule (i): the confirmed end's OWN reply holds the handoff — it is taken, though an earlier `Stop` of the
  /// prompt held one too (the agent wrote it again, with what it learned since).
  func testTheEndsOwnHandoffIsTakenThoughAnEarlierOneWasWritten() async throws {
    let second = Self.handoff("Newer: what changed since the first handoff was written.")
    for isHookContinuation in [false, true] {
      let pane = try paneAtTheRequest()
      let watch = watch()
      try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript))
      watch.feed(pane.drain(at: 20.3), of: agent)
      try pane.append(try line(stop(second, isHookContinuation: isHookContinuation), at: 22.83, transcript: pane.transcript))
      watch.feed(pane.drain(at: 23), of: agent)
      watch.feed(pane.drain(at: 33), of: agent)

      let end = await end(of: .promptHolding(Self.nonce), watch)

      XCTAssertEqual(end, .finished(second), "stop_hook_active \(isHookContinuation)")
      XCTAssertEqual(keptFiles, [])
    }
  }

  /// ⟲ The rule's edges, on the history. Rule (ii) needs an earlier rotation reply of THIS request: the same
  /// prompt id, and this nonce among its line's markers. It is keyed on that line having been read — whether its
  /// file is still being read, was read, or could not be read. Another prompt's reply, or one for another nonce,
  /// leaves rule (iii): the end's plain reply as it is.
  func testWentOnNeedsAnEarlierRotationReplyOfThisRequestAndOnlyItsLine() throws {
    let selector = TurnSelector.promptHolding(Self.nonce)
    let request = signal(.promptSubmitted(promptID: "req", markers: [Self.nonce]), at: 1)
    let plainEnd = signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "peer-ok", replyLength: 7)), at: 22.83)
    func line(promptID: String, markers: [String], capture: ReplyCapture.Reference? = nil) -> PaneSignalEvent {
      let head = capture == nil ? RotationTemplates.readyLine(markers.first ?? Self.nonce) : "CORC-HANDOFF-BEGIN"
      return .stopReply(
        AgentSignalsCore.TurnEnd(
          promptID: promptID, replyHead: head, replyLength: capture == nil ? head.utf8.count : 2_400, replyMarkers: markers,
          capture: capture),
        at: Self.base.addingTimeInterval(20))
    }

    XCTAssertEqual(
      RotationTurnHistory().adding([request, line(promptID: "other", markers: [Self.nonce]), plainEnd]).end(of: selector),
      .finished("peer-ok"), "another prompt's reply")
    XCTAssertEqual(
      RotationTurnHistory().adding([request, line(promptID: "req", markers: ["fedcba9876543210"]), plainEnd]).end(of: selector),
      .finished("peer-ok"), "a rotation reply for another nonce")
    XCTAssertEqual(
      RotationTurnHistory().adding([request, plainEnd]).end(of: selector), .finished("peer-ok"), "no rotation reply at all")

    let capture = try XCTUnwrap(ReplyCapture.Reference(file: String(repeating: "a", count: 32), digest: String(repeating: "b", count: 64)))
    let kept = RotationTurnHistory().adding([request, line(promptID: "req", markers: [Self.nonce], capture: capture), plainEnd])
    XCTAssertEqual(kept.end(of: selector), .wentOnAfterItsReply, "its file still being read")
    XCTAssertEqual(kept.filling(capture, with: Self.handoff).end(of: selector), .wentOnAfterItsReply, "its file read")
    XCTAssertEqual(kept.filling(capture, with: nil).end(of: selector), .wentOnAfterItsReply, "its file not readable")

    // A plain end the line cut (no file): its markers say it names no handoff of this request.
    let cutEnd = signal(
      .turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "Merged", replyLength: 5_000, replyMarkers: ["0a1b2c3d"])), at: 300)
    XCTAssertEqual(
      RotationTurnHistory().adding([request, line(promptID: "req", markers: [Self.nonce]), cutEnd]).end(of: selector),
      .wentOnAfterItsReply, "a long plain end after the handoff")
    XCTAssertNil(RotationTurnHistory().adding([request, cutEnd]).end(of: selector), "with no handoff before it: the transcript's")

    // review-rot4 L-A: the same long plain end with NO hex run in it — its line has no markers at all. The helper
    // scanned it and kept no file, so it holds no handoff: rule (ii) all the same, never a wait for the deadline.
    func longEnd(length: Int, markers: [String]) -> PaneSignalEvent {
      signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "Merged", replyLength: length, replyMarkers: markers)), at: 300)
    }
    let handoffLine = line(promptID: "req", markers: [Self.nonce])
    XCTAssertEqual(
      RotationTurnHistory().adding([request, handoffLine, longEnd(length: 5_000, markers: [])]).end(of: selector),
      .wentOnAfterItsReply, "a long plain end with no marker of any kind")
    // Unknown, so the wait stays open for the transcript: an end over the helper's cap was never scanned, and an
    // end whose line names this request may be the handoff whose file could not be kept.
    XCTAssertNil(
      RotationTurnHistory().adding([request, handoffLine, longEnd(length: ReplyCapture.maximumBytes + 1, markers: [])]).end(of: selector),
      "over the cap: never scanned")
    XCTAssertNil(
      RotationTurnHistory().adding([request, handoffLine, longEnd(length: 5_000, markers: [Self.nonce])]).end(of: selector),
      "it names this request: it may hold the handoff")

    // review-rot4 L-C: an earlier rotation reply whose line was too long to keep its markers still counts.
    let unmarked = line(promptID: "req", markers: [], capture: capture)
    XCTAssertEqual(
      RotationTurnHistory().adding([request, unmarked, plainEnd]).end(of: selector), .wentOnAfterItsReply,
      "a kept reply of the prompt whose line lost its markers")

    // One Stop only, whose reply names the request and holds no whole handoff: its own line is no EARLIER reply.
    let ready = RotationTemplates.readyLine(Self.nonce)
    let readyEnd = signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: ready, replyLength: ready.utf8.count, replyMarkers: [Self.nonce])), at: 20)
    XCTAssertEqual(
      RotationTurnHistory().adding([request, line(promptID: "req", markers: [Self.nonce]), readyEnd]).end(of: selector),
      .finished(ready), "the coordinator finds no handoff in it: \"handoff not received\"")

    // The transcript's turn goes through the same rule: a plain final text after the handoff's Stop line.
    let plainTranscript = try transcriptTurn(reply: "peer-ok", endedAt: 23)
    XCTAssertEqual(
      RotationTurnHistory().adding([request, line(promptID: "req", markers: [Self.nonce]), plainEnd, plainTranscript]).end(of: selector),
      .wentOnAfterItsReply, "the transcript's text is judged as the end's own reply is")

    // The handoff's own lines spell the nonce as the request did, in capitals here; markers compare lowercased.
    let capitals = Self.nonce.uppercased()
    let spelled = [RotationTemplates.handoffBegin(capitals), "Next: step two.", "STATUS: working", RotationTemplates.handoffEnd(capitals)]
      .joined(separator: "\n")
    let spelledEnd = signal(
      .turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: spelled, replyLength: spelled.utf8.count, replyMarkers: [Self.nonce])), at: 22.83)
    XCTAssertEqual(
      RotationTurnHistory().adding([request, line(promptID: "req", markers: [Self.nonce]), spelledEnd]).end(of: .promptHolding(capitals)),
      .finished(spelled), "the end's own handoff, found by the nonce as it was asked for")
  }

  /// ⟲ review-rot4 hole 2, with the real wait: the handoff's `Stop` is read, then dropped because the turn goes on
  /// (the lead's own tool call). At that moment a deferred `turn_duration` lands — the last teammate ended —
  /// stamped after that `Stop`, and closes the transcript's turn of the request's own prompt record. Its final
  /// text is the handoff (no new assistant text yet), or empty (a tool call's record came first). Neither is
  /// answered mid-turn: a transcript turn follows CONFIRMED ends only. At the turn's real end the same rule (ii)
  /// decides.
  func testADeferredTurnDurationAfterADroppedHandoffStopAnswersNothingMidTurn() async throws {
    for hasToolRecord in [false, true] {
      // The past: the pane reads a transcript made after its launch from the start.
      let base = Date().addingTimeInterval(-600)
      let pane = try paneAtTheRequest(base: base)
      let watch = watch()
      try pane.record(
        ["type": "user", "promptId": "req", "message": ["role": "user", "content": RotationTemplates.handoffRequest(nonce: Self.nonce)]],
        at: 1)
      try pane.record(["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": Self.handoff]]]], at: 19.9)
      try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript, base: base))
      watch.feed(pane.drain(at: 20.3), of: agent)
      if hasToolRecord {
        try pane.record(
          ["type": "assistant", "message": ["id": "m2", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": [:] as [String: Any]]]]],
          at: 21)
      }
      try pane.append(
        try line(["hook_event_name": "PreToolUse", "prompt_id": "req", "tool_name": "Bash"], at: 21, transcript: pane.transcript, base: base))
      try pane.record(["type": "system", "subtype": "turn_duration", "pendingBackgroundAgentCount": 0], at: 21.5)
      let midTurn = pane.drain(at: 22)
      XCTAssertTrue(midTurn.contains { if case .turn = $0 { true } else { false } }, "the late record closed the request's turn")
      XCTAssertEqual(turnEnds(in: midTurn), 0, "the handoff's Stop was dropped: the turn goes on")
      XCTAssertEqual(pane.state, .working)
      watch.feed(midTurn, of: agent)
      watch.waitForReplyReads()

      let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
      XCTAssertNil(early, "tool record \(hasToolRecord): nothing is answered mid-turn")

      try pane.append(
        try line(["hook_event_name": "PostToolUse", "prompt_id": "req", "tool_name": "Bash"], at: 23, transcript: pane.transcript, base: base)
          + line(stop("Merged the branch."), at: 40, transcript: pane.transcript, base: base))
      watch.feed(pane.drain(at: 40.3), of: agent)
      watch.feed(pane.drain(at: 51), of: agent)
      let end = await end(of: .promptHolding(Self.nonce), watch)
      XCTAssertEqual(end, .wentOnAfterItsReply, "tool record \(hasToolRecord)")
    }
  }

  /// Whether this build's pane fold keeps a sub-agent's tool line away from the pane's own turn (lane-cl4's
  /// `agent_id` rule): a waiting `Stop` then passes on after its 10 s though such a line came inside them.
  private func foldIgnoresAgentScopedLines() throws -> Bool {
    let pane = try LivePane(in: folder, agent: agentID.description, base: Self.base)
    try pane.append(
      try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0, transcript: pane.transcript)
        + line(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "run the lanes"], at: 1, transcript: pane.transcript)
        + line(stop("Lanes dispatched.", promptID: "p1"), at: 5, transcript: pane.transcript)
        + line(
          ["hook_event_name": "PreToolUse", "prompt_id": "p1", "tool_name": "Bash", "agent_id": "a0000000000000001", "agent_type": "lane"],
          at: 6, transcript: pane.transcript))
    return turnEnds(in: pane.drain(at: 16)) == 1
  }

  /// ⟲ V1n live: a teammate's tool lines carry the lead's session id and its CURRENT prompt id, plus `agent_id`.
  /// Two of them land inside the 10 s the handoff's `Stop` waits. With lane-cl4's rule (such a line says nothing
  /// of the pane's own turn) the `Stop` passes on and the capture completes. Skipped on a build without that
  /// rule: there such a line drops the waiting `Stop`, and no capture can save a turn end that never comes.
  func testTeammateToolLinesInsideTheStopsWaitDoNotLoseTheHandoff() async throws {
    try XCTSkipUnless(
      try foldIgnoresAgentScopedLines(), "needs lane-cl4's agent_id rule: a sub-agent's tool line drops a waiting Stop here")
    let pane = try paneAtTheRequest()
    let watch = watch()
    let teammate: [String: Any] = ["prompt_id": "req", "tool_name": "Bash", "agent_id": "a0000000000000001", "agent_type": "lane"]
    try pane.append(try line(stop(Self.handoff), at: 20, transcript: pane.transcript))
    watch.feed(pane.drain(at: 20.3), of: agent)
    try pane.append(
      try line(teammate.merging(["hook_event_name": "PreToolUse"]) { $1 }, at: 20.6, transcript: pane.transcript)
        + line(teammate.merging(["hook_event_name": "PostToolUse"]) { $1 }, at: 21.2, transcript: pane.transcript))
    watch.feed(pane.drain(at: 21.5), of: agent)
    watch.feed(pane.drain(at: 31), of: agent)

    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .finished(Self.handoff))
  }

  // MARK: A transcript turn is its prompt's end only at or after a Stop of the prompt

  /// ⟲ review-install row 14 (its probe T4, turned right): Claude holds a `turn_duration` back while teammates
  /// run and appends it when the last one stops. It lands in the MIDDLE of the handoff request's turn and closes
  /// the transcript's pending turn with the text so far. That is not the request's end: no `Stop` of the request
  /// has come. The wait stays open, and the turn's real `Stop` — the handoff — answers.
  func testADeferredTurnDurationInTheMiddleOfTheRequestsTurnIsNotItsEnd() async throws {
    // The past: the pane reads a transcript made after its launch from the start.
    let base = Date().addingTimeInterval(-300)
    let pane = try paneAtTheRequest(base: base)
    try pane.record(
      ["type": "user", "promptId": "req", "message": ["role": "user", "content": RotationTemplates.handoffRequest(nonce: Self.nonce)]],
      at: 1)
    try pane.record(
      ["type": "assistant", "message": ["id": "m1", "content": [["type": "text", "text": "Let me check the lanes first."]]]], at: 2)
    try pane.record(["type": "system", "subtype": "turn_duration", "pendingBackgroundAgentCount": 0], at: 3)
    try pane.append(
      try line(["hook_event_name": "PreToolUse", "prompt_id": "req", "tool_name": "Bash"], at: 2.5, transcript: pane.transcript, base: base))
    let midTurn = pane.drain(at: 4)
    XCTAssertTrue(midTurn.contains { if case .turn = $0 { true } else { false } }, "the late record closed the turn so far")
    XCTAssertEqual(pane.state, .working, "the request's turn still runs")
    let watch = watch()
    watch.feed(midTurn, of: agent)

    let early = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
    XCTAssertNil(early, "the text so far is not the request's reply")

    try pane.append(
      try line(["hook_event_name": "PostToolUse", "prompt_id": "req", "tool_name": "Bash"], at: 5, transcript: pane.transcript, base: base)
        + line(stop(Self.handoff), at: 20, transcript: pane.transcript, base: base))
    watch.feed(pane.drain(at: 20.3), of: agent)
    watch.feed(pane.drain(at: 31), of: agent)
    let end = await end(of: .promptHolding(Self.nonce), watch)

    XCTAssertEqual(end, .finished(Self.handoff))
  }

  private func signal(_ kind: AgentSignal.Kind, at seconds: TimeInterval) -> PaneSignalEvent {
    .signal(AgentSignal(generation: 1, at: Self.base.addingTimeInterval(seconds), kind: kind))
  }

  /// The request's transcript turn, its `turn_duration` stamped `seconds` after the base (nil: no stamp).
  private func transcriptTurn(reply: String, endedAt seconds: TimeInterval?) throws -> PaneSignalEvent {
    let prompt: [String: Any] = [
      "type": "user", "isSidechain": false, "promptId": "req",
      "message": ["role": "user", "content": RotationTemplates.handoffRequest(nonce: Self.nonce)],
    ]
    let assistant: [String: Any] = [
      "type": "assistant", "isSidechain": false, "message": ["id": "m1", "content": [["type": "text", "text": reply]]],
    ]
    var duration: [String: Any] = ["type": "system", "subtype": "turn_duration", "isSidechain": false]
    if let seconds { duration["timestamp"] = Self.stamp(Self.base.addingTimeInterval(seconds)) }
    var assembler = ClaudeTurnAssembler()
    var turn: ClaudeTurn?
    for record in [prompt, assistant, duration] {
      let step = assembler.adding(ClaudeTranscriptParser.parse(line: try JSONSerialization.data(withJSONObject: record)))
      assembler = step.assembler
      turn = step.turn ?? turn
    }
    return .turn(try XCTUnwrap(turn))
  }

  /// ⟲ The rule by itself, on the history: a transcript turn is the request's end only when its `turn_duration`
  /// comes at or after a `Stop` of the request's prompt. One stamped before the request's `Stop`, or with no
  /// stamp, is never taken — the `Stop`'s own reply answers. One stamped after an earlier `Stop` of the prompt is.
  func testATranscriptTurnCountsOnlyAtOrAfterAStopOfItsPrompt() throws {
    let request = signal(.promptSubmitted(promptID: "req", markers: [Self.nonce]), at: 1)
    let stopped = signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "the Stop's reply", replyLength: 16)), at: 20)
    let cut = signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "the Stop's re", replyLength: 9_000)), at: 20)
    // A hook line's stamp is the helper's own clock reading; a transcript's keeps whole milliseconds.
    let cutLater = signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "req", replyHead: "the Stop's re", replyLength: 9_000)), at: 20.0004)
    let selector = TurnSelector.promptHolding(Self.nonce)

    let early = RotationTurnHistory().adding([request, try transcriptTurn(reply: "the text so far", endedAt: 3)])
    XCTAssertNil(early.end(of: selector), "no Stop of the request yet: not its end")
    XCTAssertEqual(early.adding([stopped]).end(of: selector), .finished("the Stop's reply"), "stamped before the Stop: never taken")
    XCTAssertNil(early.adding([cut]).end(of: selector), "nor as the fallback for a reply the line cut")

    let unstamped = RotationTurnHistory().adding([request, cut, try transcriptTurn(reply: "placed nowhere", endedAt: nil)])
    XCTAssertNil(unstamped.end(of: selector), "a turn_duration with no stamp can't be placed")

    let own = RotationTurnHistory().adding([request, cut, try transcriptTurn(reply: "the whole reply", endedAt: 20.08)])
    XCTAssertEqual(own.end(of: selector), .finished("the whole reply"), "80 ms after the Stop: the turn's own end")
    let sameMillisecond = RotationTurnHistory().adding([request, cutLater, try transcriptTurn(reply: "the whole reply", endedAt: 20)])
    XCTAssertEqual(sameMillisecond.end(of: selector), .finished("the whole reply"), "a stamp cut to the millisecond")
  }

  /// ⟲ The request's `Stop` line lost (no `Stop` of its prompt is known): the transcript's turn answers once a
  /// later turn has begun — the request's turn is over then — and not before. By then the agent went on: a
  /// handoff in that turn is stale and never taken (review-rot4b LOW-1); a reply with no handoff in it is handed
  /// over as it is ("handoff not received").
  func testWithNoStopKnownTheTranscriptTurnWaitsForALaterTurn() throws {
    let request = signal(.promptSubmitted(promptID: "req", markers: [Self.nonce]), at: 1)
    let selector = TurnSelector.promptHolding(Self.nonce)
    let completion = signal(.automaticPrompt(promptID: "p-tn"), at: 5)
    let typed = signal(.promptSubmitted(promptID: "p2", markers: []), at: 5)

    let alone = RotationTurnHistory().adding([request, try transcriptTurn(reply: "the handoff", endedAt: 4)])
    XCTAssertNil(alone.end(of: selector))
    XCTAssertEqual(alone.adding([completion]).end(of: selector), .finished("the handoff"), "no handoff lines in it")
    XCTAssertEqual(alone.adding([typed]).end(of: selector), .finished("the handoff"))

    let written = RotationTurnHistory().adding([request, try transcriptTurn(reply: Self.handoff, endedAt: 4)])
    XCTAssertNil(written.end(of: selector), "not before a later turn has begun")
    XCTAssertEqual(written.adding([completion]).end(of: selector), .wentOnAfterItsReply, "the handoff is stale")
    XCTAssertEqual(written.adding([typed]).end(of: selector), .wentOnAfterItsReply)

    // A Stop line that WAS read is not a lost one: its turn end must be confirmed, a later turn or not.
    let ready = RotationTemplates.readyLine(Self.nonce)
    let readLine = PaneSignalEvent.stopReply(
      AgentSignalsCore.TurnEnd(promptID: "req", replyHead: ready, replyLength: ready.utf8.count, replyMarkers: [Self.nonce]),
      at: Self.base.addingTimeInterval(3))
    let unconfirmed = RotationTurnHistory().adding(
      [request, readLine, try transcriptTurn(reply: "the handoff", endedAt: 4), signal(.promptSubmitted(promptID: "p2", markers: []), at: 5)])
    XCTAssertNil(unconfirmed.end(of: selector))
  }

  // MARK: The successor's readiness reply

  /// ⟲ A successor whose first reply runs past 1 KB — it says more than the one line it was asked for — would wait
  /// for its transcript turn too, and stall for 5 minutes in a session that writes no `turn_duration`. Its reply
  /// holds the readiness marker, so the helper keeps it and the first turn ends at its `Stop`.
  func testASuccessorsLongFirstReplyIsCapturedAtItsStop() async throws {
    let generation = successor.generation
    let reply = (Array(repeating: "I have read the handoff and will pick up the parser work next.", count: 30)
      + [RotationTemplates.readyLine(Self.nonce)]).joined(separator: "\n")
    XCTAssertGreaterThan(reply.utf8.count, SignalSpool.replyHeadBytes)
    let spool = try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0, generation: generation)
      + line(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
        at: 1, generation: generation)
      + line(stop(reply, promptID: "kick"), at: 20, generation: generation)
    let events = try events(of: spool, generation: generation)
    XCTAssertEqual(keptFiles.count, 1)
    let watch = watch()

    watch.feed(events, of: successor)
    let end = await end(of: .first, watch, agent: successor)

    XCTAssertEqual(end, .finished(reply))
    XCTAssertTrue(HandoffCapture.confirmsReadiness(reply, nonce: Self.nonce))
    XCTAssertEqual(keptFiles, [])
  }

  // MARK: Cleanup

  /// ⟲ A reply kept for a rotation that is no longer waiting (it rolled back, or none ran) is taken off the disk
  /// all the same when its `Stop` is read.
  func testAKeptReplyNobodyWaitsForIsStillRemoved() async throws {
    let watch = watch()
    let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding(Self.nonce)) }
    waiting.cancel()
    await XCTAssertThrowsCancellation { try await waiting.value }

    watch.feed(try events(of: try requestTurn(reply: Self.handoff)), of: agent)
    watch.waitForReplyReads()

    XCTAssertEqual(keptFiles, [])
  }

  /// ⟲ A pane that closes or retires takes what its generation left on disk with it: a `Stop` line the app never
  /// read leaves no file for good. Another generation's files stay.
  func testForgettingAPaneRemovesWhatItsGenerationLeft() throws {
    let second = successor.generation
    XCTAssertNotNil(store.keep(Data("unread".utf8), generation: .first))
    XCTAssertNotNil(store.keep(Data("the successor's".utf8), generation: second))
    let watch = watch()

    watch.forget(agent)
    watch.waitForReplyReads()

    XCTAssertEqual(keptFiles.count, 1)
    XCTAssertTrue(keptFiles.allSatisfy { $0.hasPrefix("\(second)-") }, "\(keptFiles)")
  }

  /// ⟲ review-rot4 S3: making the watch removes nothing — the app makes it before the hub's data-folder check has
  /// passed. Leftovers of earlier runs go when the owner of the watch asks; a reply kept a moment ago stays for
  /// its reader.
  func testLeftoversGoOnlyWhenTheSweepIsAskedFor() throws {
    let old = try XCTUnwrap(store.keep(Data("left by an earlier run".utf8), generation: .first))
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-ReplyCaptureStore.leftoverSeconds - 60)],
      ofItemAtPath: keptFile("1-\(old).reply").path)
    let fresh = try XCTUnwrap(store.keep(Data("kept a moment ago".utf8), generation: .first))

    let watch = watch()
    watch.feed([], of: agent)
    watch.waitForReplyReads()
    XCTAssertEqual(keptFiles.count, 2, "neither making the watch nor feeding it sweeps")

    watch.sweepLeftoversIfDue()
    watch.waitForReplyReads()
    XCTAssertEqual(keptFiles, ["1-\(fresh).reply"])
  }

  /// A reply source that counts its sweeps.
  private final class CountingReplies: CapturedReplySource, @unchecked Sendable {
    private let lock = NSLock()
    private var _sweeps = 0
    var sweeps: Int { lock.withLock { _sweeps } }

    func take(_ capture: ReplyCapture.Reference, of agent: AgentRef) -> Data? { nil }
    func removeAll(of agent: AgentRef) {}
    func removeLeftovers() { lock.withLock { _sweeps += 1 } }
  }

  /// A clock the test moves.
  private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = RotationReplyCaptureTests.base
    var now: Date { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
  }

  /// ⟲ review-rot4 LOW-2 and S3: a `Stop` that never passes on leaves its file with no reader, in a pane that may
  /// live for days. So the app asks at every tick while its data folder may be used: the first ask sweeps, then at
  /// most one every `sweepSeconds`. The watch never sweeps by itself.
  func testASweepRunsAtTheFirstAskAndThenAtMostEveryInterval() {
    let replies = CountingReplies()
    let clock = TestClock()
    let watch = RotationTurnWatch(replies: replies, now: { clock.now })
    watch.feed([], of: agent)
    watch.waitForReplyReads()
    XCTAssertEqual(replies.sweeps, 0, "not at init, not at a feed")

    watch.sweepLeftoversIfDue()
    watch.sweepLeftoversIfDue()
    watch.waitForReplyReads()
    XCTAssertEqual(replies.sweeps, 1, "the first ask, once")

    clock.advance(RotationTurnWatch.sweepSeconds - 1)
    watch.sweepLeftoversIfDue()
    watch.waitForReplyReads()
    XCTAssertEqual(replies.sweeps, 1, "not yet")

    clock.advance(2)
    watch.sweepLeftoversIfDue()
    watch.sweepLeftoversIfDue()
    watch.waitForReplyReads()
    XCTAssertEqual(replies.sweeps, 2, "once the interval has passed, and once only")
  }

  /// ⟲ review-rot4 L3: a pane that goes takes its answers with it. A new history of the same generation is asked
  /// afresh, never answered from what the old one said.
  func testForgettingAPaneForgetsItsAnswers() async throws {
    let watch = watch()
    watch.feed(try events(of: try requestTurn(reply: Self.handoff)), of: agent)
    let first = await end(of: .promptHolding(Self.nonce), watch)
    XCTAssertEqual(first, .finished(Self.handoff))

    watch.forget(agent)
    watch.waitForReplyReads()

    let afterwards = await end(of: .promptHolding(Self.nonce), watch, within: 0.3)
    XCTAssertNil(afterwards, "nothing is known of a forgotten pane")
  }

  /// A reply source whose read takes a while: the pane's exit is told while it runs.
  private final class DelayedReplies: CapturedReplySource, @unchecked Sendable {
    let inner: LayoutCapturedReplies
    init(_ inner: LayoutCapturedReplies) { self.inner = inner }

    func take(_ capture: ReplyCapture.Reference, of agent: AgentRef) -> Data? {
      Thread.sleep(forTimeInterval: 0.3)
      return inner.take(capture, of: agent)
    }
    func removeAll(of agent: AgentRef) { inner.removeAll(of: agent) }
    func removeLeftovers() { inner.removeLeftovers() }
  }

  /// ⟲ review-rot4 L1: the CLI exits right after its handoff, and the drain that reads its `Stop` line also sees
  /// the exit. The handoff is on disk: its read, already queued, answers the wait before the exit fails it. A
  /// wait for a turn that never came still fails at the exit.
  func testAnExitInTheDrainThatReadsTheStopStillHandsOverTheHandoff() async throws {
    let watch = RotationTurnWatch(replies: DelayedReplies(LayoutCapturedReplies(layout: layout)))
    let events = try events(of: try requestTurn(reply: Self.handoff))
    let waiting = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding(Self.nonce)) }
    let other = Task { [agent] in try await watch.turnEnd(of: agent, .promptHolding("fedcba9876543210")) }
    try await Task.sleep(nanoseconds: 50_000_000)

    watch.feed(events, of: agent)
    watch.ended(agent)

    let end = try await waiting.value
    XCTAssertEqual(end, .finished(Self.handoff))
    let never = try await other.value
    XCTAssertEqual(never, .failed(.sessionEnded))
  }

  // MARK: Where the file is read
  // MARK: Where the file is read

  private nonisolated static func isOnMainThread() -> Bool { Thread.isMainThread }

  /// A reply source that records where it is called from, and whether the watch's lock is free meanwhile.
  private final class SlowReplies: CapturedReplySource, @unchecked Sendable {
    private let lock = NSLock()
    private var _isReadOnMainThread: Bool?
    private var _isLockFreeDuringRead: Bool?
    weak var watch: RotationTurnWatch?
    let other: AgentRef
    let reply: Data

    init(reply: Data, other: AgentRef) {
      self.reply = reply
      self.other = other
    }

    var isReadOnMainThread: Bool? { lock.withLock { _isReadOnMainThread } }
    var isLockFreeDuringRead: Bool? { lock.withLock { _isLockFreeDuringRead } }

    func take(_ capture: ReplyCapture.Reference, of agent: AgentRef) -> Data? {
      let isMain = Thread.isMainThread
      // Another thread feeds the watch while this read runs: it must get through.
      let fed = DispatchSemaphore(value: 0)
      let watch = watch
      let other = other
      Thread.detachNewThread {
        watch?.feed([], of: other)
        fed.signal()
      }
      let isFree = fed.wait(timeout: .now() + 1) == .success
      Thread.sleep(forTimeInterval: 0.3)
      lock.withLock {
        _isReadOnMainThread = isMain
        _isLockFreeDuringRead = isFree
      }
      return reply
    }

    func removeAll(of agent: AgentRef) {}
    func removeLeftovers() {}
  }

  /// ⟲ The App feeds the watch on the main thread (the signals observer), where a 10-10 lane's file read froze
  /// the UI. A kept reply is read on the watch's own queue: `feed` returns before the read is done, the read
  /// never runs on the main thread, and the watch's lock — which `feed` and every wait take — is free while it
  /// runs.
  @MainActor
  func testAKeptReplyIsReadOffTheFeedingThreadAndOutsideTheWatchsLock() async throws {
    XCTAssertTrue(Self.isOnMainThread(), "the test feeds the watch as the App does")
    let events = try events(of: try requestTurn(reply: Self.handoff))
    let replies = SlowReplies(reply: Data(Self.handoff.utf8), other: successor)
    let watch = RotationTurnWatch(replies: replies)
    replies.watch = watch

    let started = Date()
    watch.feed(events, of: agent)
    let feedSeconds = Date().timeIntervalSince(started)

    XCTAssertLessThan(feedSeconds, 0.25, "feed waited for the file read")
    let end = await Self.end(of: .promptHolding(Self.nonce), watch, agent: agent)
    XCTAssertEqual(end, .finished(Self.handoff))
    XCTAssertEqual(replies.isReadOnMainThread, false)
    XCTAssertEqual(replies.isLockFreeDuringRead, true)
  }
}

/// The same, end to end over fake CLIs on real PTYs (the F3 harness): Rotate Now on a session whose handoff runs
/// past 1 KB and whose transcript never gets a `turn_duration` (no transcript at all, or one with no such record).
final class RotationReplyCaptureFakeCLITests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private let handoffNonce = RotationFakeCLIHarness.nonces[0]
  private let readinessNonce = RotationFakeCLIHarness.nonces[1]

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  private var keptFiles: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: harness.layout.repliesFolder(harness.agentID).path)) ?? []
  }

  /// Every status the run published, in order, without repeats: its phase, its wait and its last rollback.
  private func statusTrail() -> [String] {
    var trail: [String] = []
    for status in harness.statuses {
      let entry = "\(status.phase) wait=\(status.wait.map { "\($0)" } ?? "-") last=\(status.lastRollback.map { "\($0)" } ?? "-")"
      if trail.last != entry { trail.append(entry) }
    }
    return trail
  }

  /// The predecessor's spool as "event prompt-id @seconds-into-the-run", for a failed run's message.
  private func spoolEvents() -> [String] {
    let lines = harness.read("a.jsonl").split(separator: "\n")
    let first = lines.first.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["at"] as? Double } ?? 0
    return lines.map { line in
      let fields = (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]) ?? [:]
      let at = (fields["at"] as? Double).map { String(format: "%.2f", $0 - first) } ?? "?"
      return "\(fields["event"] ?? "?") \(fields["prompt_id"] ?? "-") @\(at)"
    }
  }

  /// ⟲ The whole rotation: the request is typed once, the 2.4 KB handoff is read at its `Stop`, the successor
  /// gets it in its kickoff and confirms with a reply that also runs past 1 KB, the cutover wins and the
  /// predecessor is retired. Nothing is left in `replies/`.
  func testRotateNowWithALongHandoffAndNoTurnDurationHandsOff() async throws {
    let handoff = ([RotationTemplates.handoffBegin(handoffNonce), "Goal: fix the parser."]
      + Array(repeating: "Next: a line of the handoff that is long enough to matter.", count: 40)
      + ["STATUS: done", RotationTemplates.handoffEnd(handoffNonce)]).joined(separator: "\n")
    let ready = (Array(repeating: "I have read the handoff and will pick up the parser work next.", count: 30)
      + [RotationTemplates.readyLine(readinessNonce)]).joined(separator: "\n")
    XCTAssertGreaterThan(handoff.utf8.count, 2 * SignalSpool.replyHeadBytes)
    XCTAssertGreaterThan(ready.utf8.count, SignalSpool.replyHeadBytes)
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: handoffNonce)],
        generation: 1),
      to: "a-enter1.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": handoff, "background_tasks": []],
        generation: 1),
      to: "a-enter1-reply.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": ready, "background_tasks": []],
        generation: 2),
      to: "b-after-start.lines")
    XCTAssertEqual(keptFiles.count, 2, "the helper kept both long replies")

    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)
    let didRotate = await harness.tick(until: { self.harness.statuses.last?.phase == .rotated }, within: 40)

    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRotate, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    let kickoff = try XCTUnwrap(harness.kickoffs.first)
    XCTAssertTrue(kickoff.contains("Goal: fix the parser."), kickoff)
    XCTAssertTrue(kickoff.contains("STATUS: done"), "the handoff's end is in the kickoff too")
    XCTAssertEqual(harness.adopted, 1)
    harness.turnWatch.waitForReplyReads()
    XCTAssertEqual(keptFiles, [], "both kept replies were taken")
    XCTAssertFalse(FileManager.default.fileExists(atPath: harness.file("transcript-1.jsonl").path), "no transcript, no turn_duration")
    // review-install's end-to-end probe, turned right: the request was typed once, and its whole reply reached
    // the Stop hook.
    let request = RotationTemplates.handoffRequest(nonce: handoffNonce)
    XCTAssertEqual(harness.read("a-stdin.log"), "\u{1B}[200~" + request + "\u{1B}[201~" + "\r")
    XCTAssertTrue(harness.read("a.jsonl").contains("\"reply_length\":\(handoff.utf8.count)"))
  }

  /// ⟲ The V1n session end to end (Claude 2.1.296, a teammate alive). The predecessor's transcript is there and
  /// never gets a `turn_duration`, so each `Stop` of a request waits its 10 s; and right after the handoff's
  /// `Stop` the teammate's idle notice adds a second `Stop` of the request's prompt, with a plain reply. That
  /// handoff is stale (review-rot4 MUST-1): the first try goes back to the safe point — no successor, no failed
  /// try — and the run asks again at once. The second request's turn ends with its handoff, and the rotation
  /// hands off with THAT one.
  ///
  /// The test follows the run to its end and reads what stays: the phases, the two typed requests, the kickoff.
  /// It does not wait for the hold's own status between the two tries: the coordinator publishes that one only
  /// when no observation lands between the rollback's last steps, and at a safe point the next observation
  /// starts the retry first (review-rot4 L-B: that wait failed 3 full-suite runs in 5).
  func testRotateNowTriesAgainAfterAnIdleNoticeMadeTheAgentGoOnAndThenHandsOff() async throws {
    let staleNonce = RotationFakeCLIHarness.nonces[0]
    let retryNonce = RotationFakeCLIHarness.nonces[1]
    let readyNonce = RotationFakeCLIHarness.nonces[2]
    func handoff(_ nonce: String, goal: String) -> String {
      ([RotationTemplates.handoffBegin(nonce), goal]
        + Array(repeating: "Next: a line of the handoff that is long enough to matter.", count: 40)
        + ["STATUS: done", RotationTemplates.handoffEnd(nonce)]).joined(separator: "\n")
    }
    // No task is listed on the Stops: a session that lists a live teammate is held before it rotates (lane-cl4).
    func stop(_ promptID: String, _ reply: String) throws -> String {
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": promptID, "last_assistant_message": reply, "stop_hook_active": false,
         "background_tasks": []], generation: 1)
    }
    func request(_ promptID: String, _ nonce: String) throws -> String {
      try harness.hook(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": promptID, "prompt": RotationTemplates.handoffRequest(nonce: nonce)],
        generation: 1)
    }
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(try request("req", staleNonce), to: "a-enter1.lines")
    try harness.write(
      try stop("req", handoff(staleNonce, goal: "Goal: the plan before the teammate's report.")) + stop("req", "peer-ok"),
      to: "a-enter1-reply.lines")
    try harness.write(try request("req2", retryNonce), to: "a-enter2.lines")
    try harness.write(
      try stop("req2", handoff(retryNonce, goal: "Goal: the plan with the teammate's report.")), to: "a-enter2-reply.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": RotationTemplates.readyLine(readyNonce),
         "background_tasks": []], generation: 2),
      to: "b-after-start.lines")

    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    // The session's first turn ends before its transcript is there, so only the requests' Stops wait.
    let isAtPrompt = await harness.tick(
      until: {
        if case .atPrompt? = self.harness.pane(of: self.harness.predecessor)?.monitor.current.signals.machine.state { return true }
        return false
      }, within: 20)
    XCTAssertTrue(isAtPrompt)
    try harness.write("{\"type\":\"summary\"}\n", to: "transcript-1.jsonl")
    let started = Date()
    await harness.tick(owner: .rotateNow)
    let didRotate = await harness.tick(until: { self.harness.statuses.last?.phase == .rotated }, within: 90)

    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(
      didRotate,
      "phases: \(phases); writes: \(harness.writeOutcomes); spool: \(spoolEvents()); statuses: \(statusTrail())")
    XCTAssertEqual(
      phases.filter { $0 != .awaitingSafePoint && $0 != .pending },
      [.requestingHandoff, .rolledBack, .requestingHandoff, .spinningUp, .seeding, .awaitingReady, .paused, .cutover, .retiring, .rotated],
      "the first try went back before any successor; the second handed off")
    XCTAssertEqual(harness.writeOutcomes.count, 2, "\(harness.writeOutcomes)")
    XCTAssertTrue(harness.writeOutcomes.allSatisfy { $0.hasPrefix("recorded") }, "both requests were typed and recorded: \(harness.writeOutcomes)")
    XCTAssertFalse(
      harness.statuses.contains { $0.lastRollback.map(RotationNotices.isFailure) ?? false },
      "the first try is no failed try: \(statusTrail())")
    XCTAssertTrue(
      harness.statuses.compactMap(\.lastRollback).allSatisfy { $0 == .keptWorkingAfterHandoff },
      "the only rollback the pane showed says the session kept working after its handoff (Q121): \(statusTrail())")
    XCTAssertTrue(harness.statuses.contains { $0.lastRollback == .keptWorkingAfterHandoff }, "\(statusTrail())")
    XCTAssertGreaterThan(Date().timeIntervalSince(started), 20, "each request's last Stop waited for word of its turn's end")
    XCTAssertEqual(harness.kickoffs.count, 1, "one successor, for the second handoff")
    let kickoff = try XCTUnwrap(harness.kickoffs.first)
    XCTAssertTrue(kickoff.contains("Goal: the plan with the teammate's report."), kickoff)
    XCTAssertFalse(kickoff.contains("the plan before the teammate's report"), "the stale handoff was never taken")
    XCTAssertFalse(kickoff.contains("peer-ok"))
    XCTAssertEqual(harness.adopted, 1)
    harness.turnWatch.waitForReplyReads()
    XCTAssertEqual(keptFiles, [], "both kept handoffs were read and removed")
  }
}
