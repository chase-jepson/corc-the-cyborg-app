import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark7 item 3: a run that waits for the CLI's own says so. Before, the wait before the handoff request (Claude's Stop phase, lane-mark6 item 7) and the wait before the launch
/// (lane-mark6 item 1) both showed "Writing a handoff…". Now each has its own words, with Cancel as before; the wait at the switch keeps "Starting a fresh session…", and a run that
/// waits for nothing publishes as before.
final class RunWaitWordsTests: XCTestCase {
  private let root: Int32 = 92_000
  /// The owner's Stop hook, a direct child of the CLI born at the last turn's end.
  private var hook: ProtectedOperation { ProtectedOperation(kind: .process, name: "node", pid: 93_001, parent: root) }

  /// One run below the mark over `stopPhase` and `helpers`, each answered in order; the clock moves on through `waits` polls.
  private func run(
    _ fixture: RotationFixture, stopPhase: [[ProtectedOperation]] = [], helpers: [[ProtectedOperation]] = [], waits: Int
  ) async -> RotationStatus? {
    await fixture.control.queueStopPhaseScans(stopPhase)
    await fixture.control.queueHelperScans(helpers)
    let clock = fixture.clock
    async let made = clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: waits)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    let advanced = await made
    XCTAssertEqual(advanced, waits, "the waits for the CLI's own")
    return ended
  }

  /// Every wait the run's statuses showed, in order, with the phase it showed in; a status with none shows as nil, once per change.
  private func shownWaits(_ fixture: RotationFixture) -> [RotationRunWait?] {
    fixture.statuses.all.map(\.runWait).reduce(into: []) { shown, wait in
      if shown.last != .some(wait) { shown.append(wait) }
    }
  }

  /// ⟲ Mutant "the Stop-phase wait says nothing": while Claude's Stop hook runs at the safe point, the pane says "Waiting for your CLI to finish node. Corc asks for a handoff
  /// after.", in the request's phase. Once the hook ended, the words go before the request is typed. The rotation goes.
  func testTheWaitBeforeTheRequestSaysWhatItWaitsFor() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, stopPhase: [[hook], [hook], []], waits: 2)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    let wait = RotationRunWait(step: .handoffRequest, processes: [hook])
    XCTAssertEqual(wait.description, "Waiting for your CLI to finish node. Corc asks for a handoff after.")
    XCTAssertEqual(shownWaits(fixture), [nil, wait, nil])
    let shown = fixture.statuses.all.filter { $0.runWait == wait }
    XCTAssertFalse(shown.isEmpty)
    XCTAssertTrue(shown.allSatisfy { $0.phase == .requestingHandoff }, "\(shown)")
    let firstSpinUp = try XCTUnwrap(fixture.statuses.all.first { $0.phase == .spinningUp })
    XCTAssertNil(firstSpinUp.runWait)
  }

  /// ⟲ Mutants "the wait before the launch says nothing" and "the words stay after the wait": while the hook from the handoff turn's end runs, the pane says "Waiting for your CLI
  /// to finish node before the fresh session starts.", in the request's phase, before anything launched. The words go before the fresh session starts.
  func testTheWaitBeforeTheLaunchSaysWhatItWaitsFor() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, helpers: [[hook], [hook], []], waits: 2)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    let wait = RotationRunWait(step: .launch, processes: [hook])
    XCTAssertEqual(wait.description, "Waiting for your CLI to finish node before the fresh session starts.")
    XCTAssertEqual(shownWaits(fixture), [nil, wait, nil])
    XCTAssertTrue(fixture.statuses.all.filter { $0.runWait == wait }.allSatisfy { $0.phase == .requestingHandoff })
    let firstSpinUp = try XCTUnwrap(fixture.statuses.all.first { $0.phase == .spinningUp })
    XCTAssertNil(firstSpinUp.runWait, "the words outlived the wait")
    let entries = await fixture.log.entries
    let launch = try XCTUnwrap(entries.firstIndex(of: "launch#2"), "\(entries)")
    XCTAssertGreaterThan(launch, 0)
  }

  /// R4's flash was a callback between the helper timeout and rollback, not the final banner.
  /// Inspect every callback, including repeated publications of requestingHandoff.
  func testPrelaunchTimeoutKeepsItsWaitThroughEveryRequestPhaseStatus() async throws {
    let fixture = try await RotationFixture.make()
    let polls = Int(RotationCoordinator.helperWaitLimit / RotationCoordinator.helperLookPoll)
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: polls + 2))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    for _ in 0..<200 {
      if await fixture.coordinator.status.runWait?.step == .launch { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let active = await fixture.coordinator.status
    XCTAssertEqual(active.runWait?.step, .launch)
    // A fresh reading in the same phase must retain the wait, not redraw a generic phase banner.
    let samePhase = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, cliHelpers: [hook]))
    XCTAssertEqual(samePhase.phase, .requestingHandoff)
    XCTAssertEqual(samePhase.runWait?.step, .launch)
    let advanced = await fixture.clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: polls)
    XCTAssertEqual(advanced, polls)
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook]))
    let statuses = fixture.statuses.all
    let firstWait = try XCTUnwrap(statuses.firstIndex { $0.runWait?.step == .launch })
    let rollback = try XCTUnwrap(statuses[firstWait...].firstIndex { $0.phase != .requestingHandoff })
    XCTAssertGreaterThan(rollback, firstWait)
    XCTAssertGreaterThan(statuses[firstWait..<rollback].count, 1, "the same-phase reading was not published")
    XCTAssertTrue(statuses[firstWait..<rollback].allSatisfy { $0.runWait?.step == .launch },
      "a request-phase callback lost the wait before rollback: \(statuses[firstWait...rollback])")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1)
    await expectEqual(await fixture.log.contains("launch#2"), false)
  }

  func testSuccessfulPrelaunchReleaseShowsReadyThroughSamePhasePreflight() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await run(fixture, helpers: [[hook], []], waits: 1)

    XCTAssertEqual(ended?.phase, .rotated)
    let statuses = fixture.statuses.all
    let wait = try XCTUnwrap(statuses.firstIndex { $0.phase == .requestingHandoff && $0.runWait?.step == .launch })
    let release = try XCTUnwrap(statuses[wait...].firstIndex { $0.phase == .requestingHandoff && $0.runWait == nil && $0.handoffDisplay == .readyToLaunch })
    let spinUp = try XCTUnwrap(statuses[release...].firstIndex { $0.phase == .spinningUp })
    XCTAssertLessThan(release, spinUp)
    XCTAssertFalse(statuses[release..<spinUp].contains { $0.handoffDisplay == .writing },
      "the completed handoff was called writing during preflight")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1)
  }

  func testStopPhaseReleasePreparesBeforeTheRealRequest() async throws {
    let fixture = try await RotationFixture.make()
    let ended = await run(fixture, stopPhase: [[hook], []], waits: 1)

    XCTAssertEqual(ended?.phase, .rotated)
    let statuses = fixture.statuses.all
    let wait = try XCTUnwrap(statuses.firstIndex { $0.phase == .requestingHandoff && $0.runWait?.step == .handoffRequest })
    let release = try XCTUnwrap(statuses[wait...].firstIndex { $0.phase == .requestingHandoff && $0.runWait == nil })
    XCTAssertEqual(statuses[release].handoffDisplay, .preparingRequest)
    XCTAssertTrue(statuses[(release + 1)...].contains { $0.phase == .requestingHandoff && $0.handoffDisplay == .writing })
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1)
  }

  func testStopPhaseTimeoutKeepsItsWaitUntilRollback() async throws {
    let fixture = try await RotationFixture.make()
    let polls = Int(RotationCoordinator.helperWaitLimit / RotationCoordinator.helperLookPoll)
    let ended = await run(fixture, stopPhase: Array(repeating: [hook], count: polls + 2), waits: polls)

    XCTAssertEqual(ended?.wait, .cliHelpersRunning([hook]))
    let statuses = fixture.statuses.all
    let firstWait = try XCTUnwrap(statuses.firstIndex { $0.runWait?.step == .handoffRequest && $0.phase == .requestingHandoff })
    let rollback = try XCTUnwrap(statuses[firstWait...].firstIndex { $0.phase != .requestingHandoff })
    XCTAssertTrue(statuses[firstWait..<rollback].allSatisfy { $0.runWait?.step == .handoffRequest })
    await expectEqual(await fixture.log.count(prefix: "write#1"), 0)
  }

  func testCancelDuringPrelaunchWaitNeverPublishesAFalseWritingStatus() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueHelperScans(Array(repeating: [hook], count: 20))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    for _ in 0..<200 {
      if await fixture.coordinator.status.runWait?.step == .launch { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    await fixture.coordinator.command(.cancel)
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .rolledBack)
    let statuses = fixture.statuses.all
    let firstWait = try XCTUnwrap(statuses.firstIndex { $0.runWait?.step == .launch })
    let rollback = try XCTUnwrap(statuses[firstWait...].firstIndex { $0.phase != .requestingHandoff })
    XCTAssertTrue(statuses[firstWait..<rollback].allSatisfy { $0.runWait?.step == .launch })
  }

  /// ⟲ Mutant "every helper wait says it waits for the launch": a hook born since the launch, seen right before the switch, is waited for in the switch's own words, never the
  /// launch's. lane-mark15 L1c (headed-mark6 R2) replaced the silent wait here ("Starting a fresh session…" under the input lock's words, 2:31 live): the locked pane says what
  /// the run waits for, with Cancel, only while it waits (phase `paused`). Two names read as one list.
  func testTheWaitAtTheSwitchSaysWhatItWaitsFor() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, helpers: [[], [hook], []], waits: 1)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    let wait = RotationRunWait(step: .cutover, processes: [hook])
    XCTAssertEqual(shownWaits(fixture), [nil, wait, nil])
    XCTAssertTrue(fixture.statuses.all.filter { $0.runWait == wait }.allSatisfy { $0.phase == .paused })
    let npm = ProtectedOperation(kind: .process, name: "npm", pid: 93_100, parent: root)
    XCTAssertEqual(
      RotationRunWait(step: .launch, processes: [npm, hook]).description, "Waiting for your CLI to finish npm, node before the fresh session starts.")
  }

  /// A run with nothing of the CLI's own running shows no wait at all, and publishes what it did before this change.
  func testAPlainRunShowsNoWait() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await run(fixture, waits: 0)

    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertEqual(shownWaits(fixture), [nil])
  }

  /// ⟲ lane-mark10 item 8 (headed-mark2 M1), mutant "a busy pane hides the Stop phase": Rotate Now while Claude prints through its Stop hooks ("running stop hooks…"), so the
  /// pane reads busy, not at its prompt. The wait says what it waits for in the run's own words, as the mark's run says it: "Waiting for your CLI to finish node. Corc asks for a handoff
  /// after.", with Cancel. Live it said "Rotating when the agent pauses." the whole time. With no hook of the last turn's end, a busy pane keeps its own words, and so does an idle hold.
  func testABusyPaneInTheStopPhaseSaysWhatTheRotationWaitsFor() async throws {
    let fixture = try await RotationFixture.make()
    let printing = RotationInputState.busy("The session is still printing.")

    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.5, input: printing, owner: .rotateNow, stopPhase: [hook]))

    XCTAssertEqual(held.phase, .awaitingSafePoint)
    XCTAssertEqual(held.wait, .notAtPrompt("The session is still printing."))
    XCTAssertEqual(held.runWait, RotationRunWait(step: .handoffRequest, processes: [hook]))
    XCTAssertEqual(held.runWait?.description, "Waiting for your CLI to finish node. Corc asks for a handoff after.")
    await expectEqual(await fixture.log.contains("write#1"), false)

    let ended = await fixture.coordinator.observe(fixture.observation(fraction: 0.5, input: printing))
    XCTAssertEqual(ended.wait, .notAtPrompt("The session is still printing."))
    XCTAssertNil(ended.runWait, "the hook ended")
    let drafted = await fixture.coordinator.observe(fixture.observation(fraction: 0.5, input: .idleHold("You have text typed."), stopPhase: [hook]))
    XCTAssertEqual(drafted.wait, .idleHold("You have text typed."))
    XCTAssertNil(drafted.runWait, "an idle hold keeps its words")
  }
}
