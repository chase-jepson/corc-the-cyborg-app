import AgentSignalsCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-proc R2b: the helpers a CLI started at launch — every process in its tree before the session's first
/// prompt, by pid and start time. Headed QA 2026-10-11: an MCP server that started 23 s after the CLI (behind
/// the folder trust dialog, past the 15 s startup grace) showed as "node, node, node" on the banner for good.
/// What the CLI starts outside the agent's turns is its own (lane-mark6 item 1), and a rotation waits for it to end:
/// the set says which ones live as long as the CLI, so no wait would see them end. Nothing that started after the
/// first prompt is one of them.
final class LaunchTimeProcessesTests: XCTestCase {
  private let start: UInt64 = 1_000_000_000
  private let second: UInt64 = 1_000_000
  /// The session's one turn so far, from 100 s to 200 s after the CLI's start: what launched before it, and what started after it, the agent's turns never started.
  private var turns: AgentTurnWindows {
    AgentTurnWindows([AgentTurnWindows.Window(start: Date(timeIntervalSince1970: 1_100), end: Date(timeIntervalSince1970: 1_200))])
  }

  private func entry(
    _ pid: Int32, parent: Int32, after seconds: UInt64, _ name: String, group: Int32
  ) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(
      pid: pid, parent: parent, startMicroseconds: start + seconds * second, name: name, processGroup: group)
  }

  /// The CLI and the MCP server of the headed pass, in shape: `npm exec` 23 s after the CLI, the server under
  /// it, and the server's watchdog in a group of its own.
  private var atLaunch: [ProcessSnapshotEntry] {
    [
      entry(100, parent: 1, after: 0, "claude.exe", group: 100),
      entry(101, parent: 100, after: 23, "node", group: 100),
      entry(102, parent: 101, after: 23, "node", group: 100),
      entry(103, parent: 102, after: 23, "node", group: 103),
    ]
  }

  /// What a rotation waits for: the CLI's own helpers that run, without those in `launchTime`.
  private func waited(_ snapshot: [ProcessSnapshotEntry], _ launchTime: LaunchTimeProcesses) -> [Int32] {
    ProtectedOperationScan.helpersInFlight(in: snapshot, root: 100, turns: turns, launchTime: launchTime).compactMap(\.pid)
  }

  private func found(_ snapshot: [ProcessSnapshotEntry]) -> [Int32] {
    ProtectedOperationScan.backgroundProcesses(in: snapshot, root: 100, turns: turns).compactMap(\.pid)
  }

  // MARK: The CLI's own

  /// ⟲ A server that started past the startup grace, read before the first prompt: the CLI's own, with what
  /// it started then, and no rotation waits for it. Without the set a rotation would wait for it. It holds
  /// nothing either way: it was born before the agent's first turn.
  func testTheTreeBeforeTheFirstPromptIsTheCLIsOwn() {
    let launchTime = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: false)

    XCTAssertEqual(waited(atLaunch, launchTime), [])
    XCTAssertEqual(launchTime.count, 3)
    XCTAssertEqual(waited(atLaunch, LaunchTimeProcesses()), [101], "past the grace, it is waited for without it")
    XCTAssertEqual(found(atLaunch), [])
  }

  /// ⟲ lane-mark4 item 3, mutant "a server from launch is the CLI's with all it starts": each process from launch is the CLI's own, that one process only, as before headed-89 U6.
  /// What it starts after the first prompt, like a build or a browser for one of its tools, is the agent's work: it holds, and its banner names it. So does a git it runs, listed once.
  /// A server the CLI started between turns is no longer from launch: the CLI's own with all it starts, waited for, a gap listed for later. One a turn started is work (`midTurn`).
  func testWhatAServerFromLaunchStartsLaterHolds() {
    let launchTime = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: false)
    let later = atLaunch + [
      entry(110, parent: 102, after: 600, "chrome", group: 100),  // the MCP tool's browser
      entry(111, parent: 110, after: 601, "chrome", group: 100),
      entry(112, parent: 102, after: 602, "git", group: 100),
      entry(113, parent: 100, after: 610, "node", group: 100),  // a lazy server, after the first prompt
      entry(114, parent: 113, after: 611, "esbuild", group: 100),
    ]

    let held = ProtectedOperationScan.backgroundProcesses(in: later, root: 100, turns: turns, launchTime: launchTime).compactMap(\.pid)
    XCTAssertEqual(held, [110, 111, 112])
    XCTAssertEqual(ProtectedOperationScan.ownGit(in: later, root: 100, turns: turns, launchTime: launchTime), [], "git listed twice")
    XCTAssertEqual(waited(later, launchTime), [113])
    XCTAssertEqual(found(later), [], "without the set, what launched before the first turn is the CLI's own")
    let midTurn = atLaunch + [entry(115, parent: 100, after: 150, "node", group: 100), entry(116, parent: 115, after: 151, "esbuild", group: 100)]
    XCTAssertEqual(found(midTurn), [115, 116], "a lazy server a turn started")
    XCTAssertEqual(waited(midTurn, launchTime), [])
  }

  // MARK: Narrow

  /// ⟲ A process the CLI started after the first prompt, between turns, is waited for: the first activity
  /// closes the set, and a later read that shows none (a drain that lags) opens it no more. It never holds.
  func testAProcessStartedAfterTheFirstPromptIsWaitedFor() {
    let launchTime = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: false)
    let later = atLaunch + [entry(110, parent: 100, after: 600, "node", group: 100)]

    let closed = launchTime.noting(later, root: 100, hasTurnActivity: true)
    XCTAssertEqual(waited(later, closed), [110])
    XCTAssertEqual(waited(later, closed.noting(later, root: 100, hasTurnActivity: false)), [110], "a closed set took more")
    XCTAssertEqual(waited(later, closed.noting(later, root: 100, hasTurnActivity: nil)), [110])
    XCTAssertEqual(found(later), [])
  }

  /// ⟲ A set that never saw the tree before the first prompt leaves nothing out of the wait.
  func testAFirstReadAfterTheFirstPromptLeavesNothingOut() {
    let launchTime = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: true)

    XCTAssertEqual(launchTime.count, 0)
    XCTAssertEqual(waited(atLaunch, launchTime), [101])
  }

  /// ⟲ A read whose signals couldn't say (the spool wasn't read to its end) adds nothing, and closes nothing.
  func testAReadWithNoAnswerAddsNothing() {
    let unknown = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: nil)
    XCTAssertEqual(waited(atLaunch, unknown), [101])

    XCTAssertEqual(waited(atLaunch, unknown.noting(atLaunch, root: 100, hasTurnActivity: false)), [])
  }

  /// ⟲ lane-mark8 item 2 step 3 (review-mark round 2 R2), mutant "only the CLI's own group": a member of the launch-time set lives as long as the CLI whatever its process group. A
  /// shell that ran before the first prompt in a group of its own (the owner's `!` command, a hook's daemon, a slow `SessionStart` hook) is no longer waited for: nothing before the
  /// agent's first prompt is the agent's, and no wait would see a server end. What it was running then is left out with it; what it starts later is walked as the agent's work, as
  /// under any server from launch. Without the set it is the CLI's own from before the first turn: waited for a minute at most, never held.
  func testAShellBeforeTheFirstPromptLivesAsLongAsTheCLI() {
    let withShell = atLaunch + [
      entry(120, parent: 100, after: 30, "zsh", group: 120), entry(121, parent: 120, after: 30, "node", group: 120),
    ]
    let launchTime = LaunchTimeProcesses().noting(withShell, root: 100, hasTurnActivity: false)
    let later = withShell + [entry(122, parent: 121, after: 150, "npm", group: 120)]

    XCTAssertEqual(found(withShell), [])
    XCTAssertEqual(waited(withShell, launchTime), [])
    XCTAssertEqual(waited(withShell, LaunchTimeProcesses()), [101, 120], "with no set")
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: later, root: 100, turns: turns, launchTime: launchTime).compactMap(\.pid), [122])
  }

  /// ⟲ lane-mark8 item 2 step 3, mutant "only the CLI's own group": the group is no evidence (Claude 2.1.318 starts every hook as a session of its own). A member of the set whose
  /// top child's group can't be read, has left for a group of its own since launch, or shares the CLI's group, lives as long as the CLI: never waited for, and it never holds.
  func testAMemberLivesAsLongAsTheCLIWhateverItsGroup() {
    let launchTime = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: false)
    XCTAssertEqual(found(atLaunch), [])

    func server(group: Int32?) -> [ProcessSnapshotEntry] {
      [
        atLaunch[0],
        ProcessSnapshotEntry(pid: 101, parent: 100, startMicroseconds: start + 23 * second, name: "node", processGroup: group),
        ProcessSnapshotEntry(pid: 102, parent: 101, startMicroseconds: start + 23 * second, name: "node", processGroup: group),
      ]
    }
    for group: Int32? in [nil, 101, 100] {
      XCTAssertEqual(found(server(group: group)), [], "\(String(describing: group))")
      XCTAssertEqual(waited(server(group: group), launchTime), [], "\(String(describing: group))")
    }
  }

  /// ⟲ No rotation waits for what a launch-time server starts later: the wait looks at the server, which lives as long as the CLI. With no set, the server and what it starts are
  /// the CLI's own (born before the first turn), so nothing holds; with the set, what it starts holds (`testWhatAServerFromLaunchStartsLaterHolds`).
  func testWhatALaunchTimeServerStartsLaterIsTheCLIsOwn() {
    let launchTime = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: false)
    let later = atLaunch + [entry(130, parent: 102, after: 900, "Google Chrome", group: 100)]

    XCTAssertEqual(found(later), [])
    XCTAssertEqual(waited(later, launchTime.noting(later, root: 100, hasTurnActivity: true)), [])
  }

  /// ⟲ By pid AND start time: a server that restarts under the same pid, or another process that got it, is waited for.
  func testAReusedPidIsAnotherProcess() {
    let launchTime = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: false)
    let reused = [atLaunch[0], entry(101, parent: 100, after: 700, "node", group: 100)]

    XCTAssertEqual(waited(reused, launchTime), [101])
  }

  /// ⟲ A new CLI process in the pane starts over: the old one's helpers are not its own, and a late read of
  /// the old process never takes the pane's set back.
  func testANewCLIProcessStartsOver() {
    let old = LaunchTimeProcesses().noting(atLaunch, root: 100, hasTurnActivity: false)
    let relaunched = [
      ProcessSnapshotEntry(pid: 100, parent: 1, startMicroseconds: start + 3_600 * second, name: "claude.exe", processGroup: 100),
      atLaunch[1],
    ]
    XCTAssertEqual(waited(relaunched, old), [101], "the old CLI's set left a process under the new one out of the wait")

    let fresh = old.noting(relaunched, root: 100, hasTurnActivity: true)
    XCTAssertEqual(waited(relaunched, fresh), [101])
    XCTAssertEqual(fresh.noting(atLaunch, root: 100, hasTurnActivity: false), fresh, "an older CLI's late read took the set back")
  }

  // MARK: When to ask

  /// The signals are drained only when a note could change the set.
  func testANoteIsWantedOnlyWhenItCouldChangeTheSet() {
    let empty = LaunchTimeProcesses()
    XCTAssertTrue(empty.wantsNote(of: atLaunch, root: 100))
    XCTAssertFalse(empty.wantsNote(of: atLaunch, root: 999), "the root isn't in the read")
    let known = empty.noting(atLaunch, root: 100, hasTurnActivity: false)
    XCTAssertFalse(known.wantsNote(of: atLaunch, root: 100), "nothing new")
    let later = atLaunch + [entry(110, parent: 100, after: 600, "node", group: 100)]
    XCTAssertTrue(known.wantsNote(of: later, root: 100))
    XCTAssertFalse(known.noting(later, root: 100, hasTurnActivity: true).wantsNote(of: later, root: 100), "closed")
  }

  // MARK: The panes' store

  func testTheStoreKeepsOneSetPerPane() {
    let store = PaneLaunchProcesses()
    let pane = UUID()
    let other = UUID()
    store.note(atLaunch, root: 100, hasTurnActivity: false, pane: pane)

    XCTAssertEqual(waited(atLaunch, store.value(of: pane)), [])
    XCTAssertEqual(waited(atLaunch, store.value(of: other)), [101])
    store.keep(only: [other])
    XCTAssertEqual(store.value(of: pane), LaunchTimeProcesses())
  }
}
