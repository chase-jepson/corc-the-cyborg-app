import AgentSignalsCore
import AgentStateCore
import Darwin
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// review-install MUST-1: Claude 2.1.296 fires the SESSION's hooks for what happens inside a sub-agent or an
/// in-process teammate, marked only by a top-level `agent_id`. Such a line is never the pane's own turn: a
/// sub-agent's "Prompt is too long" is not the orchestrator's full context, and its tool calls are not the
/// orchestrator's work. Through the helper's own projection, `AgentPaneSignals` and the shipped trigger.
final class ClaudeSubAgentHookRotationTests: XCTestCase {
  private static let agentName = "agent-sub-agent-hooks"
  static let subAgentID = "fake-sub-agent-0001"
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("cl4-sub-agent-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  /// One spool line, as `commandos-agent hook` writes it from this stdin.
  private func line(_ fields: [String: Any], at seconds: TimeInterval, base: Date) throws -> Data {
    var stdin = fields
    stdin["session_id"] = "00000000-0000-4000-8000-000000007003"
    stdin["transcript_path"] = folder.appendingPathComponent("no-such-transcript.jsonl").path
    let data = try JSONSerialization.data(withJSONObject: stdin)
    return ClaudeHookProjection.line(
      stdin: data, event: fields["hook_event_name"] as? String ?? "", agent: Self.agentName, generation: 1,
      at: base.addingTimeInterval(seconds))
  }

  /// A sub-agent's failure as Claude 2.1.296 sends it to the session's hooks: the stdin keys of
  /// `docs/evidence/v1m-claude-loop-local/hook-stdin-2.1.296.jsonl` line 19 (`agent_id`, with the main
  /// session's id, transcript path and prompt id), with the error of a "Prompt is too long" failure.
  static func subAgentOverflow(promptID: String) -> [String: Any] {
    [
      "agent_id": subAgentID, "cwd": "/private/tmp", "effort": ["level": "medium"],
      "error": "invalid_request", "hook_event_name": "StopFailure",
      "last_assistant_message": "Prompt is too long", "prompt_id": promptID,
      "error_details": "prompt is too long: 210000 tokens > 200000 maximum",
    ]
  }

  private func signals(spool: URL, base: Date) -> AgentPaneSignals {
    AgentPaneSignals(
      AgentPaneSignals.Configuration(
        agent: Self.agentName, generation: 1, subscription: .claudePersonal, spoolPath: spool.path,
        launchedAt: base.addingTimeInterval(-1), launchVersion: "2.1.296", expectsStatusLine: false))
  }

  private func reading(_ signals: AgentPaneSignals, now: Date) -> RotationPaneReading {
    let context = VerdictContext(writeGate: signals.writeGate(SignalSupport()), terminal: signals.terminal)
    let holds = signals.machine.injectionVerdict(for: .handoffRequest, now: now, context: context).holds
    return RotationPaneReading(
      agent: AgentRef(agentID: AgentID(), generation: .first), provider: .claude, state: signals.machine.state,
      holds: holds, reading: signals.reading(now: now), lastCleanTurnEndAt: signals.machine.lastCleanTurnEndAt,
      isTurnOpen: signals.machine.isTurnOpen, dependents: signals.machine.dependents)
  }

  /// The shipped Settings ▸ Automation numbers (`AutomationSettings.standard`: 70 / 90, 2 min notice) on Automatic,
  /// the setting that starts rotations on its own.
  private var shippedDefaults: RotationTrigger {
    RotationSettingsMapping.trigger(
      mode: .automatic, pendingPercent: 70, forcePercent: 90, tokenCap: nil, noticeMinutes: 2, budgetTurns: 40,
      budgetWorkingMinutes: 120)
  }

  private func decision(_ pane: RotationPaneReading, now: Date) -> PolicyDecision {
    let observation = RotationObservationMaker.observation(
      pane, work: .none, protectedOperations: [], owner: nil, settings: shippedDefaults, isOptedOut: false)
    return RotationTriggerPolicy().decide(PolicyInput(observation: observation, now: now))
  }

  /// ⟲ The orchestrator's own turn runs (its prompt, then its Agent tool call). A sub-agent overflows. The pane
  /// still reads Working, with its turn-running hold; nothing says "context full"; no rotation is due.
  func testASubAgentsOverflowDuringTheMainTurnIsNotTheOrchestratorsFullContext() throws {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let spool = folder.appendingPathComponent("signals.jsonl")
    var bytes = Data()
    bytes += try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0, base: base)
    bytes += try line(["hook_event_name": "UserPromptSubmit", "prompt_id": "p-main", "prompt": "run the lanes"], at: 1, base: base)
    bytes += try line(["hook_event_name": "PreToolUse", "prompt_id": "p-main", "tool_name": "Agent"], at: 2, base: base)
    bytes += try line(Self.subAgentOverflow(promptID: "p-main"), at: 30, base: base)
    try bytes.write(to: spool)

    let now = base.addingTimeInterval(31)
    let drained = signals(spool: spool, base: base).draining(now: now).signals

    XCTAssertEqual(drained.machine.state, .working, "the main turn never ended")
    XCTAssertNil(drained.machine.block, "a sub-agent's failure blocks nothing in the pane")
    let pane = reading(drained, now: now)
    XCTAssertTrue(pane.holds?.contains(.agentWorking) ?? false, "the turn-running hold stands")
    XCTAssertEqual(RotationObservationMaker.input(of: pane), .busy(InjectionHold.agentWorking.text))
    XCTAssertEqual(decision(pane, now: now), .nominal, "no rotation is due")
  }

  /// ⟲ The orchestrator sits idle at its prompt after a clean turn (the 4 real cases on the owner's Mac: a
  /// teammate lane overflowed while the lead was idle). The teammate's `StopFailure` changes nothing.
  func testATeammatesOverflowLeavesAnIdleOrchestratorAtItsPrompt() throws {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let spool = folder.appendingPathComponent("signals.jsonl")
    var bytes = Data()
    bytes += try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0, base: base)
    bytes += try line(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "run the lanes"], at: 1, base: base)
    bytes += try line(
      ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Lanes dispatched.", "background_tasks": []],
      at: 5, base: base)
    bytes += try line(Self.subAgentOverflow(promptID: "p-teammate"), at: 600, base: base)
    try bytes.write(to: spool)

    let now = base.addingTimeInterval(600.3)
    let drained = signals(spool: spool, base: base).draining(now: now).signals

    XCTAssertEqual(drained.machine.state, .atPrompt(since: base.addingTimeInterval(5)))
    XCTAssertNil(drained.machine.block)
    let pane = reading(drained, now: now)
    XCTAssertNotEqual(RotationObservationMaker.input(of: pane), .contextExhausted)
    let observation = RotationObservationMaker.observation(
      pane, work: .none, protectedOperations: [], owner: nil, settings: shippedDefaults, isOptedOut: false)
    XCTAssertFalse(observation.isContextFull)
    XCTAssertEqual(decision(pane, now: now), .nominal)
  }

  /// ⟲ The orchestrator's turn ended cleanly and it sits at its prompt. A teammate calls a tool: Claude fires the
  /// session's `PreToolUse` and `PostToolUse` with `agent_id`. The orchestrator stays at its prompt — no `Stop`
  /// ever follows for a sub-agent, so a flip to Working would have no end.
  func testATeammatesToolCallLeavesAnIdleOrchestratorAtItsPrompt() throws {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    let spool = folder.appendingPathComponent("signals.jsonl")
    var bytes = Data()
    bytes += try line(["hook_event_name": "SessionStart", "source": "startup"], at: 0, base: base)
    bytes += try line(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "run the lanes"], at: 1, base: base)
    bytes += try line(
      ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Lanes dispatched.", "background_tasks": []],
      at: 5, base: base)
    for (event, at) in [("PreToolUse", 60.0), ("PostToolUse", 61.0)] {
      bytes += try line(
        ["hook_event_name": event, "prompt_id": "p1", "tool_name": "Bash", "agent_id": Self.subAgentID, "agent_type": "lane-x"],
        at: at, base: base)
    }
    try bytes.write(to: spool)

    let now = base.addingTimeInterval(3_600)
    let drained = signals(spool: spool, base: base).draining(now: now).signals

    XCTAssertEqual(drained.machine.state, .atPrompt(since: base.addingTimeInterval(5)))
    XCTAssertFalse(reading(drained, now: now).holds?.contains(.agentWorking) ?? true)
  }
}

/// review-install MUST-1, defense in depth: whatever says a Claude pane's context is full, a CommandOS-built
/// handoff never starts over a turn that is open by the pane's own lifecycle signals.
final class ClaudeOpenTurnRotationGuardTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private static let full = ContextExhaustion(source: .failedTurn)

  private func pane(
    provider: Provider = .claude, state: AgentInputState = .contextExhausted(full),
    holds: [InjectionHold]? = [.contextExhausted(full)], isTurnOpen: Bool
  ) -> RotationPaneReading {
    RotationPaneReading(
      agent: AgentRef(agentID: AgentID(), generation: .first), provider: provider, state: state, holds: holds,
      reading: ContextReading(
        provider: provider, generation: nil, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil,
        observedAt: nil, source: .none, reason: "No reading yet."),
      lastCleanTurnEndAt: nil, isTurnOpen: isTurnOpen, dependents: .none)
  }

  private func decision(_ pane: RotationPaneReading) -> PolicyDecision {
    let observation = RotationObservationMaker.observation(
      pane, work: .none, protectedOperations: [], owner: nil, settings: RotationTrigger(minimumNotice: 0), isOptedOut: false)
    return RotationTriggerPolicy().decide(PolicyInput(observation: observation, now: Self.t0))
  }

  private var builtPlan: RotationPlan {
    RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .automatic)
  }

  /// A full context the pane can act on: it asks for Start Fresh Session on every setting (Q115).
  private var askingForBuiltHandoff: PolicyDecision {
    .waiting(phase: .pending, plan: builtPlan, wait: .askFirst, isForced: true)
  }

  /// ⟲ "Context full" with the pane's own turn open — by the machine's phase, with no turn-running hold in the
  /// verdict (a compaction just finished), or with no verdict at all — is a busy pane: no full context to act
  /// on, and no rotation starts. Chase's own Start Fresh Session waits for the turn's end too.
  func testAFullContextOverAnOpenClaudeTurnIsBusy() {
    for holds: [InjectionHold]? in [[.contextExhausted(Self.full)], [.compactionUnconfirmed, .contextExhausted(Self.full)], nil] {
      let open = pane(holds: holds, isTurnOpen: true)
      XCTAssertEqual(RotationObservationMaker.input(of: open), .busy(InjectionHold.agentWorking.text), "\(String(describing: holds))")
      XCTAssertEqual(decision(open), .nominal, "\(String(describing: holds))")
      let observation = RotationObservationMaker.observation(
        open, work: .none, protectedOperations: [], owner: nil, settings: RotationTrigger(minimumNotice: 0), isOptedOut: false)
      let asked = RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .owner)
      XCTAssertEqual(
        RotationTriggerPolicy().decide(PolicyInput(observation: observation, request: asked, now: Self.t0)),
        .waiting(phase: .awaitingSafePoint, plan: asked, wait: .notAtPrompt(InjectionHold.agentWorking.text), isForced: false),
        "\(String(describing: holds))")
    }
  }

  /// ⟲ The true overflow: the main turn's own `StopFailure` ended it, so no turn is open, and the built handoff
  /// is offered as before — on Start Fresh Session, since a full context always asks (Q115).
  func testAFullContextAfterTheTurnEndedStillOffersTheBuiltHandoff() {
    let ended = pane(isTurnOpen: false)
    XCTAssertEqual(RotationObservationMaker.input(of: ended), .contextExhausted)
    XCTAssertEqual(decision(ended), askingForBuiltHandoff)
  }

  /// ⟲ review-H E5: a prompt that shows with no turn of the pane's own open — a sub-agent's permission prompt, or
  /// one Claude's unmarked notice told of — says nothing of the pane's turn. A FULL lead keeps its "context full"
  /// reading (and its banner); an idle lead is busy only as any pane with a hold is; the pane's own dialog, in
  /// its own open turn, is a running turn as before.
  func testAPromptWithNoOwnTurnOpenIsNoRunningTurn() {
    let full = pane(holds: [.permissionPrompt, .contextExhausted(Self.full)], isTurnOpen: false)
    XCTAssertEqual(RotationObservationMaker.input(of: full), .contextExhausted)
    XCTAssertEqual(decision(full), askingForBuiltHandoff)

    let idle = pane(state: .awaitingPermission, holds: [.permissionPrompt], isTurnOpen: false)
    XCTAssertEqual(RotationObservationMaker.input(of: idle), .busy(InjectionHold.permissionPrompt.text))

    let ownDialog = pane(state: .awaitingPermission, holds: [.elicitationDialog], isTurnOpen: true)
    XCTAssertEqual(RotationObservationMaker.input(of: ownDialog), .busy(InjectionHold.elicitationDialog.text))

    // Codex is read as before: a prompt among its holds is a running turn whatever else its state says.
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: Self.t0)
    let codex = pane(provider: .codex, state: .limitBlocked(hit), holds: [.permissionPrompt, .limitBlocked(hit)], isTurnOpen: false)
    XCTAssertEqual(RotationObservationMaker.input(of: codex), .busy(InjectionHold.permissionPrompt.text))
  }

  /// ⟲ A1 (CX8): a Codex pane's open turn reads busy too, as C0b delta 7 wanted: a limit reported mid-turn is no safe
  /// point for a built handoff, which would end that turn. With the turn over it is the limit again.
  func testACodexPaneWithAnOpenTurnAtALimitReadsBusy() {
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: Self.t0)
    let open = pane(provider: .codex, state: .limitBlocked(hit), holds: [.limitBlocked(hit)], isTurnOpen: true)
    XCTAssertEqual(RotationObservationMaker.input(of: open), .busy(InjectionHold.agentWorking.text))
    let over = pane(provider: .codex, state: .limitBlocked(hit), holds: [.limitBlocked(hit)], isTurnOpen: false)
    XCTAssertEqual(RotationObservationMaker.input(of: over), .limitBlocked)
  }
}

/// End to end over fake CLIs on real PTYs (the F3 harness): no owner command, no context reading, the default
/// trigger. The orchestrator's turn runs; a sub-agent's `StopFailure` (with `agent_id`) lands; the main turn goes on
/// calling tools. No successor launches, and the orchestrator's process lives.
final class ClaudeSubAgentOverflowFakeCLITests: XCTestCase {
  private var harness: RotationFakeCLIHarness!

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  func testASubAgentsOverflowNeverRetiresTheWorkingOrchestrator() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p-main", "prompt": "run the lanes"], generation: 1),
        try harness.hook(["hook_event_name": "PreToolUse", "prompt_id": "p-main", "tool_name": "Agent"], generation: 1),
        try harness.hook(ClaudeSubAgentHookRotationTests.subAgentOverflow(promptID: "p-main"), generation: 1),
      ].joined(), to: "a-after-start.lines")

    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()

    // The sub-agent's line is in the spool about 0.3 s after the start; every tick observes the pane.
    let didSeeOverflow = await harness.tick(
      until: { self.harness.read("a.jsonl").contains("\"event\":\"StopFailure\"") }, within: 20)
    XCTAssertTrue(didSeeOverflow, harness.read("a.jsonl"))
    let didStart = await harness.tick(until: { await self.harness.hasPhase(.spinningUp) }, within: 4)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertFalse(didStart, "a rotation started on a sub-agent's overflow: \(phases)")
    XCTAssertEqual(phases, [], "no rotation phase at all")
    XCTAssertEqual(harness.kickoffs.count, 0, "no successor launched")
    XCTAssertFalse(harness.statuses.last?.isContextFull ?? false, "no \"Context is full\" banner")
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the orchestrator's process lives")
    XCTAssertEqual(predecessor.monitor.current.signals.machine.state, .working, "its turn still runs")
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing was typed into it")
  }

  /// The control: the same run with no failure line at all. Nothing starts.
  func testWithNoFailureLineNothingRotates() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p-main", "prompt": "run the lanes"], generation: 1),
        try harness.hook(["hook_event_name": "PreToolUse", "prompt_id": "p-main", "tool_name": "Agent"], generation: 1),
      ].joined(), to: "a-after-start.lines")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()

    let didStart = await harness.tick(until: { await self.harness.hasPhase(.spinningUp) }, within: 4)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertFalse(didStart, "phases: \(phases)")
    XCTAssertTrue(harness.kickoffs.isEmpty)
    XCTAssertNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit, "the orchestrator runs on")
  }

  /// The main turn's own "Prompt is too long": a `StopFailure` with no `agent_id`.
  private static var mainOverflow: [String: Any] {
    ClaudeSubAgentHookRotationTests.subAgentOverflow(promptID: "p-main").filter { $0.key != "agent_id" }
  }

  /// The predecessor's turn, then `failure`; a successor that confirms its kickoff.
  private func stage(failure: [String: Any]) throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p-main", "prompt": "run the lanes"], generation: 1),
        try harness.hook(["hook_event_name": "PreToolUse", "prompt_id": "p-main", "tool_name": "Agent"], generation: 1),
        try harness.hook(failure, generation: 1),
      ].joined(), to: "a-after-start.lines")
    let readinessNonce = RotationFakeCLIHarness.nonces[0]  // a built handoff asks for no handoff nonce
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": RotationTemplates.readyLine(readinessNonce),
         "background_tasks": []], generation: 2),
      to: "b-after-start.lines")
  }

  /// ⟲ The true overflow, end to end: the main turn's own `StopFailure` ends it; the rotation runs from the
  /// CommandOS-built handoff and retires the full session. The fix keeps this path whole.
  func testTheMainTurnsOwnOverflowStillRotatesFromTheBuiltHandoff() async throws {
    try stage(failure: Self.mainOverflow)
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()

    try await harness.startFreshSessionWhenAsked()
    let didRotate = await harness.tick(until: { self.harness.statuses.last?.phase == .rotated }, within: 40)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRotate, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    XCTAssertFalse(phases.contains(.requestingHandoff), "nothing is asked of a full session (I30)")
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, harness.successor.generation)
    XCTAssertNotNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit, "the full session was retired")
    XCTAssertEqual(harness.read("a-stdin.log"), "")
    XCTAssertEqual(harness.kickoffs.count, 1)
  }

  /// ⟲ Defense in depth, end to end: a failure line that reads as the main turn's own (no `agent_id` — whatever
  /// the cause) starts the built-handoff run. Then the main turn shows it never ended: its next tool call. The
  /// last look before the cutover finds the turn open: no cutover, the fresh session ends, and the orchestrator's
  /// process is never retired.
  func testAnOpenMainTurnAtTheLastLookIsNeverRetired() async throws {
    try stage(failure: Self.mainOverflow)
    try FileManager.default.removeItem(at: harness.file("b-after-start.lines"))  // the successor confirms later
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()

    try await harness.startFreshSessionWhenAsked()
    let didStart = await harness.tick(until: { await self.harness.hasPhase(.awaitingReady) }, within: 30)
    let phasesAtStart = await harness.coordinator.phaseHistory
    XCTAssertTrue(didStart, "phases: \(phasesAtStart); status: \(String(describing: harness.statuses.last))")

    // The orchestrator's own turn goes on: its next tool call, stamped now. Then the successor confirms.
    func append(_ fields: [String: Any], generation: UInt64, to name: String) throws {
      let stamp = String(format: "%.3f", Date().timeIntervalSince1970)
      let line = try harness.hook(fields, generation: generation).replacingOccurrences(of: "\"at\":1,", with: "\"at\":\(stamp),")
      let handle = try FileHandle(forWritingTo: harness.file(name))
      defer { try? handle.close() }
      handle.seekToEndOfFile()
      handle.write(Data(line.utf8))
    }
    try append(["hook_event_name": "PreToolUse", "prompt_id": "p-main", "tool_name": "Bash"], generation: 1, to: "a.jsonl")
    try append(
      ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": RotationTemplates.readyLine(RotationFakeCLIHarness.nonces[0]),
       "background_tasks": []], generation: 2, to: "b.jsonl")

    let didRollBack = await harness.tickUntilRolledBack()
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRollBack, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    XCTAssertTrue(phases.contains(.paused), "the run reached its last look: \(phases)")
    XCTAssertFalse(phases.contains(.cutover) || phases.contains(.rotated), "\(phases)")
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, harness.predecessor.generation, "the orchestrator is still the active generation")
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the orchestrator's process lives")
    XCTAssertEqual(harness.adopted, 0)
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing was typed into it")
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(
      reasons, [RotationRollback.keptWorkingAfterHandoff.description],
      "an own-turn rollback, no failure: its main chain went on after the handoff was built")
  }
}

/// review-install S1: the session's teammates, background sub-agents and scheduled tasks reach the rotation, and
/// the pane says why it waits — with the count, and the owner's override.
final class ClaudeSubAgentsRotationHoldTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private let two = SessionDependents(teammates: 1, subAgents: 1)

  private func pane(provider: Provider, dependents: SessionDependents, holds: [InjectionHold] = []) -> RotationPaneReading {
    RotationPaneReading(
      agent: AgentRef(agentID: AgentID(), generation: .first), provider: provider, state: .atPrompt(since: Self.t0),
      holds: holds,
      reading: ContextReading(
        provider: provider, generation: 1, label: .exact, usedPercent: 95, usedTokens: 190_000, windowTokens: 200_000,
        observedAt: Self.t0.addingTimeInterval(1), source: provider == .claude ? .claudeStatusLine : .codexTokenCount, reason: ""),
      lastCleanTurnEndAt: Self.t0, isTurnOpen: false, dependents: dependents)
  }

  private func decision(_ pane: RotationPaneReading) -> PolicyDecision {
    let observation = RotationObservationMaker.observation(
      pane, work: .none, protectedOperations: [], owner: nil, settings: RotationTrigger(minimumNotice: 0), isOptedOut: false)
    return RotationTriggerPolicy().decide(PolicyInput(observation: observation, now: Self.t0.addingTimeInterval(2)))
  }

  private func display(_ status: RotationStatus) -> RotationPaneDisplay {
    RotationBanners.display(status, facts: RotationBannerFacts(percent: 95, mode: .automatic), time: { _ in "" })
  }

  /// ⟲ CT-176: a scrolled-up lead's handoff waits in the owner's words, and the rotation holds all the same.
  func testAScrolledUpLeadsHandoffWaitsInTheOwnersWords() {
    let scrolled = pane(provider: .claude, dependents: .none, holds: [.leadScrolledUpForHandoff])
    XCTAssertEqual(
      RotationObservationMaker.input(of: scrolled),
      .busy("This session was scrolled up, so its handoff waits for its next turn."))
    let printing = pane(provider: .claude, dependents: .none, holds: [.recentOutput])
    XCTAssertEqual(RotationObservationMaker.input(of: printing), .busy("The session is still printing."))
  }

  /// ⟲ A Claude pane's dependents reach the observation, and its forced rotation holds; with none it starts.
  func testAClaudePanesSubAgentsHoldItsRotation() {
    let plan = RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .automatic)
    XCTAssertEqual(
      decision(pane(provider: .claude, dependents: two)),
      .waiting(phase: .pending, plan: plan, wait: .subAgentsRunning(two), isForced: true))
    XCTAssertEqual(decision(pane(provider: .claude, dependents: .none)), .start(plan, isForced: true))
  }

  /// ⟲ CX8: a Codex pane's dependents hold its rotation the same way.
  func testACodexPanesSubAgentsHoldItsRotation() {
    let codex = pane(provider: .codex, dependents: two)
    let observation = RotationObservationMaker.observation(
      codex, work: .none, protectedOperations: [], owner: nil, settings: RotationTrigger(minimumNotice: 0), isOptedOut: false)
    XCTAssertEqual(observation.dependents, two)
    guard case .waiting(_, _, .subAgentsRunning(two), _) = decision(codex) else { return XCTFail("\(decision(codex))") }
  }

  /// ⟲ The banner names the count and offers the override beside Not Now — for a rotation that is due, for the
  /// owner's own Rotate Now, and at a full context (where Start Fresh Session alone would never get past it).
  func testTheBannerNamesTheCountAndOffersRotateAnyway() throws {
    let due = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, isForced: true, wait: .subAgentsRunning(two))).banner)
    XCTAssertEqual(due.text, "1 teammate and 1 sub-agent still run — rotating ends them.")
    // corc's ruling: every other listed task — a monitor, a workflow, an unknown kind — is named a background task.
    let mixed = SessionDependents(teammates: 1, subAgents: 1, backgroundTasks: 1)
    let named = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, wait: .subAgentsRunning(mixed))).banner)
    XCTAssertEqual(named.text, "1 teammate, 1 sub-agent and 1 background task still run — rotating ends them.")
    XCTAssertEqual(due.buttons.map(\.action), [.rotateAnyway, .notNow])
    XCTAssertEqual(due.tone, .warning)

    let asked = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .owner, wait: .subAgentsRunning(SessionDependents(teammates: 2)))).banner)
    XCTAssertEqual(asked.text, "2 teammates still run — rotating ends them.")
    XCTAssertEqual(asked.buttons.map(\.action), [.rotateAnyway, .notNow])

    let cron = SessionDependents(scheduledTasks: 1)
    let full = try XCTUnwrap(
      display(RotationStatus(phase: .pending, reason: .contextFull, isForced: true, wait: .subAgentsRunning(cron), isContextFull: true)).banner)
    XCTAssertEqual(full.text, "Context is full. 1 scheduled task still runs — rotating ends it.")
    XCTAssertEqual(full.buttons.map(\.action), [.rotateAnyway, .notNow])
  }

  /// ⟲ review-hold LOW 3: a limit's own handoff that waits at this banner would sit behind the limit banner — the
  /// board shows a limit first — and nothing would say why the move does not happen. So the hold's banner shows
  /// before the limit banner while it holds a limit move; any other rotation banner stays behind it.
  func testTheHoldOfALimitMoveShowsBeforeTheLimitBanner() throws {
    let limitMove = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .usageLimit, isForced: true, wait: .subAgentsRunning(two))).banner)
    XCTAssertTrue(limitMove.showsBeforeLimit)
    XCTAssertEqual(limitMove.source, .rotation, "its slot stays the rotation's: the service clears it as always")
    let near = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .usageNear, wait: .subAgentsRunning(two))).banner)
    XCTAssertTrue(near.showsBeforeLimit)
    let context = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, wait: .subAgentsRunning(two))).banner)
    XCTAssertFalse(context.showsBeforeLimit)

    let pane = UUID()
    let limit = PaneAutomationBanner(
      source: .limit, text: "Claude 5-hour limit reached.",
      detail: PaneAutomationBannerDetail(.limit(account: "Claude", window: .fiveHour, next: .resetUnknown, handOffTo: nil)))
    var board = PaneAutomationBoardState()
    board.publish(limit, pane: pane)
    board.publish(limitMove, pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: Self.t0), limitMove, "the owner sees why the move waits, and Rotate Anyway")
    board.publish(context, pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: Self.t0), limit, "any other rotation banner stays behind the limit")
    let lock = PaneAutomationBanner(source: .inputLock, text: "Input is locked.", detail: PaneAutomationBannerDetail(.inputLock))
    board.publish(limitMove, pane: pane)
    board.publish(lock, pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: Self.t0), lock, "the input lock still comes first")
  }

  /// ⟲ A run sent back because a sub-agent started in it shows nothing of its own afterwards, and notifies no one.
  func testASubAgentStartedInTheRunIsNoFailure() {
    let rollback = RotationRollback.dependentsStarted(SessionDependents(subAgents: 1))
    let after = display(RotationStatus(phase: .rolledBack, lastRollback: rollback))
    XCTAssertNil(after.banner)
    XCTAssertNil(after.badge)
    XCTAssertNil(RotationNotices.failed(rollback, agentName: "Claude 1"))
  }
}

/// review-install S1, end to end over fake CLIs: an orchestrator whose last `Stop` listed a teammate. Its context
/// fills (the main turn's own "Prompt is too long"). Nothing launches: the full context asks (Q115), and the
/// owner's Start Fresh Session meets the banner that names the teammate. Rotate Anyway is the owner's word, and
/// the rotation then runs from the CommandOS-built handoff.
final class ClaudeSubAgentsHoldFakeCLITests: XCTestCase {
  private var harness: RotationFakeCLIHarness!

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  func testAFullContextWithALiveTeammateWaitsForRotateAnyway() async throws {
    let teammate: [String: Any] = ["id": "t00000001", "type": "teammate", "status": "running", "description": "lane"]
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 1),
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "start the lane"], generation: 1),
        try harness.hook(
          ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Lane started.", "background_tasks": [teammate],
           "session_crons": []], generation: 1),
      ].joined(), to: "a-start.lines")
    let overflow = ClaudeSubAgentHookRotationTests.subAgentOverflow(promptID: "p2").filter { $0.key != "agent_id" }
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p2", "prompt": "go on"], generation: 1),
        try harness.hook(overflow, generation: 1),
      ].joined(), to: "a-after-start.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": RotationTemplates.readyLine(RotationFakeCLIHarness.nonces[0]),
         "background_tasks": []], generation: 2),
      to: "b-after-start.lines")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()

    let held = SessionDependents(teammates: 1)
    try await harness.startFreshSessionWhenAsked()
    let didHold = await harness.tick(until: { self.harness.statuses.last?.wait == .subAgentsRunning(held) }, within: 20)
    XCTAssertTrue(didHold, "status: \(String(describing: harness.statuses.last))")
    XCTAssertTrue(harness.statuses.last?.isContextFull ?? false)
    let didStart = await harness.tick(until: { await self.harness.hasPhase(.spinningUp) }, within: 3)
    XCTAssertFalse(didStart, "a rotation started over a live teammate")
    XCTAssertEqual(harness.kickoffs.count, 0)
    XCTAssertNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit)

    await harness.tick(owner: .rotateAnyway)
    let didRotate = await harness.tick(until: { self.harness.statuses.last?.phase == .rotated }, within: 40)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRotate, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    XCTAssertEqual(harness.kickoffs.count, 1)
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing was typed into the full session")
  }
}

/// review-rot4, end to end over fake CLIs: a lead with one live teammate. Rotate Now asks on the banner; Rotate
/// Anyway is the owner's word. The lead writes its handoff and stops; the fresh session starts. Then a hook line
/// lands with the lead's own prompt id and no `UserPromptSubmit` before it — how a teammate's idle notice starts a
/// lead turn (V1n). When the line is the lead's own tool call, its turn runs: the last look finds it, no cutover
/// happens, and the lead is never retired with work its handoff does not hold. When the line is the teammate's
/// (`agent_id`), the lead still sits at its handoff turn's end, and the rotation the owner asked for finishes.
final class ClaudeTurnAfterHandoffFakeCLITests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private var handoffNonce: String { RotationFakeCLIHarness.nonces[0] }
  private var readinessNonce: String { RotationFakeCLIHarness.nonces[1] }

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  /// Rotate Now, then a tool line of the lead's own prompt: the lead's own, or with an agent id.
  private func rotateNow(thenTool tool: [String: Any]) async throws {
    try await rotateNow(thenLine: tool.merging(["hook_event_name": "PreToolUse", "prompt_id": "req", "tool_name": "Bash"]) { $1 })
  }

  /// Rotate Now up to the fresh session's start; then `line` lands in the lead's spool, and the fresh session
  /// confirms the handoff.
  private func rotateNow(thenLine line: [String: Any]) async throws {
    let handoff = [
      RotationTemplates.handoffBegin(handoffNonce), "Goal: run the lanes.", "Next: wait for lane 2.", "STATUS: done",
      RotationTemplates.handoffEnd(handoffNonce),
    ].joined(separator: "\n")
    let teammate: [String: Any] = ["id": "t00000001", "type": "teammate", "status": "running", "description": "lane 2"]
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 1),
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "start lane 2"], generation: 1),
        // The teammate's first tool line comes inside the lead's turn, before the Stop that lists it: an agent
        // first seen after that Stop would count on top of its list.
        try harness.hook(
          ["hook_event_name": "PreToolUse", "prompt_id": "p1", "tool_name": "Read", "agent_id": ClaudeSubAgentHookRotationTests.subAgentID,
           "agent_type": "lane-x"], generation: 1),
        try harness.hook(
          ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Lane 2 started.", "background_tasks": [teammate]],
          generation: 1),
      ].joined(), to: "a-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: handoffNonce)],
        generation: 1),
      to: "a-enter1.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": handoff, "background_tasks": [teammate]],
        generation: 1),
      to: "a-enter1-reply.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    let live = SessionDependents(teammates: 1)
    let isAtPrompt = await harness.tick(until: { self.harness.pane(of: self.harness.predecessor)?.monitor.current.signals.machine.dependents == live }, within: 20)
    XCTAssertTrue(isAtPrompt, "the lead's Stop listed its teammate")
    await harness.tick(owner: .rotateNow)
    XCTAssertEqual(harness.statuses.last?.wait, .subAgentsRunning(live), "Rotate Now asks first")
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing is typed before the owner's word")
    await harness.tick(owner: .rotateAnyway)

    let didStart = await harness.tick(until: { await self.harness.hasPhase(.awaitingReady) }, within: 40)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didStart, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    XCTAssertTrue(phases.contains(.requestingHandoff), "the handoff was asked for and captured: \(phases)")

    func append(_ fields: [String: Any], generation: UInt64, to name: String) throws {
      let stamp = String(format: "%.3f", Date().timeIntervalSince1970)
      let line = try harness.hook(fields, generation: generation).replacingOccurrences(of: "\"at\":1,", with: "\"at\":\(stamp),")
      let handle = try FileHandle(forWritingTo: harness.file(name))
      defer { try? handle.close() }
      handle.seekToEndOfFile()
      handle.write(Data(line.utf8))
    }
    try append(line, generation: 1, to: "a.jsonl")
    try append(
      ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": RotationTemplates.readyLine(readinessNonce),
       "background_tasks": []], generation: 2, to: "b.jsonl")
  }

  /// ⟲ The lead's own tool line after its handoff: the last look does not settle, and the lead lives.
  func testALeadWorkingAfterItsHandoffIsNeverRetired() async throws {
    try await rotateNow(thenTool: [:])

    let didRollBack = await harness.tickUntilRolledBack()
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRollBack, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    XCTAssertTrue(phases.contains(.paused), "the run reached its last look: \(phases)")
    XCTAssertFalse(phases.contains(.cutover) || phases.contains(.rotated), "\(phases)")
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, harness.predecessor.generation)
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the lead's process lives")
    XCTAssertEqual(harness.adopted, 0)
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(
      reasons, [RotationRollback.keptWorkingAfterHandoff.description],
      "as for any turn the agent started on its own: no failure, and no one typed")
  }

  /// ⟲ The remaining hole, end to end: an idle-notice turn that starts AND ends after the handoff — a second
  /// `Stop` of the same prompt, no tool line, no prompt. No turn is open at the last look, yet what the teammate
  /// reported is in no handoff: no cutover, and the lead is never retired.
  func testATurnThatCameAndWentAfterTheHandoffIsNeverRetired() async throws {
    try await rotateNow(thenLine: [
      "hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": "Noted: lane 2 is idle.",
      "background_tasks": [["id": "t00000001", "type": "teammate", "status": "running", "description": "lane 2"]],
    ])

    let didRollBack = await harness.tickUntilRolledBack()
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRollBack, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    XCTAssertFalse(phases.contains(.cutover) || phases.contains(.rotated), "\(phases)")
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    XCTAssertNil(predecessor.pane.activity.snapshot().exit, "the lead's process lives")
    XCTAssertEqual(predecessor.monitor.current.signals.machine.turnSettle(now: Date()), .settled, "no turn is open")
    let reasons = await harness.rollbackReasons()
    XCTAssertEqual(reasons, [RotationRollback.keptWorkingAfterHandoff.description], "an own-turn rollback, no failure")
  }

  /// ⟲ Kept: the handoff request's own turn hits "Prompt is too long" (a plain session, no teammates). The run
  /// rolls back and the full context asks (Q115); Start Fresh Session runs from the CommandOS-built handoff and
  /// finishes: that failed turn came BEFORE the handoff was built, so it is no activity since — the mark of a
  /// built handoff is the time it was built, not the run's start.
  func testAFullHandoffTurnAsksThenStartFreshSessionRotatesFromTheBuiltHandoff() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": RotationTemplates.handoffRequest(nonce: handoffNonce)],
        generation: 1),
      to: "a-enter1.lines")
    let overflow = ClaudeSubAgentHookRotationTests.subAgentOverflow(promptID: "req").filter { $0.key != "agent_id" }
    try harness.write(try harness.hook(overflow, generation: 1), to: "a-enter1-reply.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "SessionStart", "source": "startup"], generation: 2),
        try harness.hook(
          ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"],
          generation: 2),
      ].joined(), to: "b-start.lines")
    try harness.write(
      try harness.hook(
        ["hook_event_name": "Stop", "prompt_id": "kick", "last_assistant_message": RotationTemplates.readyLine(readinessNonce),
         "background_tasks": []], generation: 2),
      to: "b-after-start.lines")
    try await harness.startPredecessor()
    harness.makeCoordinator()
    await harness.coordinator.load()
    await harness.tick(owner: .rotateNow)
    try await harness.startFreshSessionWhenAsked(within: 40)

    let didRotate = await harness.tick(until: { self.harness.statuses.last?.phase == .rotated }, within: 40)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRotate, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    XCTAssertTrue(phases.contains(.requestingHandoff), "the handoff was asked for first: \(phases)")
    XCTAssertEqual(harness.kickoffs.count, 1)
    XCTAssertTrue(harness.kickoffs.first?.contains(CommandOSHandoffBuilder.label) ?? false, "from the built handoff")
    XCTAssertNotNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit, "the full session was retired")
  }

  /// ⟲ The control: the same line from the teammate (`agent_id`) is kept out of the lead's phase. The look
  /// settles, the teammate is the one the owner passed, and the rotation finishes.
  func testATeammatesToolLineAfterTheHandoffLetsTheRotationFinish() async throws {
    try await rotateNow(thenTool: ["agent_id": ClaudeSubAgentHookRotationTests.subAgentID, "agent_type": "lane-x"])

    let didRotate = await harness.tick(until: { self.harness.statuses.last?.phase == .rotated }, within: 40)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(didRotate, "phases: \(phases); status: \(String(describing: harness.statuses.last))")
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, harness.successor.generation)
    XCTAssertNotNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit, "the old session was retired")
  }
}
