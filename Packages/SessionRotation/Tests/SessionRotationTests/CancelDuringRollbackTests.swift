import enum AgentSignalsCore.TurnSettle
import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// review-cl1b on rot1 (d): Chase's Cancel can land while a rollback that goes back to the safe point still
/// runs its awaits — ending the fresh session, the journal append, unlock and release. Cancel's own
/// interruption comes too late to be the reason then. The rollback re-reads the run after its awaits:
/// cancelled, it brings back no owner request, counts nothing toward the own-turn hold and leaves no wait.
/// The next observation starts nothing, as after a Cancel that came once the run ended.
final class CancelDuringRollbackTests: XCTestCase {
  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)

  /// A fixture whose journal applies Cancel inside the rollback's own `rolledBack` append.
  private func cancellingInsideTheRollback() async throws -> RotationFixture {
    let box = HookBox()
    let fixture = try await RotationFixture.make(wrap: { RollbackHookJournal(inner: $0, box: box) })
    let coordinator = fixture.coordinator
    box.set { await coordinator.command(.cancel) }
    return fixture
  }

  /// Nothing came back: no request, no count, no wait; the next observation (no owner command) types and
  /// starts nothing.
  private func assertNothingCameBack(
    _ ended: RotationStatus?, _ fixture: RotationFixture, writes: Int, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let status = try XCTUnwrap(ended, "the run never ended", file: file, line: line)
    XCTAssertNil(status.wait, "the rollback's wait came back", file: file, line: line)
    let request = await fixture.coordinator.request
    XCTAssertNil(request, "the cancelled request came back", file: file, line: line)
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.goalRollbacks, 0, "the cancelled try counted", file: file, line: line)

    let next = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    _ = await fixture.runEnd()
    XCTAssertNil(next.wait, file: file, line: line)
    let written = await fixture.control.writes.count
    XCTAssertEqual(written, writes, "a rotation started again with no owner command", file: file, line: line)
  }

  /// ⟲ A turn the agent started on its own, at the last look: Cancel during that rollback wins.
  func testCancelDuringAnOwnTurnRollbackBringsNothingBack() async throws {
    for look in [TurnSettle.turnRunning, .backgroundTaskTurnRunning] {
      let fixture = try await cancellingInsideTheRollback()
      await fixture.control.queueTurnLooks([.settled, look])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
      let ended = await fixture.runEnd()

      try await assertNothingCameBack(ended, fixture, writes: 1)
    }
  }

  /// ⟲ A handoff request held at its write: Cancel during that rollback wins, and no held write counts.
  func testCancelDuringAHeldWriteRollbackBringsNothingBack() async throws {
    let fixture = try await cancellingInsideTheRollback()
    await fixture.control.queueWriteOutcomes([.held("The agent is working.")])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    let ended = await fixture.runEnd()

    try await assertNothingCameBack(ended, fixture, writes: 1)
    await expectEqual(await fixture.coordinator.heldRequestWrites, 0)
  }

  /// ⟲ A process the predecessor started during the run: Cancel during that rollback wins.
  func testCancelDuringAProcessRollbackBringsNothingBack() async throws {
    let fixture = try await cancellingInsideTheRollback()
    await fixture.control.queueBackgroundScans([[build], [build]])
    async let advanced = fixture.clock.advanceWhenSleeping(by: 2)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    let ended = await fixture.runEnd()
    let didAdvance = await advanced
    XCTAssertTrue(didAdvance, "the run never waited between its two scans")

    try await assertNothingCameBack(ended, fixture, writes: 1)
  }

  // MARK: A Codex request left in the box (review-echo F1, L1)

  private func codexRollingBack(_ hook: @escaping @Sendable (RotationCoordinator, FakeControl) async -> Void) async throws -> RotationFixture {
    let box = HookBox()
    let fixture = try await RotationFixture.make(account: .codexPersonal, wrap: { RollbackHookJournal(inner: $0, box: box) })
    let (coordinator, control) = (fixture.coordinator, fixture.control)
    box.set { await hook(coordinator, control) }
    return fixture
  }

  /// ⟲ Mutant: `isRequestInTheBox` not asked at the rollback. A Cancel inside a stuck request's rollback wins, as it does at every other rollback: `.inputNotConfirmed` doesn't go back to the safe point, but this one came back, and the erase started a rotation the owner cancelled.
  func testCancelDuringAStuckRequestsRollbackBringsNothingBack() async throws {
    let fixture = try await codexRollingBack { coordinator, _ in await coordinator.command(.cancel) }
    await fixture.control.queueWriteOutcomes([.leftInTheBox])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    let ended = await fixture.runEnd()

    try await assertNothingCameBack(ended, fixture, writes: 1)
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0)
  }

  /// ⟲ Mutant: `hasTypingGoneOff` not asked at the rollback. The toggle in the same window: it dropped the owner's request, and the rollback put it back. It stays dropped, whichever rollback the run was in.
  func testTheToggleDuringARollbackBringsNothingBack() async throws {
    for outcome in [RotationWriteOutcome.leftInTheBox, .held("A dialog shows.")] {
      let fixture = try await codexRollingBack { coordinator, control in
        await control.setTypingOff(true)
        await coordinator.typingWentOff()
      }
      await fixture.control.queueWriteOutcomes([outcome])
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
      let ended = await fixture.runEnd()
      await fixture.control.setTypingOff(false)

      try await assertNothingCameBack(ended, fixture, writes: 1)
    }
  }

  /// ⟲ Mutant: the episode kept. An automatic rotation the toggle caught in that window starts from a clean episode with the toggle back, with its full notice: it doesn't fire at the first look.
  func testTheToggleDuringARollbackLeavesACleanEpisode() async throws {
    let fixture = try await codexRollingBack { coordinator, control in
      await control.setTypingOff(true)
      await coordinator.typingWentOff()
    }
    let notice = RotationTrigger(minimumNotice: 120)
    await fixture.control.queueWriteOutcomes([.leftInTheBox])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, settings: notice))
    fixture.clock.advance(by: 121)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, settings: notice))
    _ = await fixture.runEnd()
    await fixture.control.setTypingOff(false)
    fixture.clock.advance(by: 300)

    let back = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, settings: notice))
    guard case .notice? = back.wait else { return XCTFail("\(String(describing: back.wait))") }
    await expectEqual(await fixture.control.writes.count, 1)
  }

  /// Control: the same Cancel once the run ended brings nothing back either.
  func testCancelAfterTheRollbackBringsNothingBack() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.settled, .backgroundTaskTurnRunning])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    _ = await fixture.runEnd()
    await fixture.coordinator.command(.cancel)

    let next = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    _ = await fixture.runEnd()

    XCTAssertNil(next.wait)
    await expectEqual(await fixture.coordinator.request == nil, true)
    await expectEqual(await fixture.control.writes.count, 1)
  }
}

/// One hook, run once, from another task.
private final class HookBox: @unchecked Sendable {
  private let lock = NSLock()
  private var hook: (@Sendable () async -> Void)?

  func set(_ value: (@Sendable () async -> Void)?) { lock.withLock { hook = value } }

  func take() -> (@Sendable () async -> Void)? {
    lock.withLock {
      defer { hook = nil }
      return hook
    }
  }
}

/// Runs the hook inside the first `rolledBack` append, before it lands: an owner command that comes while
/// the rollback awaits its journal.
private struct RollbackHookJournal: EventJournal {
  let inner: any EventJournal
  let box: HookBox

  func append(stream: JournalStream, expectedRevision: UInt64, commandID: UUID, events: [Data]) async throws
    -> ClosedRange<UInt64>
  {
    let isRollback = events.contains { (try? LineageEvent.decode($0, revision: 0))?.kindName == "rolledBack" }
    if isRollback, let hook = box.take() { await hook() }
    return try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
  }

  func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    try await inner.read(stream: stream, after: revision)
  }

  func head(of stream: JournalStream) async throws -> UInt64 { try await inner.head(of: stream) }
}
