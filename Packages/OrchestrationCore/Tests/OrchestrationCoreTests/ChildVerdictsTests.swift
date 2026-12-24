import AgentSignalsCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark8 item 3 (review-mark round 2 R1): what each direct child of the CLI is never changes as its turns age. Each child is placed once, at the first look that sees it half a
/// minute past its birth, while the windows of its birth are kept, and that placement lasts as long as the process.
final class ChildVerdictsTests: XCTestCase {
  private let start: UInt64 = 1_000_000_000

  private func entry(_ pid: Int32, parent: Int32, at seconds: Double, _ name: String, group: Int32) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: start + UInt64(seconds * 1_000_000), name: name, processGroup: group)
  }

  private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_000 + seconds) }

  private func window(_ from: Double, _ to: Double?) -> AgentTurnWindows.Window {
    AgentTurnWindows.Window(start: at(from), end: to.map(at))
  }

  /// `count` turns of 60 s, one every 100 s from 100 s on, as a Claude pane records them.
  private func turns(_ count: Int) -> AgentTurnWindows {
    AgentTurnWindows((0..<count).map { window(100 + Double($0) * 100, 160 + Double($0) * 100) }, provider: .claude)
  }

  private var root: ProcessSnapshotEntry { entry(100, parent: 1, at: 0, "claude.exe", group: 100) }

  /// ⟲ review-mark round 2 Q1: a dev server the agent started mid-turn in turn 1, still running after 51 more turns. Still the agent's work: held, and never waited for. With no
  /// verdict its turn is gone from the windows, and a birth Corc has no record of is the agent's work (item 2 step 8); with the verdict its first settled look made, its own turn.
  func testQ1AJobFromMoreThan50TurnsAgoStaysWork() {
    let snapshot = [root, entry(101, parent: 100, at: 120, "zsh", group: 101), entry(102, parent: 101, at: 121, "node", group: 101)]
    let settled = ChildVerdicts().noting(snapshot, root: 100, turns: turns(1), at: at(150))

    for verdicts in [ChildVerdicts(), settled] {
      XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: turns(52), verdicts: verdicts).compactMap(\.pid), [101, 102])
      XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns(52), verdicts: verdicts).compactMap(\.pid), [])
    }
    XCTAssertEqual(settled.count, 1, "one direct child")
  }

  /// ⟲ Mutant "the scan reads no verdict": the owner's long hook, born at turn 3's end, still runs 52 turns later. Its first settled look placed it as a hook: it stays one, waited for
  /// and never held, so no begin list at the mark ever has it. Placed again with the windows of turn 55, its birth has no record any more, and it would read as the agent's work.
  func testAHookFromMoreThan50TurnsAgoStaysAHook() {
    let snapshot = [root, entry(103, parent: 100, at: 360.02, "node", group: 103)]
    let settled = ChildVerdicts().noting(snapshot, root: 100, turns: turns(3), at: at(400))
    let later = turns(55)

    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: later, verdicts: settled).map(\.cliOwn), [.hook])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: later, verdicts: settled), [])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: later).compactMap(\.pid), [103], "what the verdict prevents")
  }

  /// ⟲ Mutant "a verdict at the very first look": on a loaded Mac Corc's `Stop` helper writes its line 3 s after the batch it was born in. A look 2 s after the owner's Stop hook was
  /// born still sees the turn open, so the hook reads as the agent's work for now, and nothing is fixed. Once the `Stop` is read, it is a hook; the look half a minute after its birth
  /// fixes that.
  func testAVerdictWaitsForItsRecords() {
    let snapshot = [root, entry(104, parent: 100, at: 159.98, "node", group: 104)]
    let open = AgentTurnWindows([window(100, nil)], provider: .claude)
    let early = ChildVerdicts().noting(snapshot, root: 100, turns: open, at: at(162))
    XCTAssertEqual(early.count, 0, "fixed before its records were in")
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: open, verdicts: early).compactMap(\.pid), [104], "for now")

    let closed = AgentTurnWindows([window(100, 160)], provider: .claude)
    let settled = early.noting(snapshot, root: 100, turns: closed, at: at(190))
    XCTAssertEqual(settled.count, 1)
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: open, verdicts: settled).map(\.cliOwn), [.hook], "fixed as a hook")
  }

  /// ⟲ A verdict lasts as long as its process: gone from the tree, it goes; the same pid with a new start time is another process, placed afresh; a new CLI process starts over.
  func testAVerdictLastsAsLongAsItsProcess() {
    let job = entry(105, parent: 100, at: 120, "zsh", group: 105)
    let settled = ChildVerdicts().noting([root, job], root: 100, turns: turns(1), at: at(200))
    XCTAssertEqual(settled.count, 1)
    XCTAssertEqual(settled.noting([root], root: 100, turns: turns(1), at: at(201)).count, 0, "gone")

    let reused = entry(105, parent: 100, at: 170, "node", group: 105)
    let again = settled.noting([root, reused], root: 100, turns: turns(1), at: at(201))
    XCTAssertEqual(again.count, 1)
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: [root, reused], root: 100, turns: turns(1), verdicts: again).map(\.cliOwn), [.betweenTurns])

    let newRoot = entry(100, parent: 1, at: 50, "claude.exe", group: 100)
    XCTAssertEqual(settled.noting([newRoot], root: 100, turns: turns(1), at: at(201)).count, 0, "a new CLI process")
    XCTAssertNil(settled.verdict(of: job, under: newRoot))
  }

  /// The windows keep more turns than half a minute can hold: a settled look always finds a child's own turn (a turn takes a model call).
  func testTheWindowsOutlastTheSettle() {
    XCTAssertEqual(ChildVerdicts.settleAfter, 30)
    XCTAssertGreaterThanOrEqual(AgentTurnWindows.limit, 50)
  }
}
