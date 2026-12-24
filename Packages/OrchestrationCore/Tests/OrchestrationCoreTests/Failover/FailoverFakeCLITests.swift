import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F5 #1 and #3 without a live model (the live legs run headed in corc4, after C0b for
/// Codex): a Claude session at its usage limit moves to another Claude account over fake CLIs on real
/// PTYs. F5's book and rules decide; SessionRotation's coordinator runs the move. Hand Off is the owner's
/// `rotate(to:…)`; Keep working's automatic move goes through the rotation's own trigger
/// (`UsagePressure`). Nothing is ever typed into the blocked pane (A1) or the successor (A7).
final class FailoverFakeCLITests: XCTestCase {
  private var harness: RotationFakeCLIHarness!
  private let work = FailoverTarget(
    subscription: .claudeWork, name: "Claude Work", model: "haiku", reason: "Claude Work has room: 5-hour 10%, weekly 20%")
  private let predecessorName = "claude·personal·haiku 1"

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  // MARK: Setup

  /// One clean turn, then the next prompt's turn fails at the 5-hour limit (`StopFailure` rate_limit).
  private func setUpLimitedPredecessor() throws {
    try harness.write(try harness.startLines(generation: 1, prompt: "Build the parser"), to: "a-start.lines")
    try harness.write(
      [
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p2", "prompt": "now the tests"], generation: 1),
        try harness.hook(
          ["hook_event_name": "StopFailure", "error": "rate_limit", "error_details": NSNull(),
           "last_assistant_message": "You've hit your session limit · resets 3:10pm"], generation: 1),
      ].joined(), to: "a-after-start.lines")
    let records: [[String: Any]] = [
      ["type": "user", "isSidechain": false, "promptId": "p1", "timestamp": "2026-10-07T12:00:00.000Z",
       "message": ["role": "user", "content": "Build the parser"]],
      ["type": "assistant", "isSidechain": false, "timestamp": "2026-10-07T12:00:01.000Z",
       "message": ["id": "m1", "content": [["type": "text", "text": "Step one is done."]]]],
      // The turn's end, after its `Stop` (V1l R1: what confirms it). The fake stamps its lines when it launches,
      // so this record is stamped a minute from now.
      ["type": "system", "subtype": "turn_duration", "isSidechain": false,
       "timestamp": Date().addingTimeInterval(60).ISO8601Format(
         .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))],
    ]
    let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
    try harness.write(lines.joined(separator: "\n") + "\n", to: "transcript-1.jsonl")
  }

  /// The successor confirms the handoff with whichever nonce the kickoff named.
  private func setUpSuccessor() throws {
    let ready = RotationFakeCLIHarness.nonces.map(RotationTemplates.readyLine).joined(separator: "\n")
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
  }

  /// The predecessor runs, the coordinator is loaded, and the pane reads limit-blocked.
  private func startAtTheLimit() async throws -> AgentInputState {
    try await harness.startPredecessor()
    harness.makeCoordinator(collector: LimitCollector(path: harness.file("transcript-1.jsonl").path))
    await harness.coordinator.load()
    let isBlocked = await harness.tick(until: { self.isLimitBlocked })
    XCTAssertTrue(isBlocked, "state: \(String(describing: state))")
    return try XCTUnwrap(state)
  }

  private var state: AgentInputState? { harness.pane(of: harness.predecessor)?.monitor.current.signals.machine.state }

  private var isLimitBlocked: Bool {
    if case .limitBlocked? = state { return true }
    return false
  }

  private func move(at state: AgentInputState, isAutomatic: Bool) -> FailoverMove {
    FailoverMove(
      agent: harness.agentID, pane: UUID(), from: .claudePersonal, target: work,
      handoff: FailoverHandoff.origin(for: state), cause: .limit(subject: "Claude", window: .fiveHour),
      isAutomatic: isAutomatic, predecessorName: predecessorName)
  }

  /// Ticks (with `pressure`) and feeds every new status to `book` until its run ends.
  private func runUntilEnd(
    _ book: inout FailoverMoveBook, from first: Int, pressure: UsagePressure? = nil
  ) async -> FailoverRun.End? {
    var end: FailoverRun.End?
    var seen = first
    _ = await harness.tick(
      until: {
        let statuses = self.harness.statuses
        while seen < statuses.count, end == nil {
          let previous = seen > 0 ? statuses[seen - 1] : .nominal
          let step = book.noting(statuses[seen], previous: previous, of: self.harness.agentID, at: Date(), uptime: 0)
          book = step.book
          end = step.end
          seen += 1
        }
        return end != nil
      }, within: 30, pressure: pressure)
    return end
  }

  // MARK: Hand Off at the limit

  /// ⟲ Hand Off Now at the limit: the handoff is CommandOS-built (the agent can't run a turn), nothing is
  /// typed into the blocked pane, the successor starts on the other account with the built handoff as its
  /// kickoff, the journal records a failover generation (I12), and the batch's one notification names the
  /// change.
  func testAHandOffAtTheLimitMovesWithABuiltHandoffAndTypesNothing() async throws {
    try setUpLimitedPredecessor()
    try setUpSuccessor()
    let move = move(at: try await startAtTheLimit(), isAutomatic: false)
    XCTAssertEqual(move.handoff, .commandOSBuilt)
    var book = FailoverMoveBook().asking(move)
    let answer: MoveStart<AgentID>
    (book, answer) = book.starting(move.agent, refusal: nil, usageObservedAt: Date(), at: Date(), uptime: 0)
    XCTAssertEqual(answer, .start)

    let first = harness.statuses.count
    await harness.coordinator.rotate(
      to: move.target.subscription, model: move.target.model, reason: move.cause.rotationReason, handoff: move.handoff)
    let end = await runUntilEnd(&book, from: first)
    let phases = await harness.coordinator.phaseHistory
    XCTAssertEqual(end, .moved, "phases: \(phases); statuses: \(harness.statuses.suffix(3))")

    let load = await harness.store.load()
    let lineage = try XCTUnwrap(load.lineage)
    let active = try XCTUnwrap(lineage.active)
    XCTAssertEqual(active.generation, harness.successor.generation)
    XCTAssertEqual(active.start.reason, .failover)
    XCTAssertEqual(active.start.account, .claudeWork)
    XCTAssertEqual(active.start.model, "haiku")
    XCTAssertFalse(phases.contains(.requestingHandoff), "no handoff request at a limit")
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing is typed into the limit-blocked pane (A1)")
    XCTAssertEqual(harness.read("b-stdin.log"), "", "nothing is typed into the successor (A7)")
    let kickoff = try XCTUnwrap(harness.kickoffs.first)
    XCTAssertTrue(kickoff.contains(CommandOSHandoffBuilder.label), kickoff)
    XCTAssertTrue(kickoff.contains("Build the parser"), kickoff)
    XCTAssertTrue(kickoff.contains("The account hit its usage limit"), kickoff)

    book = book.finishing(
      move.agent, end: .moved, successorName: "claude·work·haiku 1", at: FailoverFixtures.now, timeText: FailoverFixtures.timeText)
    XCTAssertEqual(
      book.drainingNotices(targetNames: [.claudeWork: "Claude Work"]).notices,
      [
        FailoverNotice(
          title: "1 session moved to Claude Work",
          body: "claude·personal·haiku 1 → claude·work·haiku 1 at 8:00 AM (Claude 5-hour limit)")
      ])
  }

  /// A successor that does not start rolls the move back: the blocked session keeps its pane and its
  /// generation, nothing was typed, and the reason is what the limit banner's "The handoff didn't finish"
  /// names.
  func testAMoveWhoseSuccessorFailsStaysAndSaysWhy() async throws {
    try setUpLimitedPredecessor()
    harness.launchFailure = "it exited"
    let move = move(at: try await startAtTheLimit(), isAutomatic: false)
    var book = FailoverMoveBook().asking(move)
    book = book.starting(move.agent, refusal: nil, usageObservedAt: Date(), at: Date(), uptime: 0).book

    let first = harness.statuses.count
    await harness.coordinator.rotate(
      to: move.target.subscription, model: move.target.model, reason: move.cause.rotationReason, handoff: move.handoff)
    let end = await runUntilEnd(&book, from: first)

    XCTAssertEqual(end, .stayed("the fresh session didn't start (it exited)"))
    let load = await harness.store.load()
    let lineage = try XCTUnwrap(load.lineage)
    XCTAssertEqual(lineage.activeGeneration, .first)
    XCTAssertNil(harness.pane(of: harness.predecessor)?.pane.activity.snapshot().exit, "the blocked session runs on")
    XCTAssertEqual(harness.read("a-stdin.log"), "")
  }

  // MARK: Keep working

  /// ⟲ Keep working's automatic move comes as the rotation's own trigger (`UsagePressure.limit`), so every
  /// loop-guard hold applies (I16); at a limit it skips the notice and moves with a built handoff.
  func testKeepWorkingMovesThroughTheRotationsOwnTrigger() async throws {
    try setUpLimitedPredecessor()
    try setUpSuccessor()
    let move = move(at: try await startAtTheLimit(), isAutomatic: true)
    var book = FailoverMoveBook().asking(move)
    book = book.starting(move.agent, refusal: nil, usageObservedAt: Date(), at: Date(), uptime: 0).book

    let end = await runUntilEnd(&book, from: harness.statuses.count, pressure: move.pressure)

    let phases = await harness.coordinator.phaseHistory
    XCTAssertEqual(end, .moved, "phases: \(phases); statuses: \(harness.statuses.suffix(3))")
    let load = await harness.store.load()
    let lineage = try XCTUnwrap(load.lineage)
    XCTAssertEqual(lineage.active?.start.account, .claudeWork)
    XCTAssertEqual(lineage.active?.start.reason, .failover)
    XCTAssertEqual(harness.read("a-stdin.log"), "", "A1")
    XCTAssertTrue(try XCTUnwrap(harness.kickoffs.first).contains(CommandOSHandoffBuilder.label))
  }

  // MARK: review-f5 MF2

  /// ⟲ MF2: Hand Off Now near the limit while the agent works waits for its pause; then the turn fails at
  /// the limit. The move goes on with a CommandOS-built handoff instead of waiting on "usage limit"
  /// forever, and nothing is ever typed into the pane.
  func testAMoveWaitingForItsPauseGoesWithABuiltHandoffWhenTheTurnHitsTheLimit() async throws {
    try setUpLimitedPredecessor()
    try harness.write(
      try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p2", "prompt": "now the tests"], generation: 1),
      to: "a-after-start.lines")
    try setUpSuccessor()
    try await harness.startPredecessor()
    harness.makeCoordinator(collector: LimitCollector(path: harness.file("transcript-1.jsonl").path))
    await harness.coordinator.load()
    let isWorking = await harness.tick(until: {
      if case .working? = self.state { return true }
      return false
    })
    XCTAssertTrue(isWorking, "state: \(String(describing: state))")
    let move = FailoverMove(
      agent: harness.agentID, pane: UUID(), from: .claudePersonal, target: work,
      handoff: FailoverHandoff.origin(for: state), cause: .nearLimit("Claude 5-hour usage 91%"), isAutomatic: false,
      predecessorName: predecessorName)
    XCTAssertEqual(move.handoff, .agentWritten)
    var book = FailoverMoveBook().asking(move).starting(move.agent, refusal: nil, usageObservedAt: Date(), at: Date(), uptime: 0).book
    var seen = harness.statuses.count
    await harness.coordinator.rotate(
      to: move.target.subscription, model: move.target.model, reason: move.rotationReason, handoff: move.handoff)
    let isWaiting = await harness.tick(until: {
      self.feed(&book, seen: &seen)
      return book.runs[move.agent]?.hasBegun == true
    })
    XCTAssertTrue(isWaiting, "statuses: \(harness.statuses.suffix(2))")

    try appendNow(
      try harness.hook(
        ["hook_event_name": "StopFailure", "error": "rate_limit", "error_details": NSNull(),
         "last_assistant_message": "You've hit your session limit · resets 3:10pm"], generation: 1),
      to: "a.jsonl")
    let isBlocked = await harness.tick(until: {
      self.feed(&book, seen: &seen)
      return self.isLimitBlocked
    })
    XCTAssertTrue(isBlocked, "state: \(String(describing: state))")
    XCTAssertEqual(book.runs[move.agent]?.isRunning, false, "it still waits for its pause")

    XCTAssertEqual(book.needingBuiltHandoff { _ in self.state }, [move.agent])
    book = book.rebuilding(move.agent, uptime: 0)
    let rebuilt = try XCTUnwrap(book.moves[move.agent])
    await harness.coordinator.rotate(
      to: rebuilt.target.subscription, model: rebuilt.target.model, reason: rebuilt.rotationReason,
      handoff: FailoverHandoff.origin(for: state))
    let end = await runUntilEnd(&book, from: seen)

    let phases = await harness.coordinator.phaseHistory
    XCTAssertEqual(end, .moved, "phases: \(phases); statuses: \(harness.statuses.suffix(3))")
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.active?.start.account, .claudeWork)
    XCTAssertFalse(phases.contains(.requestingHandoff), "the handoff request was never typed")
    XCTAssertEqual(harness.read("a-stdin.log"), "", "nothing reached the pane (A1)")
    XCTAssertTrue(try XCTUnwrap(harness.kickoffs.first).contains(CommandOSHandoffBuilder.label))
  }

  // MARK: review-f5d S-c

  /// ⟲ S-c: Keep working's run is granted and builds the handoff while its status still shows the safe-point
  /// wait, so F5 reads the move as waiting and may stop it (its deadline ran out, its cause ended). Stopped
  /// by its `stopSteps` — the trigger cleared, the granted run interrupted — the run rolls back as
  /// cancelled and the session stays on its account. The trigger cleared alone lets it move after F5 said
  /// the session stayed.
  func testStoppingAGrantedAutomaticMoveRollsItsRunBack() async throws {
    try setUpLimitedPredecessor()
    try setUpSuccessor()
    let gate = BuildGate()
    defer { gate.open() }
    try await harness.startPredecessor()
    harness.makeCoordinator(
      collector: GatedCollector(gate: gate, inner: LimitCollector(path: harness.file("transcript-1.jsonl").path)))
    await harness.coordinator.load()
    let isBlocked = await harness.tick(until: { self.isLimitBlocked })
    XCTAssertTrue(isBlocked, "state: \(String(describing: state))")
    let move = move(at: try XCTUnwrap(state), isAutomatic: true)
    var book = FailoverMoveBook().asking(move).starting(move.agent, refusal: nil, usageObservedAt: Date(), at: Date(), uptime: 0).book
    var seen = harness.statuses.count
    let isBuilding = await harness.tick(
      until: {
        self.feed(&book, seen: &seen)
        return gate.isEntered
      }, pressure: move.pressure)
    XCTAssertTrue(isBuilding, "statuses: \(harness.statuses.suffix(2))")
    feed(&book, seen: &seen)
    XCTAssertEqual(harness.statuses.last?.phase, .awaitingSafePoint, "a granted run shows its safe-point wait")
    XCTAssertEqual(book.runs[move.agent]?.isRunning, false, "F5 reads the move as waiting")

    let harness = harness!
    let stopping = Task {
      for step in move.stopSteps {
        switch step {
        case .clearTrigger: await harness.tick()
        case .interruptRun: await harness.coordinator.interruptWithoutWaiting(.cancelled, ifRunning: move.rotationReason)
        case .cancelRequest: await harness.coordinator.withdraw(to: move.rotationTarget, reason: move.rotationReason)
        }
      }
    }
    // The stop lands while the run builds the handoff; the build then goes on.
    try await Task.sleep(nanoseconds: 200_000_000)
    gate.open()
    await stopping.value
    let isOver = await harness.tick(until: {
      guard let last = harness.statuses.last else { return false }
      return last.phase == .rolledBack || last.phase == .rotated
    }, within: 30)

    let status = await harness.coordinator.status
    let phases = await harness.coordinator.phaseHistory
    XCTAssertTrue(isOver, "statuses: \(harness.statuses.suffix(3))")
    XCTAssertEqual(status.phase, .rolledBack, "phases: \(phases)")
    XCTAssertEqual(status.lastRollback, .cancelled)
    let load = await harness.store.load()
    XCTAssertEqual(load.lineage?.activeGeneration, .first, "the session stays on its account")
    XCTAssertEqual(harness.read("a-stdin.log"), "", "A1")
  }

  /// Holds the CommandOS-built handoff's collection until `open()`: a granted run waits there, still
  /// showing its safe-point wait.
  private final class BuildGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?

    var isEntered: Bool { lock.withLock { entered } }

    func pass() async {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let isOpen = lock.withLock { () -> Bool in
          entered = true
          if !opened { waiter = continuation }
          return opened
        }
        if isOpen { continuation.resume() }
      }
    }

    func open() {
      let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
        opened = true
        defer { waiter = nil }
        return waiter
      }
      waiting?.resume()
    }
  }

  private struct GatedCollector: HandoffInputCollector {
    let gate: BuildGate
    let inner: LimitCollector

    func collect(for agent: AgentRef) async throws -> HandoffBuilderInput {
      await gate.pass()
      return try await inner.collect(for: agent)
    }
  }

  /// Feeds every status since `seen` to `book`.
  private func feed(_ book: inout FailoverMoveBook, seen: inout Int) {
    let statuses = harness.statuses
    while seen < statuses.count {
      let previous = seen > 0 ? statuses[seen - 1] : .nominal
      book = book.noting(statuses[seen], previous: previous, of: harness.agentID, at: Date(), uptime: 0).book
      seen += 1
    }
  }

  /// Appends `line` to the fake's spool as the helper would now, its time stamped.
  private func appendNow(_ line: String, to name: String) throws {
    let stamped = line.replacingOccurrences(
      of: "\"at\":1,", with: "\"at\":\(String(format: "%.3f", Date().timeIntervalSince1970)),")
    let handle = try FileHandle(forWritingTo: harness.file(name))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(stamped.utf8))
  }

  /// The built handoff's transcript side, as `AgentHandoffInputs` reads it for a limit-blocked session.
  private struct LimitCollector: HandoffInputCollector {
    let path: String

    func collect(for agent: AgentRef) async throws -> HandoffBuilderInput {
      HandoffBuilderInput(
        entries: try HandoffTranscript.entries(path: path, provider: .claude), reason: "The account hit its usage limit")
    }
  }
}
