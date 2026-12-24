import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// review-f3 round 3 (F3 polish, rotation safety), the signals' side; each revert-checked.
final class RotationRound3Tests: XCTestCase {
  private let agent = AgentRef(agentID: AgentID(), generation: .first)
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  // MARK: N2 — a full window needs the percent to agree

  private func observation(percent: Int) -> RotationObservation {
    let reading = ContextReading(
      provider: .claude, generation: 1, label: .exact, usedPercent: percent, usedTokens: 200_000,
      windowTokens: 200_000, observedAt: t0.addingTimeInterval(1), source: .claudeStatusLine, reason: "")
    let pane = RotationPaneReading(
      agent: agent, provider: .claude, state: .atPrompt(since: t0), holds: [], reading: reading, lastCleanTurnEndAt: t0,
      isTurnOpen: false, dependents: .none)
    return RotationObservationMaker.observation(
      pane, work: .none, protectedOperations: [], owner: nil, settings: RotationTrigger(), isOptedOut: false)
  }

  /// ⟲ An exact status line with tokens equal to the window and 5% makes no full-context observation; one
  /// at the input machine's own floor does. Both packages' floors are the same number.
  func testAForgedFullStatusLineMakesNoFullContext() {
    XCTAssertFalse(observation(percent: 5).isContextFull, "a forged 5% starts a built-handoff rotation")
    XCTAssertFalse(observation(percent: ContextReading.fullPercentFloor - 1).isContextFull)
    XCTAssertTrue(observation(percent: ContextReading.fullPercentFloor).isContextFull)
    XCTAssertEqual(RotationReading.fullFractionFloor, Double(ContextReading.fullPercentFloor) / 100)
  }

  // MARK: N3 — a process holds once two scans 2 s apart saw it

  private let statusLine = ProtectedOperation(kind: .process, name: "node", pid: 900)

  /// ⟲ A status-line run shows under the CLI as `node` for a moment: one scan, or two scans less than 2 s
  /// apart, hold nothing; a process seen 2 s apart does.
  func testAProcessHoldsOnlyOnceTwoScansTwoSecondsApartSawIt() {
    let first = ProtectedOperationSightings().noting([statusLine], atUptime: 100)
    XCTAssertEqual(first.holding, [], "held at its first sighting")
    let second = first.sightings.noting([statusLine], atUptime: 101.5)
    XCTAssertEqual(second.holding, [])

    let third = second.sightings.noting([statusLine], atUptime: 100 + ProtectedOperation.heldAfter)

    XCTAssertEqual(third.holding, [statusLine])
  }

  /// ⟲ A process missing from a scan starts over: two short runs with the same pid never add up.
  func testAProcessMissingFromAScanStartsOver() {
    var sightings = ProtectedOperationSightings().noting([statusLine], atUptime: 100).sightings
    sightings = sightings.noting([], atUptime: 101).sightings

    let back = sightings.noting([statusLine], atUptime: 102)

    XCTAssertEqual(back.holding, [])
    XCTAssertEqual(back.sightings.noting([statusLine], atUptime: 104).holding, [statusLine])
  }

  /// ⟲ The git index lock is no child: it holds at once.
  func testTheGitIndexLockHoldsAtOnce() {
    let lock = ProtectedOperation(kind: .gitIndexLock, name: "/private/tmp/repo/.git/index.lock")

    XCTAssertEqual(ProtectedOperationSightings().noting([lock, statusLine], atUptime: 100).holding, [lock])
  }
}
