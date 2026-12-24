import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-cl1b (rot1 delta), review-flag1 SHOULD-1: a rotation's start asks the agent's arbiter for its
/// lease, a hop to another actor. A stopper that lands on the coordinator during that hop finds no run to
/// stop — Cancel, an interrupt (F5 stopping its move), a Relaunch's rollback, F5's withdrawal —
/// and the start went on anyway. Each one now fires the pending start's interruption, which the start checks
/// once the arbiter answers. The held Continue's write takes the same hop, and input in the successor
/// meanwhile drops the Continue: it must not be typed then.
///
/// The App's `RotationAgent` pipeline already runs Cancel, interrupt and withdraw only after the observation
/// before them returns, so those never land in the hop from there. These tests guard the direct callers: the
/// Relaunch's rollback (`RotationService.rollBackForRelaunch`) and any caller outside the pipeline. The
/// arbiter's own limit hit never calls the coordinator's `interrupt(_:)`: it reaches a start only through the
/// closure the start gave `acquire`. They hold the arbiter's own executor, so the hop waits while the test
/// applies the stopper or the input.
final class ArbiterHopTests: XCTestCase {
  private let target = RotationTarget(account: .claudeWork, model: "opus")

  private func continues(_ fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
  }

  /// Sends `start` and holds it at the arbiter hop, applies `stop` there, then opens the hop. `stops`: the
  /// stopper is expected to fire the pending start's interruption (an interrupt waits for the start to end,
  /// so the stopper runs in a task of its own). Returns the run's end, bounded.
  private func stopAtTheHop(
    _ fixture: RotationFixture, stops: Bool, start: @escaping @Sendable (RotationCoordinator) async -> Void,
    stop: @escaping @Sendable (RotationCoordinator) async -> Void, file: StaticString = #filePath, line: UInt = #line
  ) async throws -> RotationStatus? {
    let coordinator = fixture.coordinator
    let hold = try ArbiterHold(fixture.arbiter)
    let started = Task { await start(coordinator) }
    let isAtHop = await eventually { await coordinator.pendingStart != nil }
    XCTAssertTrue(isAtHop, "the start never reached the arbiter", file: file, line: line)
    let stopped = Task { await stop(coordinator) }
    if stops {
      let isFired = await eventually { await coordinator.pendingStart?.interruption.reason != nil }
      XCTAssertTrue(isFired, "the stopper never reached the pending start", file: file, line: line)
    } else {
      await stopped.value
    }
    await hold.open()
    await started.value
    await stopped.value
    return await fixture.runEnd()
  }

  /// Nothing started: nothing typed, no phase, the lease given back.
  private func assertNothingStarted(
    _ fixture: RotationFixture, _ ended: RotationStatus?, _ label: String, file: StaticString = #filePath,
    line: UInt = #line
  ) async {
    XCTAssertNotNil(ended, "the run never ended, \(label)", file: file, line: line)
    await expectEqual(await fixture.control.writes.count, 0, label, file: file, line: line)
    await expectEqual(await fixture.coordinator.phaseHistory, [], label, file: file, line: line)
    await expectNil(await fixture.arbiter.current, "the lease was not given back, \(label)", file: file, line: line)
    let isPending = await fixture.coordinator.pendingStart != nil
    XCTAssertFalse(isPending, label, file: file, line: line)
  }

  private func rotateNow(_ fixture: RotationFixture) -> @Sendable (RotationCoordinator) async -> Void {
    { coordinator in await coordinator.observe(fixture.observation(fraction: 0.80, owner: .rotateNow)) }
  }

  /// ⟲ Cancel while the arbiter answers: the start it cancelled never runs — for Chase's Rotate Now and for an
  /// automatic start alike. Cancel holds the episode, so the next observation starts nothing either.
  func testACancelDuringTheArbiterHopStartsNothing() async throws {
    for owner in [OwnerCommand.rotateNow, nil] {
      let fixture = try await RotationFixture.make()
      let ended = try await stopAtTheHop(
        fixture, stops: true, start: { await $0.observe(fixture.observation(fraction: 0.80, owner: owner)) },
        stop: { await $0.command(.cancel) })

      let label = "owner \(String(describing: owner))"
      await assertNothingStarted(fixture, ended, label)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.80))
      _ = await fixture.runEnd()
      await expectEqual(await fixture.control.writes.count, 0, "the next observation started it, \(label)")
    }
  }

  /// ⟲ Control: with no stopper in the hop, the same start runs.
  func testWithNoStopperTheHeldStartRuns() async throws {
    let fixture = try await RotationFixture.make()
    let ended = try await stopAtTheHop(fixture, stops: false, start: rotateNow(fixture), stop: { _ in })
    XCTAssertEqual(ended?.phase, .rotated)
  }

  /// ⟲ A direct `interrupt(_:)` — from a caller outside the pipeline — while the arbiter answers stops the
  /// start, and returns only once the start has ended: its lease is back by then.
  func testAnInterruptDuringTheArbiterHopStartsNothing() async throws {
    let fixture = try await RotationFixture.make()
    let arbiter = fixture.arbiter
    let afterInterrupt = Flag()
    let ended = try await stopAtTheHop(fixture, stops: true, start: rotateNow(fixture)) { coordinator in
      await coordinator.interrupt(.usageLimit)
      let isOver = await coordinator.pendingStart == nil
      let lease = await arbiter.current
      afterInterrupt.set(isOver && lease == nil)
    }
    await assertNothingStarted(fixture, ended, "interrupt")
    XCTAssertTrue(afterInterrupt.value, "interrupt returned before the start ended")
  }

  /// ⟲ While a start waits for its lease, an observation or Chase's Rotate To starts no second one: a stopper
  /// then stops the start there is.
  func testNoSecondStartDuringTheArbiterHop() async throws {
    let target = self.target
    let fixture = try await RotationFixture.make()
    let ended = try await stopAtTheHop(fixture, stops: true, start: rotateNow(fixture)) { coordinator in
      await coordinator.observe(fixture.observation(fraction: 0.80))
      await coordinator.rotate(to: target.account, model: target.model, reason: .owner, handoff: .agentWritten)
      await coordinator.command(.cancel)
    }
    await assertNothingStarted(fixture, ended, "a second start")
  }

  /// ⟲ F5 stopping its own automatic move: only a start of that reason stops.
  func testAnInterruptOfTheStartsReasonStopsIt() async throws {
    let fixture = try await RotationFixture.make()
    let ended = try await stopAtTheHop(
      fixture, stops: true, start: rotateNow(fixture), stop: { await $0.interrupt(.cancelled, ifRunning: .owner) })
    await assertNothingStarted(fixture, ended, "interrupt if running .owner")

    let other = try await RotationFixture.make()
    let ran = try await stopAtTheHop(
      other, stops: false, start: rotateNow(other), stop: { await $0.interrupt(.cancelled, ifRunning: .contextFull) })
    XCTAssertEqual(ran?.phase, .rotated, "another reason's interrupt stopped it")
  }

  /// ⟲ The same stop as the App's pipeline sends it, returning at once (review-rot2 LOW-1): a start of that
  /// reason waiting for its lease stops; one of another reason runs.
  func testAStopWithoutWaitingOfTheStartsReasonStopsIt() async throws {
    let fixture = try await RotationFixture.make()
    let ended = try await stopAtTheHop(
      fixture, stops: true, start: rotateNow(fixture),
      stop: { await $0.interruptWithoutWaiting(.cancelled, ifRunning: .owner) })
    await assertNothingStarted(fixture, ended, "interrupt without waiting if running .owner")

    let other = try await RotationFixture.make()
    let ran = try await stopAtTheHop(
      other, stops: false, start: rotateNow(other),
      stop: { await $0.interruptWithoutWaiting(.cancelled, ifRunning: .contextFull) })
    XCTAssertEqual(ran?.phase, .rotated, "another reason's stop stopped it")
  }

  /// ⟲ A Relaunch of the start's predecessor (a direct call in the App) stops it; a Relaunch of another
  /// generation does not.
  func testARelaunchsRollbackDuringTheArbiterHopStartsNothing() async throws {
    let fixture = try await RotationFixture.make()
    let ended = try await stopAtTheHop(
      fixture, stops: true, start: rotateNow(fixture), stop: { await $0.rollBackForRelaunch(of: fixture.first) })
    await assertNothingStarted(fixture, ended, "relaunch")

    let other = try await RotationFixture.make()
    let ran = try await stopAtTheHop(
      other, stops: false, start: rotateNow(other), stop: { await $0.rollBackForRelaunch(of: other.second) })
    XCTAssertEqual(ran?.phase, .rotated, "another generation's relaunch stopped it")
  }

  /// ⟲ F5 withdrawing the owner's move it sent stops that move's start; a withdrawal of another move does not.
  func testAWithdrawalDuringTheArbiterHopStartsNothing() async throws {
    let target = self.target
    let move: @Sendable (RotationCoordinator) async -> Void = {
      await $0.rotate(to: target.account, model: target.model, reason: .owner, handoff: .agentWritten)
    }
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1))
    let ended = try await stopAtTheHop(
      fixture, stops: true, start: move, stop: { await $0.withdraw(to: target, reason: .owner) })
    await assertNothingStarted(fixture, ended, "withdraw")

    let other = try await RotationFixture.make()
    await other.coordinator.observe(other.observation(fraction: 0.1))
    let sonnet = RotationTarget(account: target.account, model: "sonnet")
    let ran = try await stopAtTheHop(other, stops: false, start: move, stop: { await $0.withdraw(to: sonnet, reason: .owner) })
    XCTAssertEqual(ran?.phase, .rotated, "another move's withdrawal stopped it")
  }

  /// ⟲ Input in the successor while the held Continue's write waits on the arbiter drops the Continue: it is
  /// not typed, and the lease goes back.
  func testInputDuringTheContinuesArbiterHopTypesNothing() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    await fixture.control.queueWriteOutcomes([.recorded, .held("agent is working")])
    await fixture.rotateFully()
    await expectEqual(await coordinator.pendingContinue, fixture.second)
    let typed = await continues(fixture)

    let hold = try ArbiterHold(fixture.arbiter)
    let observed = Task { await coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05)) }
    let isAtHop = await eventually { await coordinator.lastObservation?.agent == fixture.second }
    XCTAssertTrue(isAtHop, "the successor's observation never reached the arbiter")
    await coordinator.activity(.userInput, of: fixture.second)
    await hold.open()
    _ = await observed.value

    await expectEqual(await continues(fixture), typed, "the Continue was typed after the input")
    await expectNil(await coordinator.pendingContinue)
    await expectNil(await fixture.arbiter.current, "the lease was not given back")
  }
}

/// A yes or no set from another task.
private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var isSet = false

  func set(_ newValue: Bool) { lock.withLock { isSet = newValue } }

  var value: Bool { lock.withLock { isSet } }
}

/// Holds an arbiter's own executor busy until `open()`: an `acquire` sent meanwhile waits behind it, while
/// the coordinator that sent it is free to take a command.
private final class ArbiterHold: Sendable {
  private let gate = DispatchSemaphore(value: 0)
  private let task: Task<Void, Never>

  init(_ arbiter: AgentAutomationArbiter) throws {
    let entered = DispatchSemaphore(value: 0)
    let gate = self.gate
    task = Task.detached { await occupy(arbiter, entered: entered, gate: gate) }
    guard waited(entered) else { throw HoldError.neverEntered }
  }

  func open() async {
    gate.signal()
    await task.value
  }

  private enum HoldError: Error {
    case neverEntered
  }
}

/// Runs on `arbiter`'s executor until `gate` opens, at most 20 s.
private func occupy(_ arbiter: isolated AgentAutomationArbiter, entered: DispatchSemaphore, gate: DispatchSemaphore) {
  entered.signal()
  _ = gate.wait(timeout: .now() + 20)
}

private func waited(_ semaphore: DispatchSemaphore, seconds: TimeInterval = 5) -> Bool {
  semaphore.wait(timeout: .now() + seconds) == .success
}

/// Asks `condition` every 5 ms for up to `seconds`; false when it never held.
private func eventually(_ seconds: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while Date() < deadline {
    if await condition() { return true }
    try? await Task.sleep(nanoseconds: 5_000_000)
  }
  return false
}
