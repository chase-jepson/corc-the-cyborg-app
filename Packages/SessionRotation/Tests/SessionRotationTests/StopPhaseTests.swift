import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark6 item 7, headed-mark H3 try 3 (Claude 2.1.318): Claude runs its Stop hooks after a turn's reply, and Corc's own fires early among them, so Corc's safe point came while the
/// owner's 360 s test hook still ran ("running Stop hooks 9/10"). Corc typed its handoff request then; Claude queued it ("Press up to edit queued messages"), and the run sat at "Writing a
/// handoff…" for 6 minutes. Now nothing is typed while what the CLI started at the end of the agent's last turn still runs: not the handoff request, and not the Continue into the fresh
/// session, whose kickoff turn's end starts the same hooks there. The run waits with the pane unlocked, inside its one budget for the CLI's own, and goes back named at its end.
final class StopPhaseTests: XCTestCase {
  private let root: Int32 = 92_000
  /// The owner's Stop hook, a direct child of the CLI born at the last turn's end.
  private var hook: ProtectedOperation { ProtectedOperation(kind: .process, name: "node", pid: 93_001, parent: root) }

  /// One run below the mark whose Stop-phase looks answer `stopPhase` in order; the clock moves on through `waits` polls.
  private func run(_ fixture: RotationFixture, stopPhase: [[ProtectedOperation]], waits: Int) async -> RotationStatus? {
    await fixture.control.queueStopPhaseScans(stopPhase)
    let clock = fixture.clock
    async let made = clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: waits)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    let advanced = await made
    XCTAssertEqual(advanced, waits, "the waits for the Stop phase")
    return ended
  }

  /// ⟲ H3 try 3, mutant "types into the Stop phase": the hook runs at the safe point. Corc types its handoff request only after the look that finds it ended, 3 s later, and the pane
  /// was never locked meanwhile. The rotation goes.
  func testTheRequestWaitsForTheStopPhase() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, stopPhase: [[hook], [hook], [hook], []], waits: 3)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    let entries = await fixture.log.entries
    let places = await fixture.control.stopPhaseLookPlaces
    let request = try XCTUnwrap(entries.firstIndex { $0.hasPrefix("write#1") }, "\(entries)")
    XCTAssertGreaterThanOrEqual(places.count, 4, "\(places)")
    XCTAssertTrue(places.prefix(4).allSatisfy { $0 <= request }, "typed while the Stop hook ran: \(places), \(entries)")
    XCTAssertFalse(entries[..<request].contains("lock#1"), "the pane was locked during the wait: \(entries)")
  }

  private static let stillPrinting = RotationWriteOutcome.held("The session is still printing.")

  /// ⟲ lane-mark12 item 8 (headed-mark3 N2, N5), mutant "the request goes at once": the run waited for the Stop hook, and it ended; Claude prints as its Stop phase ends, so the
  /// quiet rule holds the first writes. The run tries again in the same run until the pane is quiet: no rollback, the request typed once. Live, it rolled back with "The session is
  /// still printing." and typed the request on its retry.
  func testTheRequestWaitsForThePanesQuietAfterTheStopPhase() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueWriteOutcomes([Self.stillPrinting, Self.stillPrinting, .recorded])

    let ended = await run(fixture, stopPhase: [[hook], []], waits: 3)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.coordinator.phaseHistory.contains(.rolledBack), false)
    await expectEqual(await fixture.log.count(prefix: "write#1"), 3, "two held tries, then the request")
  }

  /// ⟲ Mutant "it counts as any held write": the pane prints past the wait for its quiet, and the run goes back held at the write. That rollback counts toward no retry hold
  /// (no held write in a row) and no hourly cap (the automatic start is forgotten): a slow Stop hook plus one other hiccup must not stall the night. Nothing was typed.
  func testAHoldAtTheStopPhasesEndCountsTowardNothing() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueWriteOutcomes(Array(repeating: Self.stillPrinting, count: 40))

    let ended = await run(fixture, stopPhase: [[hook], []], waits: 6)

    XCTAssertEqual(ended?.wait, .notAtPrompt("The session is still printing."), "back to its safe point")
    await expectEqual(await fixture.coordinator.phaseHistory.contains(.rolledBack), true)
    await expectEqual(await fixture.coordinator.lastRollback, .heldAtWrite("The session is still printing."))
    await expectEqual(await fixture.coordinator.heldRequestWrites, 0)
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.automaticStarts, [], "the try counted toward the hourly cap")
    XCTAssertEqual(guards.consecutiveFailures, 0)
    XCTAssertEqual(guards.goalRollbacks, 0)
  }

  /// ⟲ The 360 s hook of H3, mutant "types at the budget's end": it outlives the run's 5-minute budget for the CLI's own. The run goes back to its banner, which names it as the CLI's,
  /// and nothing was typed into the pane: no request, no launch, no end.
  func testAStopHookPastTheBudgetSendsTheRunBackWithNothingTyped() async throws {
    let fixture = try await RotationFixture.make()
    let waits = Int(RotationCoordinator.helperWaitLimit / RotationCoordinator.helperLookPoll)

    let ended = await run(fixture, stopPhase: Array(repeating: [hook], count: waits + 5), waits: waits)

    XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook]))
    XCTAssertEqual(ended?.wait?.description, "Your CLI is still running node. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.")
    await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([hook]))
    let entries = await fixture.log.entries
    XCTAssertFalse(entries.contains { $0.hasPrefix("write#1") }, "typed into the Stop phase: \(entries)")
    XCTAssertFalse(entries.contains("launch#2"), "\(entries)")
    XCTAssertFalse(entries.contains("end#1"), "\(entries)")
  }

  /// ⟲ Mutant "the pane is locked for the wait": the owner's key during the wait stops the run, "You typed", and nothing is typed.
  func testAnOwnersKeyDuringTheStopPhaseStopsTheRun() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueStopPhaseScans(Array(repeating: [hook], count: 20))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let waited = await fixture.clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: 2)
    XCTAssertEqual(waited, 2)

    await fixture.coordinator.activity(.userInput, of: fixture.first)
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .rolledBack)
    await expectEqual(await fixture.coordinator.lastRollback, .youTyped)
    let entries = await fixture.log.entries
    XCTAssertFalse(entries.contains { $0.hasPrefix("write#1") }, "\(entries)")
    XCTAssertFalse(entries.contains("lock#1"), "\(entries)")
  }

  /// ⟲ Mutant "Continue goes into the fresh session's Stop phase": the fresh session's kickoff turn ended, and its own copy of the hook runs. The held Continue isn't typed then; the
  /// next reading of the fresh session at its prompt, with the hook gone, types it.
  func testContinueWaitsForTheFreshSessionsStopPhase() async throws {
    let fixture = try await RotationFixture.make()
    // The look before the request finds nothing; the look before the Continue finds the fresh session's hook.
    await fixture.control.queueStopPhaseScans([[], [hook]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.log.contains("write#2"), false, "Continue went into the Stop phase")
    let asked = await fixture.control.stopPhaseAgents
    XCTAssertEqual(asked.last?.generation.rawValue, 2, "the look before the Continue read the fresh session: \(asked)")

    await fixture.coordinator.observe(fixture.observation(Generation(rawValue: 2)!, input: .atPrompt))

    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "the held Continue never went in")
  }

  /// A plain rotation takes one look before the request and one before the Continue, and its log is as before.
  func testAPlainRotationTakesOneLookBeforeEachWrite() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, stopPhase: [], waits: 0)

    XCTAssertEqual(ended?.phase, .rotated)
    await expectEqual(await fixture.control.stopPhaseLooks, 2)
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1)
  }
}
