import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import OrchestrationCore

/// WS-agent-depth (v1) multi-agent list half: `AgentSessionTracker` records launch metadata for THIS
/// APP RUN and folds in a caller-supplied liveness check — it never touches a real PTY/process itself
/// (that stays app-layer, in `AgentLauncher`), so every test here is pure in-memory bookkeeping.
final class AgentSessionTrackerTests: XCTestCase {
  private let project = ProjectContext(name: "command-os", url: URL(fileURLWithPath: "/tmp/command-os"))

  private func makeRecord(id: UUID = UUID(), subscription: Subscription = .claudePersonal) -> AgentSessionRecord {
    AgentSessionRecord(id: id, subscription: subscription, model: "haiku", project: project)
  }

  // MARK: Recording + selection

  func testRecordingFirstSessionSelectsItAutomatically() {
    let tracker = AgentSessionTracker()
    let first = makeRecord()
    tracker.record(first)
    XCTAssertEqual(tracker.currentSelectedID, first.id)
  }

  func testRecordingSecondSessionDoesNotChangeSelection() {
    let tracker = AgentSessionTracker()
    let first = makeRecord()
    let second = makeRecord()
    tracker.record(first)
    tracker.record(second)
    XCTAssertEqual(tracker.currentSelectedID, first.id)
  }

  func testSelectChangesSelectionAmongRecordedSessions() {
    let tracker = AgentSessionTracker()
    let first = makeRecord()
    let second = makeRecord()
    tracker.record(first)
    tracker.record(second)
    tracker.select(second.id)
    XCTAssertEqual(tracker.currentSelectedID, second.id)
  }

  func testSelectIgnoresAnUnknownID() {
    let tracker = AgentSessionTracker()
    let first = makeRecord()
    tracker.record(first)
    tracker.select(UUID())
    XCTAssertEqual(tracker.currentSelectedID, first.id)
  }

  // MARK: Removal

  func testRemoveDropsTheSessionFromTheList() {
    let tracker = AgentSessionTracker()
    let first = makeRecord()
    tracker.record(first)
    XCTAssertTrue(tracker.remove(first.id))
    XCTAssertEqual(tracker.sessions(isRunning: { _ in true }), [])
  }

  func testRemovingTheSelectedSessionReassignsSelectionToAnotherRemainingSession() {
    let tracker = AgentSessionTracker()
    let first = makeRecord()
    let second = makeRecord()
    tracker.record(first)
    tracker.record(second)
    tracker.remove(first.id)
    XCTAssertEqual(tracker.currentSelectedID, second.id)
  }

  func testRemovingTheOnlySessionClearsSelection() {
    let tracker = AgentSessionTracker()
    let only = makeRecord()
    tracker.record(only)
    tracker.remove(only.id)
    XCTAssertNil(tracker.currentSelectedID)
  }

  func testRemoveReturnsFalseForAnUnknownIDAndLeavesSelectionUnchanged() {
    let tracker = AgentSessionTracker()
    let first = makeRecord()
    tracker.record(first)
    XCTAssertFalse(tracker.remove(UUID()))
    XCTAssertEqual(tracker.currentSelectedID, first.id)
  }

  // MARK: Status via injected liveness

  func testSessionsReflectsInjectedRunningPredicatePerID() {
    let tracker = AgentSessionTracker()
    let running = makeRecord()
    let exited = makeRecord()
    tracker.record(running)
    tracker.record(exited)

    let items = tracker.sessions(isRunning: { $0 == running.id })

    XCTAssertEqual(items.count, 2)
    XCTAssertEqual(items.first(where: { $0.id == running.id })?.status, .running)
    XCTAssertEqual(items.first(where: { $0.id == exited.id })?.status, .exited)
  }
}
