import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// C0b2 deltas 1 and 2 end to end (codex-cli 0.161.0, the live G1 → G2 records of
/// `docs/evidence/codex-0161-reprobe/rollout-turns.jsonl`): a goal continuation Codex starts in a
/// rotation's predecessor reaches the coordinator through the pane's signals and the rotation's fold as
/// a turn no one typed, and sends the run back to the safe point before its cutover — never "You typed",
/// never a retire. Real `AgentPaneSignals`, `RotationPaneFold` and `RotationCoordinator`; fakes for the
/// pane control, the launcher and the turn ends.
final class CodexGoalRotationTests: XCTestCase {
  private var folders: [URL] = []

  override func tearDown() {
    folders.forEach { try? FileManager.default.removeItem(at: $0) }
    folders = []
    super.tearDown()
  }

  /// G1: the owner's prompt asks for a goal, its reply, its `task_complete` (live shapes, texts cut).
  private let g1 = [
    #"{"timestamp": "2026-10-09T00:36:47.932Z", "type": "event_msg", "payload": {"type": "task_started", "turn_id": "00000000-0000-4000-8000-000000c0b24c", "root_turn_id": "00000000-0000-4000-8000-000000c0b24c", "started_at": 1791506207, "model_context_window": 258400}}"#,
    #"{"timestamp": "2026-10-09T00:36:48.138Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "CommandOS probe: call the create_goal tool now."}], "internal_chat_message_metadata_passthrough": {"turn_id": "00000000-0000-4000-8000-000000c0b24c", "content_item_kinds": ["user.text"]}}}"#,
    #"{"timestamp": "2026-10-09T00:36:50.324Z", "type": "event_msg", "payload": {"type": "task_complete", "turn_id": "00000000-0000-4000-8000-000000c0b24c", "last_agent_message": "ONE"}}"#,
  ]

  /// G2: 7 ms later, no input: the continuation, its root G1, opened with Codex's template.
  private let g2 = [
    #"{"timestamp": "2026-10-09T00:36:50.331Z", "type": "event_msg", "payload": {"type": "task_started", "turn_id": "00000000-0000-4000-8000-000000c0b25c", "root_turn_id": "00000000-0000-4000-8000-000000c0b24c", "started_at": 1791506210, "model_context_window": 258400}}"#,
    #"{"timestamp": "2026-10-09T00:36:50.339Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.\n</codex_internal_context>"}], "internal_chat_message_metadata_passthrough": {"turn_id": "00000000-0000-4000-8000-000000c0b25c", "content_item_kinds": ["goal.internal_context"]}}}"#,
  ]

  /// C0b3 delta 1 (GR, live shapes): a goal turn whose root is itself — a resume's, an owner's `/goal`'s —
  /// its `task_started`, then the goal's own item 1.9 s later.
  private let rootGoalTurn = [
    #"{"timestamp": "2026-10-09T00:36:51.000Z", "type": "event_msg", "payload": {"type": "task_started", "turn_id": "00000000-0000-4000-8000-000000c0b302", "root_turn_id": "00000000-0000-4000-8000-000000c0b302", "started_at": 1791506211, "model_context_window": 258400}}"#,
    #"{"timestamp": "2026-10-09T00:36:52.937Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.\n</codex_internal_context>"}], "internal_chat_message_metadata_passthrough": {"turn_id": "00000000-0000-4000-8000-000000c0b302", "content_item_kinds": ["goal.internal_context"]}}}"#,
  ]

  /// ⟲ The run waits for its successor's readiness when G2 starts in the predecessor: the fold reports
  /// the start, the coordinator goes back to the safe point with its own reason, and no cutover is ever
  /// written — even once the successor confirms.
  func testAGoalContinuationInThePredecessorStopsTheRunBeforeItsCutover() async throws {
    try await assertStopsTheRunBeforeItsCutover(g2)
  }

  /// ⟲ (C0b3 delta 1) The same for a goal turn whose root is itself: its goal item tells the fold, so the
  /// run stops at once, before its cutover.
  func testAGoalTurnWhoseRootIsItselfStopsTheRunBeforeItsCutover() async throws {
    try await assertStopsTheRunBeforeItsCutover(rootGoalTurn)
  }

  private func assertStopsTheRunBeforeItsCutover(_ goalTurn: [String]) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-goal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    try Data().write(to: folder.appendingPathComponent("signals.jsonl"))
    try Data((g1.joined(separator: "\n") + "\n").utf8).write(to: rollout)

    let agent = AgentID()
    let predecessor = AgentRef(agentID: agent, generation: .first)
    var signals = AgentPaneSignals(
      .init(
        agent: "agent-goal", generation: 1, subscription: .codexPersonal,
        spoolPath: folder.appendingPathComponent("signals.jsonl").path, launchedAt: Date(timeIntervalSince1970: 0),
        launchVersion: "0.161.0", expectsStatusLine: false)
    ).followingCLIFile(rollout.path) { _ in Date(timeIntervalSince1970: 1) }
    let before = signals.draining(now: Self.now)
    signals = before.signals
    var fold = RotationPaneFold(provider: .codex).applying(before.events, lastPromptInputAt: nil).fold

    let rotation = try await GoalRotation.make(agent: agent)
    await rotation.coordinator.observe(rotation.observation(of: predecessor))
    let isWaitingForReady = await rotation.turnEnds.firstAsked.wait(seconds: 10)
    XCTAssertTrue(isWaitingForReady, "the run never reached its successor's readiness")

    let handle = try FileHandle(forWritingTo: rollout)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((goalTurn.joined(separator: "\n") + "\n").utf8))
    try handle.close()
    let after = signals.draining(now: Self.now)
    let step = fold.applying(after.events, lastPromptInputAt: after.signals.machine.lastPromptInputAt)
    fold = step.fold
    XCTAssertEqual(step.activity, [.turnStartedOnItsOwn])
    for found in step.activity { await rotation.coordinator.activity(found, of: predecessor) }
    rotation.turnEnds.releaseFirst.signal()
    let status = await rotation.coordinator.waitForRun()

    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .notAtPrompt(RotationRollback.turnStartedOnItsOwn.description))
    let loaded = await rotation.store.load()
    XCTAssertEqual(loaded.lineage?.activeGeneration, .first, "the cutover was written")
    XCTAssertEqual(rotation.control.ended, [AgentRef(agentID: agent, generation: Generation(rawValue: 2)!)])
    XCTAssertNotEqual(status.wait, .stoppedByYourInput, "no one typed")
  }

  /// ⟲ review-cx3 delta S-a: G2 starts 7 ms after the handoff turn (G1 here) ends. The look right after
  /// the capture reads the pane's own rollout — G2 running — and the run goes back to the safe point with
  /// ZERO successor launches: the goal costs the handoff turn only.
  func testAGoalContinuationAfterTheHandoffTurnLaunchesNoSuccessor() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-goal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let rollout = folder.appendingPathComponent("rollout.jsonl")
    try Data().write(to: folder.appendingPathComponent("signals.jsonl"))
    try Data(((g1 + g2).joined(separator: "\n") + "\n").utf8).write(to: rollout)
    let pane = PaneBox(
      AgentPaneSignals(
        .init(
          agent: "agent-goal", generation: 1, subscription: .codexPersonal,
          spoolPath: folder.appendingPathComponent("signals.jsonl").path, launchedAt: Date(timeIntervalSince1970: 0),
          launchVersion: "0.161.0", expectsStatusLine: false)
      ).followingCLIFile(rollout.path) { _ in Date(timeIntervalSince1970: 1) })

    let agent = AgentID()
    let predecessor = AgentRef(agentID: agent, generation: .first)
    let rotation = try await GoalRotation.make(agent: agent, turnLook: { pane.turnSettle(now: Self.now) })
    await rotation.coordinator.observe(rotation.observation(of: predecessor))
    let status = await rotation.coordinator.waitForRun()

    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .notAtPrompt(RotationRollback.turnStartedOnItsOwn.description))
    XCTAssertEqual(rotation.launcher.launches, 0, "a successor launch was spent")
    let loaded = await rotation.store.load()
    XCTAssertEqual(loaded.lineage?.activeGeneration, .first)
  }

  private static let now = Date(timeIntervalSince1970: 1_791_506_215)
}

/// One pane's signals, drained on each look as the App's seam drains its monitor.
private final class PaneBox: @unchecked Sendable {
  private let lock = NSLock()
  private var signals: AgentPaneSignals

  init(_ signals: AgentPaneSignals) { self.signals = signals }

  func turnSettle(now: Date) -> TurnSettle {
    lock.withLock {
      signals = signals.draining(now: now).signals
      return signals.machine.turnSettle(now: now)
    }
  }
}

/// One Codex agent's rotation over fakes: a first generation in an in-memory journal, a pane control
/// that records every write as recorded, a launcher that starts and adopts, and turn ends that answer
/// the handoff at once and the successor's readiness only once released.
private struct GoalRotation {
  let store: LineageStore
  let control: GoalControl
  let launcher: GoalLauncher
  let turnEnds: GoalTurnEnds
  let coordinator: RotationCoordinator

  static let nonces = ["1111111111111111", "2222222222222222"]

  static func make(agent: AgentID, turnLook: @escaping @Sendable () -> TurnSettle = { .settled }) async throws
    -> GoalRotation
  {
    let store = LineageStore(journal: InMemoryEventJournal())
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .codexPersonal, model: "gpt-6-luna",
      conversation: ConversationID("rollout-1"))
    _ = try await store.append(
      [LineageEvent(at: Date(), change: .generationStarted(start))], onto: .empty, commandID: UUID())
    let control = GoalControl(turnLook: turnLook)
    let launcher = GoalLauncher()
    let turnEnds = GoalTurnEnds()
    let nonce = NonceQueue(Self.nonces)
    let environment = RotationEnvironment(
      store: store, arbiter: AgentAutomationArbiter(agent: agent), control: control, launcher: launcher,
      turnEnds: turnEnds, archive: GoalArchive(), collector: RotationFakeCLIHarness.NoCollector(),
      messages: RotationFakeCLIHarness.NoMessages(), makeNonce: { nonce.next() })
    let coordinator = RotationCoordinator(agent: agent, environment: environment)
    await coordinator.load()
    return GoalRotation(store: store, control: control, launcher: launcher, turnEnds: turnEnds, coordinator: coordinator)
  }

  func observation(of agent: AgentRef) -> RotationObservation {
    RotationObservation(
      agent: agent,
      reading: RotationReading(
        generation: agent.generation, fraction: 0.95, usedTokens: 245_480, windowTokens: 258_400, confidence: .exact,
        source: .rollout, isAfterLastTurnEnd: true),
      work: .none, input: .atPrompt, protectedOperations: [], owner: nil, usagePressure: nil,
      settings: RotationTrigger(minimumNotice: 0))
  }
}

private final class NonceQueue: @unchecked Sendable {
  private let lock = NSLock()
  private var nonces: [String]

  init(_ nonces: [String]) { self.nonces = nonces }

  func next() -> String { lock.withLock { nonces.isEmpty ? "3333333333333333" : nonces.removeFirst() } }
}

private final class GoalControl: RotationSessionControl, @unchecked Sendable {
  private let lock = NSLock()
  private var _ended: [AgentRef] = []
  private let turnLook: @Sendable () -> TurnSettle
  var ended: [AgentRef] { lock.withLock { _ended } }

  init(turnLook: @escaping @Sendable () -> TurnSettle) { self.turnLook = turnLook }

  func write(_ line: String, to agent: AgentRef, lease: AutomationLease) async -> RotationWriteOutcome { .recorded }
  func hold(_ agent: AgentRef) async {}
  func release(_ agent: AgentRef) async {}
  func setPlanModeWait(_ isWaiting: Bool, of agent: AgentRef) async {}
  func lockInput(_ agent: AgentRef) async {}
  func unlockInput(_ agent: AgentRef) async {}
  func unsentInput(_ agent: AgentRef) async -> UnsentInput? { nil }
  func backgroundProcesses(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func helpersInFlight(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func stopPhaseProcesses(of agent: AgentRef) async -> [ProtectedOperation] { [] }
  func turnSettle(of agent: AgentRef, since handoff: HandoffMark) async -> TurnSettle { turnLook() }
  func dependents(of agent: AgentRef) async -> SessionDependents { .none }

  func end(_ agent: AgentRef) async -> Bool {
    lock.withLock { _ended.append(agent) }
    return true
  }

  func end(process: AgentProcessIdentity) async -> Bool { true }
}

private final class GoalLauncher: SuccessorLauncher, @unchecked Sendable {
  private let lock = NSLock()
  private var _launches = 0
  var launches: Int { lock.withLock { _launches } }

  func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle {
    lock.withLock { _launches += 1 }
    return SuccessorHandle(
      agent: request.successor, paneID: UUID(), process: AgentProcessIdentity(pid: 4_242, startMicroseconds: 2),
      conversation: ConversationID("rollout-2"))
  }

  func boundConversation(of successor: SuccessorHandle) async -> ConversationID? { successor.conversation }
  func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome { .adopted(warning: nil) }
  func discard(_ paneID: UUID) async -> Bool { true }
  func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String? { nil }
  func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool { false }
  func launchFolder(replacing predecessor: AgentRef) async -> String? { nil }
}

/// The handoff at once; the successor's readiness only after `releaseFirst`.
private final class GoalTurnEnds: TurnEndSource, @unchecked Sendable {
  let firstAsked = GoalBeacon()
  let releaseFirst = GoalBeacon()

  func turnEnd(of agent: AgentRef, _ turn: TurnSelector) async throws -> SessionRotation.TurnEnd {
    switch turn {
    case .promptHolding(let nonce):
      return .finished(
        "\(RotationTemplates.handoffBegin(nonce))\nGoal: ship it.\nSTATUS: working\n\(RotationTemplates.handoffEnd(nonce))")
    case .first:
      firstAsked.signal()
      _ = await releaseFirst.wait(seconds: 10)
      return .finished(RotationTemplates.readyLine(GoalRotation.nonces[1]))
    }
  }
}

private struct GoalArchive: HandoffArchive {
  func save(_ text: String, of agent: AgentRef, kind: HandoffKind) async throws -> URL {
    URL(fileURLWithPath: "/private/tmp/codex-goal-handoff.md")
  }
}

/// A one-way signal a test waits on, bounded.
private final class GoalBeacon: @unchecked Sendable {
  private let lock = NSLock()
  private var isSet = false

  func signal() { lock.withLock { isSet = true } }

  func wait(seconds: TimeInterval) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if lock.withLock({ isSet }) { return true }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return lock.withLock { isSet }
  }
}
