import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F3 #7 (live legs run headed by corc4 after merge; these are their fake-CLI form) and
/// F3 #8: a manual Rotate Now through handoff, kickoff, readiness, cutover and retire; a forced rollback;
/// "You typed in this session — rotation stopped"; and a handoff request that hits "Prompt is too long".
final class RotationFakeCLITests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private let handoffNonce = RotationFakeCLIHarness.nonces[0]
  private let readinessNonce = RotationFakeCLIHarness.nonces[1]

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  // MARK: Scripts

  private var request: String { RotationTemplates.handoffRequest(nonce: handoffNonce) }

  private var handoffReply: String {
    [
      RotationTemplates.handoffBegin(handoffNonce), "Goal: fix the parser.", "Done: step one.", "Next: step two.",
      "STATUS: done", RotationTemplates.handoffEnd(handoffNonce),
    ].joined(separator: "\n")
  }

  /// The predecessor: its start, the request's record at Enter, then `reply` (held when `holdsReply`).
  private func setUpPredecessor(reply: [[String: Any]]?, holdsReply: Bool = false, record: String? = nil) throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": record ?? request], generation: 1),
      to: "a-enter1.lines")
    if let reply { try harness.write(try reply.map { try harness.hook($0, generation: 1) }.joined(), to: "a-enter1-reply.lines") }
    if holdsReply { try harness.write("", to: "a-enter1.hold") }
  }

  /// The successor: its kickoff turn starts at once; it confirms the handoff unless `isSilent`.
  private func setUpSuccessor(isSilent: Bool = false, readyLine: String? = nil) throws {
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
    guard !isSilent else { return }
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": readyLine ?? RotationTemplates.readyLine(readinessNonce),
         "background_tasks": []], generation: 2),
      to: "b-after-start.lines")
  }

  private func stop(_ reply: String) -> [String: Any] {
    ["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": reply, "background_tasks": []]
  }

  private func startAndRotateNow(collector: any HandoffInputCollector = RotationFakeCLIHarness.NoCollector()) async throws {
    try await harness.startPredecessor()
    harness.makeCoordinator(collector: collector)
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)
  }

  private var status: RotationStatus { harness.statuses.last ?? .nominal }

  private func describe() async -> String {
    "phases: \(await harness.coordinator.phaseHistory); status: \(status)"
  }

  private func bannerText() -> String? {
    RotationBanners.display(status, facts: RotationBannerFacts(percent: nil, mode: .automatic), time: { _ in "" }).banner?.text
  }

  // MARK: Rotate Now

  /// ⟲ Rotate Now: one handoff request typed into the predecessor (a paste, then one guarded Enter), its
  /// reply captured, the successor launched with the handoff and the readiness nonce as its kickoff and
  /// nothing typed into it, then the cutover in the journal, adopt, and the predecessor ended by signal.
  func testRotateNowHandsOffToAFreshSessionAndRetiresThePredecessor() async throws {
    try setUpPredecessor(reply: [stop(handoffReply)])
    try setUpSuccessor()
    try await startAndRotateNow()

    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 30)
    let note = await describe()
    XCTAssertTrue(didRotate, note)

    let phases = await harness.coordinator.phaseHistory
    XCTAssertEqual(
      phases.filter { $0 != .awaitingSafePoint && $0 != .pending },
      [.requestingHandoff, .spinningUp, .seeding, .awaitingReady, .paused, .cutover, .retiring, .rotated])
    let load = await harness.store.load()
    let lineage = try XCTUnwrap(load.lineage)
    XCTAssertEqual(lineage.activeGeneration, harness.successor.generation)
    XCTAssertEqual(lineage.active?.conversation, ConversationID("conv-2"))
    XCTAssertTrue(try XCTUnwrap(lineage.record(of: .first)).isRetired)
    XCTAssertNotNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit, "the predecessor still runs")
    XCTAssertEqual(
      harness.read("a-stdin.log"), "\u{1B}[200~" + request + "\u{1B}[201~" + "\r",
      "exactly the request's paste and one Enter reached the predecessor (I17, I26)")
    XCTAssertEqual(harness.read("b-stdin.log"), "", "nothing is typed into the successor (A7)")
    let kickoff = try XCTUnwrap(harness.kickoffs.first)
    XCTAssertTrue(kickoff.contains("Goal: fix the parser."), kickoff)
    XCTAssertTrue(kickoff.contains(RotationTemplates.readyLine(readinessNonce)), kickoff)
    XCTAssertEqual(harness.turnNotes, [true], "the request's turn is a rotation turn (PF11)")
    XCTAssertEqual(harness.adopted, 1)
    let saved = try XCTUnwrap(status.handoffFile)
    XCTAssertTrue(try String(contentsOf: saved, encoding: .utf8).contains("Goal: fix the parser."))
    XCTAssertEqual(bannerText(), "Rotated. The fresh session confirmed the handoff.")
  }

  /// ⟲ Envelope ruling (2026-11-11): the readers accept the old words for good. A session an older build started answers its
  /// handoff request in `COMMANDOS-HANDOFF-BEGIN` / `-END` and its successor's kickoff with `COMMANDOS-READY`, and the request's
  /// record reads "CommandOS rotation …". The rotation still completes, end to end over the fake CLIs. (Every other fake
  /// here answers in today's words.)
  func testAStandInThatAnswersInTheOldWordsStillRotates() async throws {
    let oldRequest = request.replacingOccurrences(of: CorcWords.rotation.current, with: CorcWords.rotation.legacy)
      .replacingOccurrences(of: CorcWords.handoffBegin.current, with: CorcWords.handoffBegin.legacy)
      .replacingOccurrences(of: CorcWords.handoffEnd.current, with: CorcWords.handoffEnd.legacy)
    let oldReply = [
      "\(CorcWords.handoffBegin.legacy) \(handoffNonce)", "Goal: fix the parser.", "Next: step two.", "STATUS: done",
      "\(CorcWords.handoffEnd.legacy) \(handoffNonce)",
    ].joined(separator: "\n")
    XCTAssertTrue(oldReply.hasPrefix("COMMANDOS-HANDOFF-BEGIN "), oldReply)
    XCTAssertTrue(oldRequest.hasPrefix("CommandOS rotation "), oldRequest)
    try setUpPredecessor(reply: [stop(oldReply)], record: oldRequest)
    try setUpSuccessor(readyLine: "\(CorcWords.ready.legacy) \(readinessNonce)")
    XCTAssertTrue("\(CorcWords.ready.legacy) \(readinessNonce)".hasPrefix("COMMANDOS-READY "))
    try await startAndRotateNow()

    let didRotate = await harness.tick(until: { self.status.phase == .rotated }, within: 30)
    let note = await describe()
    XCTAssertTrue(didRotate, note)
    let kickoff = try XCTUnwrap(harness.kickoffs.first)
    XCTAssertTrue(kickoff.contains("Goal: fix the parser."), kickoff)
    XCTAssertEqual(bannerText(), "Rotated. The fresh session confirmed the handoff.")
  }

  // MARK: Forced rollback

  /// ⟲ The successor is killed during `awaitingReady`: the rotation rolls back at once (not at the
  /// 5-minute deadline) — the predecessor keeps its generation, runs on, and its hold and lock lift.
  func testKillingTheSuccessorDuringAwaitingReadyRollsBack() async throws {
    try setUpPredecessor(reply: [stop(handoffReply)])
    try setUpSuccessor(isSilent: true)
    try await startAndRotateNow()

    let isAwaiting = await harness.tick(until: { await self.harness.hasPhase(.awaitingReady) }, within: 30)
    let note = await describe()
    XCTAssertTrue(isAwaiting, note)
    let successor = try XCTUnwrap(harness.pane(of: harness.successor))
    let killedAt = Date()
    kill(successor.pane.session.childPID, SIGKILL)
    let didRollBack = await harness.tick(until: { self.status.phase == .rolledBack }, within: 20)

    let rolledNote = await describe()
    XCTAssertTrue(didRollBack, rolledNote)
    XCTAssertLessThan(Date().timeIntervalSince(killedAt), 20)
    XCTAssertEqual(status.lastRollback, .successorEnded)
    let load = await harness.store.load()
    let lineage = try XCTUnwrap(load.lineage)
    XCTAssertEqual(lineage.activeGeneration, .first)
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the predecessor keeps running (I5)")
    XCTAssertFalse(predecessor.monitor.current.isRotationHold)
    XCTAssertFalse(predecessor.monitor.current.isInputLocked)
    XCTAssertEqual(
      bannerText(), "Rotation didn't finish: the fresh session ended before it confirmed the handoff. This session keeps working.")
  }

  // MARK: You typed

  /// ⟲ A9: Chase types in the predecessor after the handoff request: the rotation stops, no successor
  /// starts, and the pane says "You typed in this session — rotation stopped."
  func testTypingInThePredecessorStopsTheRotation() async throws {
    try setUpPredecessor(reply: [stop(handoffReply)], holdsReply: true)
    try setUpSuccessor()
    try await startAndRotateNow()

    let isRequested = await harness.tick(until: { self.harness.turnNotes == [true] }, within: 30)
    let note = await describe()
    XCTAssertTrue(isRequested, note)
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    harness.monitors.recordUserInput(pane: predecessor.pane.id, isSubmitKey: false)
    let didRollBack = await harness.tick(until: { self.status.phase == .rolledBack }, within: 20)
    try harness.write("", to: "a-enter1.go")

    let rolledNote = await describe()
    XCTAssertTrue(didRollBack, rolledNote)
    XCTAssertEqual(status.lastRollback, .youTyped)
    XCTAssertEqual(harness.kickoffs, [], "no successor starts")
    XCTAssertEqual(bannerText(), "You typed in this session — rotation stopped.")
    XCTAssertFalse(predecessor.monitor.current.isRotationHold, "the hold lifts")
  }

  /// ⟲ review-f3 round 3 N1 end to end (CT-76): the handoff turn asks for a permission; Chase approves
  /// it, then types a draft while the tool runs, before any hook line ends the dialog. The rotation
  /// stops; the predecessor, with the draft, is never retired.
  func testADraftTypedAfterApprovingTheHandoffTurnsPromptIsNeverRetired() async throws {
    try setUpPredecessor(reply: [stop(handoffReply)], holdsReply: true)
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": request], generation: 1)
        + harness.hook(["hook_event_name": "PermissionRequest", "tool_name": "Bash"], generation: 1),
      to: "a-enter1.lines")
    try setUpSuccessor()
    try await startAndRotateNow()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    let isAsking = await harness.tick(
      until: { predecessor.monitor.current.signals.machine.state == .awaitingPermission }, within: 30)
    let note = await describe()
    XCTAssertTrue(isAsking, note)

    harness.monitors.recordUserInput(pane: predecessor.pane.id, isSubmitKey: true)
    await harness.tick()
    harness.monitors.recordUserInput(pane: predecessor.pane.id, isSubmitKey: false)
    try harness.write("", to: "a-enter1.go")
    let didRollBack = await harness.tick(until: { self.status.phase == .rolledBack }, within: 20)

    let rolledNote = await describe()
    XCTAssertTrue(didRollBack, rolledNote)
    XCTAssertEqual(status.lastRollback, .youTyped, "A9 sees the draft typed after the approval")
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the pane with the draft was retired")
    XCTAssertEqual(harness.adopted, 0)
  }

  // MARK: A process nobody named

  /// ⟲ review-f3 B3 end to end: the predecessor starts a background process in its handoff turn. The
  /// cutover's rescan finds it twice, 2 s apart: the rotation goes back to the safe point, whose banner
  /// names it — it is never stopped unnamed, and the predecessor is never retired.
  func testAProcessStartedInTheHandoffTurnIsNamedNotStopped() async throws {
    try setUpPredecessor(reply: [stop(handoffReply)])
    try harness.write("", to: "a-enter1.spawn")
    try setUpSuccessor()
    try await startAndRotateNow()

    let isNamed = await harness.tick(
      until: {
        guard case .backgroundProcesses(let named)? = self.status.wait else { return false }
        return named.map(\.name) == ["sleep"]
      }, within: 40)

    let note = await describe()
    XCTAssertTrue(isNamed, note)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(phases.contains(.paused), "\(phases)")
    XCTAssertFalse(phases.contains(.cutover), "\(phases)")
    XCTAssertEqual(harness.adopted, 0)
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the predecessor was retired")
    let stillRuns = await harness.backgroundProcesses(of: predecessor.pane)
    XCTAssertEqual(stillRuns.map(\.name), ["sleep"], "the process still runs")
    XCTAssertEqual(
      bannerText(), "Waiting for 1 background process: sleep. Rotate Anyway stops it.")
  }

  // MARK: The 90 % mark

  /// ⟲ headed-89 U6, end to end on a real process tree: the predecessor's session starts a job in its handoff turn, in a group of its own, and the reading is past the mark. The run never
  /// stops it: it waits, and the fresh session takes the cell only once the process has ended by itself. Nothing names it, in the kickoff or on the owner's line. (The CLI's own hook is
  /// no background process at all: `RotationCLIHelperTests`.)
  func testTheMarkWaitsForARealLateProcessAndNeverStopsIt() async throws {
    try setUpPredecessor(reply: [stop(handoffReply)])
    try harness.write("exec /bin/sleep 6", to: "a-enter1.spawn")
    try setUpSuccessor()
    try await harness.startPredecessor()
    harness.makeCoordinator(collector: RotationFakeCLIHarness.NoCollector())
    await harness.coordinator.load()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    harness.setReadingFraction(0.95)
    var pid: Int32?
    var adoptedWhileItRan = 0

    let didRotate = await harness.tick(
      until: {
        if pid == nil { pid = await self.harness.backgroundProcesses(of: predecessor.pane).first?.pid }
        if let pid, kill(pid, 0) == 0 { adoptedWhileItRan = max(adoptedWhileItRan, self.harness.adopted) }
        return self.status.phase == .rotated
      }, within: 40)

    let note = await describe()
    XCTAssertTrue(didRotate, note)
    XCTAssertNotNil(pid, "the process never showed")
    XCTAssertEqual(adoptedWhileItRan, 0, "the fresh session took the cell while the late process ran")
    XCTAssertNil(status.stoppedNote, "claimed a process that started late")
    XCTAssertFalse(harness.kickoffs.last?.contains("still running") ?? true, harness.kickoffs.last ?? "")
    XCTAssertEqual(harness.adopted, 1)
    XCTAssertNotNil(predecessor.pane.activity.snapshot().exit, "the predecessor still runs")
  }

  // MARK: Context full (fold B)

  /// ⟲ Fold B crossing: the handoff request's own turn fails with "Prompt is too long". The rotation rolls back
  /// and the full context asks, on Automatic too (Q115); Start Fresh Session builds the handoff from the
  /// transcript — nothing more is typed into the full session (I30). When the fresh session can't start, the
  /// dead pane stays with its banner, and nothing tries again by itself.
  func testAPromptTooLongHandoffTurnAsksThenBuildsTheHandoffAndARollbackKeepsTheDeadPane() async throws {
    let failure: [String: Any] = [
      "hook_event_name": "StopFailure", "prompt_id": "req", "error": "invalid_request",
      "last_assistant_message": "Prompt is too long", "error_details": "prompt is too long: 210000 tokens > 200000",
    ]
    try setUpPredecessor(reply: [failure])
    try writeTranscript()
    harness.launchFailure = "it exited"
    try await startAndRotateNow(collector: TranscriptCollector(path: harness.file("transcript-1.jsonl").path))
    try await harness.startFreshSessionWhenAsked(within: 30)

    let didFail = await harness.tick(until: { self.status.lastRollback == .successorDidNotStart("it exited") }, within: 30)
    let note = await describe()
    XCTAssertTrue(didFail, note)
    let didRetry = await harness.tick(until: { self.harness.kickoffs.count > 1 }, within: 2)
    XCTAssertFalse(didRetry, "a full context started another fresh session by itself: \(note)")

    let phases = await harness.coordinator.phaseHistory
    XCTAssertEqual(phases.filter { $0 == .requestingHandoff }.count, 1, "one handoff request, then the built path")
    XCTAssertEqual(harness.kickoffs.count, 1, "the owner's one Start Fresh Session")
    let kickoff = try XCTUnwrap(harness.kickoffs.first)
    XCTAssertTrue(kickoff.contains("Build the parser"), kickoff)
    XCTAssertTrue(kickoff.contains(CommandOSHandoffBuilder.label), kickoff)
    XCTAssertEqual(status.lastRollback, .successorDidNotStart("it exited"))
    XCTAssertTrue(status.isContextFull)
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the dead pane stays")
    XCTAssertEqual(
      bannerText(), "Context is full and the fresh session didn't start: the fresh session didn't start (it exited).")
    let buttons = RotationBanners.display(status, facts: RotationBannerFacts(percent: nil, mode: .automatic), time: { _ in "" })
      .banner?.buttons.map(\.action)
    XCTAssertEqual(buttons, [.startFreshSession, .showDetails])
    XCTAssertEqual(
      harness.read("a-stdin.log"), "\u{1B}[200~" + request + "\u{1B}[201~" + "\r",
      "after the full context nothing more was typed (I30)")
  }

  private func writeTranscript() throws {
    let records: [[String: Any]] = [
      ["type": "user", "isSidechain": false, "promptId": "p1", "timestamp": "2026-10-07T12:00:00.000Z",
       "message": ["role": "user", "content": "Build the parser"]],
      ["type": "assistant", "isSidechain": false, "timestamp": "2026-10-07T12:00:01.000Z",
       "message": ["id": "m1", "content": [["type": "text", "text": "Step one is done."]]]],
    ]
    let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
    try harness.write(lines.joined(separator: "\n") + "\n", to: "transcript-1.jsonl")
  }

  /// The built handoff's transcript side, as `AgentHandoffInputs` reads it.
  private struct TranscriptCollector: HandoffInputCollector {
    let path: String

    func collect(for agent: AgentRef) async throws -> HandoffBuilderInput {
      HandoffBuilderInput(entries: try HandoffTranscript.entries(path: path, provider: .claude), reason: "The context is full")
    }
  }
}
