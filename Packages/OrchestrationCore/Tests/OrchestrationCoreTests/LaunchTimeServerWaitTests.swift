import AgentSignalsCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark8 item 4 (review-mark round 2 R2, its probe Q2): a server the CLI started at launch lives as long as the CLI, whatever its process group. Waited for, it would cost every
/// rotation its 5 minutes, then hold for good.
final class LaunchTimeServerWaitTests: XCTestCase {
  private let start: UInt64 = 1_000_000_000

  private func entry(_ pid: Int32, parent: Int32, at seconds: Double, _ name: String, group: Int32) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: start + UInt64(seconds * 1_000_000), name: name, processGroup: group)
  }

  private func window(_ from: Double, _ to: Double?) -> AgentTurnWindows.Window {
    AgentTurnWindows.Window(start: Date(timeIntervalSince1970: 1_000 + from), end: to.map { Date(timeIntervalSince1970: 1_000 + $0) })
  }

  /// ⟲ review-mark round 2 Q2, mutant "only the CLI's own group": Codex's shape. An MCP server Codex started at launch, 20 s after `codex` (past the 15 s grace), leads a group of its
  /// own, and is in the launch-time set. No rotation waits for it, and it never holds.
  func testQ2ACodexMCPServerFromLaunchInItsOwnGroupIsNotWaitedFor() {
    let root = entry(200, parent: 1, at: 0, "codex", group: 200)
    let server = entry(201, parent: 200, at: 20, "node", group: 201)
    let launch = LaunchTimeProcesses().noting([root, server], root: 200, hasTurnActivity: false)
    let turns = AgentTurnWindows([window(100, 160)], provider: .codex)
    let snapshot = [root, server]

    XCTAssertEqual(launch.count, 1)
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 200, turns: turns, launchTime: launch).compactMap(\.pid), [])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 200, turns: turns, launchTime: launch).compactMap(\.pid), [])
  }

  /// ⟲ Mutant "no turn body": a Claude successor gets its kickoff as its first prompt, at once, so its launch-time set closes empty. An MCP server Claude starts 20 s after launch,
  /// while the kickoff turn runs, is born inside that turn: no rotation waits for it, and it never holds Continue (no Stop phase). It is the agent's work, as on main. One born after
  /// the kickoff turn ended is the CLI's own from between turns: it holds the safe point until it ends or Rotate Anyway passes it (lane-mark9 item 2, lane-mark11 item 3), and it
  /// never holds Continue.
  func testAClaudeSuccessorsLateMCPServerIsNeverWaitedForInItsKickoffTurn() {
    let root = entry(300, parent: 1, at: 0, "claude.exe", group: 300)
    let server = entry(301, parent: 300, at: 20, "node", group: 301)
    let launch = LaunchTimeProcesses().noting([root], root: 300, hasTurnActivity: true)
    let snapshot = [root, server]

    let kickoff = AgentTurnWindows([window(0.5, 40)], provider: .claude)
    XCTAssertEqual(launch.count, 0)
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: snapshot, root: 300, turns: kickoff, launchTime: launch).compactMap(\.pid), [])
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: snapshot, root: 300, turns: kickoff, launchTime: launch).compactMap(\.pid), [])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 300, turns: kickoff, launchTime: launch).compactMap(\.pid), [301])

    let ended = AgentTurnWindows([window(0.5, 10)], provider: .claude)
    let waited = ProtectedOperationScan.helpersInFlight(in: snapshot, root: 300, turns: ended, launchTime: launch)
    XCTAssertEqual(waited.compactMap(\.pid), [301])
    XCTAssertEqual(waited.map(\.cliOwn), [.betweenTurns])
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: snapshot, root: 300, turns: ended, launchTime: launch).compactMap(\.pid), [])
  }
}
