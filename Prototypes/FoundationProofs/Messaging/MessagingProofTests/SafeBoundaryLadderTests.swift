import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the A1-2 hooks-first safe-boundary detection ladder. Pure detector, exercised
/// entirely against constructed observations — no session, no hook process, no provider usage.
final class SafeBoundaryLadderTests: XCTestCase {
  private let detector = SafeBoundaryDetector(constants: .reference)
  private let t0 = Date(timeIntervalSince1970: 10_000)
  private func at(_ offset: TimeInterval) -> Date { t0.addingTimeInterval(offset) }

  private func stop(_ session: String, _ offset: TimeInterval) -> HookSignal {
    HookSignal(event: .stop, sessionID: session, timestamp: at(offset))
  }
  private func start(_ session: String, _ offset: TimeInterval) -> HookSignal {
    HookSignal(event: .sessionStart, sessionID: session, timestamp: at(offset))
  }

  // MARK: - Layer 1: Stop boundary after the post-Stop quiet window.

  func testStopBoundaryDetectedAtPrimaryAfterQuietWindow() {
    let obs = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [stop("A", 0)], activeTurnStartedAt: nil,
      ptyQuiescentSince: nil, processAlive: true, newestObservedEventAt: at(0))

    let elapsed = detector.detect(obs, now: at(2.0))  // 2.0 > 1.5 quiet window
    XCTAssertEqual(elapsed.layer, .hookPrimary)
    XCTAssertTrue(elapsed.atIdleBoundary, "post-Stop quiet elapsed → idle boundary at layer 1")

    let withinQuiet = detector.detect(obs, now: at(1.0))  // 1.0 < 1.5
    XCTAssertEqual(withinQuiet.layer, .hookPrimary)
    XCTAssertFalse(withinQuiet.atIdleBoundary, "within the quiet window the adapter must hold")
  }

  // MARK: - Layer 1: idle-at-launch (SessionStart, no turn) is idle-FIRST, not a downgrade.

  func testIdleAtLaunchDetectedAtPrimaryLayer() {
    let obs = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [start("A", 0)], activeTurnStartedAt: nil,
      ptyQuiescentSince: nil, processAlive: true, newestObservedEventAt: at(0))

    let detection = detector.detect(obs, now: at(0.1))
    XCTAssertEqual(detection.layer, .hookPrimary)
    XCTAssertTrue(detection.atIdleBoundary, "idle-at-launch detects at layer 1, not as a downgrade")
  }

  // MARK: - Layer 1: an active turn submitted after the last Stop holds until the NEXT Stop.

  func testActiveTurnAfterStopHoldsUntilNextStopBoundary() {
    // A prior Stop exists (t=0), then the harness submits a busy turn at t=1. Even long after, the OLD
    // Stop must NOT be treated as an idle boundary — the new turn is in flight.
    let obs = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [start("A", -1), stop("A", 0)], activeTurnStartedAt: at(1),
      ptyQuiescentSince: nil, processAlive: true, newestObservedEventAt: at(1))

    let held = detector.detect(obs, now: at(5))  // 5s past the old Stop, but a turn is running
    XCTAssertEqual(held.layer, .hookPrimary)
    XCTAssertFalse(held.atIdleBoundary, "an active turn after the last Stop holds — never inject mid-turn")

    // Once the busy turn's Stop lands (t=6) and the quiet window elapses, the boundary opens.
    let obsAfter = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [start("A", -1), stop("A", 0), stop("A", 6)],
      activeTurnStartedAt: at(1), ptyQuiescentSince: nil, processAlive: true,
      newestObservedEventAt: at(6))
    let opened = detector.detect(obsAfter, now: at(8))  // 8 - 6 = 2 > 1.5
    XCTAssertTrue(opened.atIdleBoundary, "the new turn's Stop + quiet window opens the boundary")
  }

  // MARK: - Staleness T: a stale hook downgrades to the PTY fallback (mutation 10 target).

  func testStaleHookSignalDowngradesToPtyFallback() {
    // The newest hook is a Stop at t=0, but events kept happening (newest observed at t=40) with NO new
    // hook — the hook process has gone quiet. 40 > 30 (T) → downgrade to PTY quiescence.
    let obs = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [stop("A", 0)], activeTurnStartedAt: nil,
      ptyQuiescentSince: at(38), processAlive: true, newestObservedEventAt: at(40))

    let detection = detector.detect(obs, now: at(40))  // 40 - 38 = 2 > 0.75 debounce
    XCTAssertEqual(
      detection.layer, .ptyFallback, "a hook older than T no longer outranks the PTY fallback")
    XCTAssertTrue(detection.atIdleBoundary)
    XCTAssertTrue(detection.note.contains("stale"), "the downgrade is recorded")
  }

  // MARK: - Ladder order: a FRESH hook holding an active turn outranks PTY quiescence.

  func testFreshHookActiveTurnOutranksPtyQuiescence() {
    // The PTY looks quiescent, but a FRESH hook says a turn is in flight. Primary must win → hold.
    // (If the ladder consulted the PTY layer here it would inject mid-turn — the mutation-10 hazard.)
    let obs = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [stop("A", 0)], activeTurnStartedAt: at(1),
      ptyQuiescentSince: at(1), processAlive: true, newestObservedEventAt: at(2))

    let detection = detector.detect(obs, now: at(5))
    XCTAssertEqual(detection.layer, .hookPrimary, "a fresh hook outranks the lower layers")
    XCTAssertFalse(detection.atIdleBoundary, "the fresh hook holds — no injection while the turn runs")
  }

  // MARK: - Layer 3: process backstop when no hooks and no quiescence.

  func testProcessBackstopWhenNoTurnEvidence() {
    let obs = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [], activeTurnStartedAt: nil, ptyQuiescentSince: nil,
      processAlive: true, newestObservedEventAt: nil)
    let detection = detector.detect(obs, now: at(0))
    XCTAssertEqual(detection.layer, .processBackstop)
    XCTAssertFalse(detection.atIdleBoundary, "the backstop is a degraded detection, never an idle boundary")
  }

  func testNoRecipientWhenProcessDead() {
    let obs = SafeBoundaryObservation(
      sessionID: "A", hookSignals: [], activeTurnStartedAt: nil, ptyQuiescentSince: nil,
      processAlive: false, newestObservedEventAt: nil)
    XCTAssertEqual(detector.detect(obs, now: at(0)).layer, .none)
  }

  // MARK: - Interleave: two sessions sharing one workspace + one drop file, filtered by session id.

  func testTwoSessionsOneWorkspaceInterleaveFiltersBySessionID() {
    // One drop file, two sessions: A just Stopped (idle boundary); B has an active turn (hold).
    let shared = [start("A", -2), stop("A", 0), start("B", -1)]
    let obsA = SafeBoundaryObservation(
      sessionID: "A", hookSignals: shared, activeTurnStartedAt: nil, ptyQuiescentSince: nil,
      processAlive: true, newestObservedEventAt: at(0))
    let obsB = SafeBoundaryObservation(
      sessionID: "B", hookSignals: shared, activeTurnStartedAt: at(0.5), ptyQuiescentSince: nil,
      processAlive: true, newestObservedEventAt: at(0.5))

    let detA = detector.detect(obsA, now: at(2))
    XCTAssertTrue(detA.atIdleBoundary, "session A sees only its own Stop → idle boundary")

    let detB = detector.detect(obsB, now: at(2))
    XCTAssertFalse(
      detB.atIdleBoundary, "session B sees only its own active turn → holds; A's Stop is not B's")
  }
}
