@testable import AgentSignalsCore
import CommandOSShell
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// lane-mark12 item 1 (review-mark3 R5-1): retire's look at the pane is bounded by the run's process read deadline, a look that fails or times out spares every recorded orphan,
/// and a retire with no orphan on record takes no look at all: Claude's plain retire, as on main.
final class RetireSparingTests: XCTestCase {
  private let base: Double = 1_000_000
  private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: base + seconds) }
  private func micro(_ seconds: Double) -> UInt64 { UInt64(((base + seconds) * 1_000_000).rounded()) }
  private func identity(_ pid: Int32, at seconds: Double) -> ProcessStartIdentity {
    ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: micro(seconds))
  }

  private var root: ProcessSnapshotEntry { ProcessSnapshotEntry(pid: 700, parent: 1, startMicroseconds: micro(0), name: "claude.exe", processGroup: 700) }

  /// A turn 10..40, its `Stop` born at 40, and a Bash call 29.9..30.2.
  private var turns: AgentTurnWindows {
    AgentTurnWindows(
      [AgentTurnWindows.Window(start: at(10), end: at(40), toolCalls: [AgentTurnWindows.ToolCall(start: at(29.9), end: at(30.2))], isEndBorn: true)], provider: .claude)
  }

  /// The owner's Stop hook's orphan and the agent's job's orphan.
  private var orphans: [TrackedProcessTree.Orphan] {
    [
      TrackedProcessTree.Orphan(process: identity(801, at: 45), origin: identity(800, at: 40.01), originName: "node"),
      TrackedProcessTree.Orphan(process: identity(803, at: 31), origin: identity(802, at: 30), originName: "zsh"),
    ]
  }

  private var look: RetireSparing.Look { RetireSparing.Look(root: root, turns: turns, launchTime: LaunchTimeProcesses(), verdicts: ChildVerdicts()) }

  /// A look that never answers.
  private static func stuck() async -> RetireSparing.Look? {
    try? await Task.sleep(nanoseconds: 60_000_000_000)
    return nil
  }

  /// ⟲ Mutant "a look is taken with nothing to spare": with no orphan on record, retire spares nothing and takes no look, so a stuck read can't hold it.
  func testAPlainRetireTakesNoLook() async {
    let started = Date()
    let spared = await RetireSparing.spared({ [] }, deadline: 30) { await Self.stuck() }
    XCTAssertEqual(spared, [])
    XCTAssertLessThan(Date().timeIntervalSince(started), 1, "the plain retire waited on a look")
  }

  /// ⟲ The look's answer: the hook's orphan is spared, the job's is not (it keeps the work rules, and ends with the tree).
  func testALookThatReadsSparesTheCLIsOwn() async {
    let look = self.look
    let spared = await RetireSparing.spared({ orphans }, deadline: 5) { look }
    XCTAssertEqual(spared.map(\.pid), [801])
  }

  /// ⟲ Mutants "a failed look spares nothing" and "the look has no deadline": a look that can't read (nil) spares every recorded orphan, and so does one stuck past the
  /// deadline, which retire no longer waits out. Nothing is stopped unread.
  func testAFailedOrStuckLookSparesEveryOrphan() async {
    let failed = await RetireSparing.spared({ orphans }, deadline: 5) { nil }
    XCTAssertEqual(failed.map(\.pid), [801, 803])

    let started = Date()
    let stuck = await RetireSparing.spared({ orphans }, deadline: 0.3) { await Self.stuck() }
    XCTAssertEqual(stuck.map(\.pid), [801, 803])
    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "retire waited on a stuck look")
  }

  /// ⟲ lane-mark13 item 7 (review-mark4 F7), mutant "the orphans are read before the look only": the owner's Stop hook makes a second orphan while retire's look runs. The look
  /// classes the orphans read after it, so that one is spared too, and the job's is still not. A look that fails spares every orphan either read found. Before, the orphan made
  /// during the look was never read, and got SIGTERM.
  func testAnOrphanMadeDuringTheLookIsReadAfterIt() async {
    let late = TrackedProcessTree.Orphan(process: identity(805, at: 46), origin: identity(800, at: 40.01), originName: "node")
    let reads = Reads(before: orphans, after: orphans + [late])
    let look = self.look
    let spared = await RetireSparing.spared({ reads.next() }, deadline: 5) {
      reads.lookRan()
      return look
    }
    XCTAssertEqual(spared.map(\.pid), [801, 805], "the orphan made during the look was not spared")

    let failedReads = Reads(before: orphans, after: orphans + [late])
    let failed = await RetireSparing.spared({ failedReads.next() }, deadline: 5) {
      failedReads.lookRan()
      return nil
    }
    XCTAssertEqual(failed.map(\.pid).sorted(), [801, 803, 805], "a failed look left an orphan unspared")
  }

  /// The orphans as two reads find them: `before` until the look ran, `after` from then on.
  private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private let before: [TrackedProcessTree.Orphan]
    private let after: [TrackedProcessTree.Orphan]
    private var hasLookRun = false
    init(before: [TrackedProcessTree.Orphan], after: [TrackedProcessTree.Orphan]) {
      self.before = before
      self.after = after
    }
    func lookRan() { lock.withLock { hasLookRun = true } }
    func next() -> [TrackedProcessTree.Orphan] { lock.withLock { hasLookRun ? after : before } }
  }

  /// The deadline is the run's own process read deadline.
  func testTheDeadlineIsTheRunsProcessReadDeadline() {
    XCTAssertEqual(RetireSparing.lookDeadline, 5)
  }
}
