import AgentStateCore
import Foundation
@testable import OrchestrationCore
import XCTest

/// review-i1c N-A (corc4's ruling): the Own-copy lock follows the agent. An exited pane's lock moves to
/// a live pane of the same agent in the same copy; otherwise it is released.
final class OwnCopyLockOnExitTests: XCTestCase {
  private let agent = AgentID()
  private let predecessor = UUID()
  private let successor = UUID()
  private let copy = "/private/tmp/commandos-i1c-copies/fix"

  /// ⟲ The predecessor exits while its successor runs in the copy: the lock moves to the successor.
  func testAnExitWithALiveSuccessorInTheCopyHandsTheLockToIt() {
    let live = [
      OwnCopyLockOnExit.LivePane(paneID: UUID(), agent: AgentID(), copyPath: copy),
      OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy + "/"),
    ]

    let action = OwnCopyLockOnExit.decide(exitedPane: predecessor, agent: agent, copyPath: copy, live: live)

    XCTAssertEqual(action, .handOver(to: successor))
  }

  /// ⟲ Another agent in the copy, the same agent elsewhere, the exited pane itself, or an unknown agent:
  /// the lock is released.
  func testAnExitWithNoLiveGenerationOfItsAgentInTheCopyReleasesTheLock() {
    let others = [
      OwnCopyLockOnExit.LivePane(paneID: UUID(), agent: AgentID(), copyPath: copy),
      OwnCopyLockOnExit.LivePane(paneID: UUID(), agent: agent, copyPath: "/private/tmp/commandos-i1c-copies/other"),
      OwnCopyLockOnExit.LivePane(paneID: UUID(), agent: agent, copyPath: nil),
      OwnCopyLockOnExit.LivePane(paneID: predecessor, agent: agent, copyPath: copy),
    ]

    XCTAssertEqual(OwnCopyLockOnExit.decide(exitedPane: predecessor, agent: agent, copyPath: copy, live: others), .release)
    XCTAssertEqual(
      OwnCopyLockOnExit.decide(
        exitedPane: predecessor, agent: nil, copyPath: copy,
        live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)]),
      .release)
  }

  // MARK: Carried out (I1c residual LOW)

  /// The copy's lock as the steps see it: the live panes, and each step taken in order.
  private final class CopyLock: @unchecked Sendable {
    private let lock = NSLock()
    private var livePanes: [OwnCopyLockOnExit.LivePane]
    private var taken: [String] = []
    private var logged: [String] = []
    /// What a hand-over answers; it may change the live panes first (a heir that exits meanwhile).
    var handOver: (UUID, UUID) throws -> OwnCopyLockOnExit.HandOverOutcome = { _, _ in .moved }
    /// What a release answers; it throws when git does.
    var release: (UUID) throws -> Void = { _ in }

    init(live: [OwnCopyLockOnExit.LivePane]) { livePanes = live }

    func exit(_ pane: UUID) { lock.withLock { livePanes.removeAll { $0.paneID == pane } } }
    var steps: [String] { lock.withLock { taken } }
    var logs: [String] { lock.withLock { logged } }

    var asSteps: OwnCopyLockOnExit.Steps {
      OwnCopyLockOnExit.Steps(
        livePanes: { self.lock.withLock { self.livePanes } },
        release: { pane in
          self.lock.withLock { self.taken.append("release \(pane)") }
          try self.release(pane)
        },
        handOver: { from, to in
          self.lock.withLock { self.taken.append("hand over \(from) to \(to)") }
          return try self.handOver(from, to)
        },
        log: { line in self.lock.withLock { self.logged.append(line) } })
    }
  }

  private struct GitFailed: LocalizedError {
    var errorDescription: String? { "git failed" }
  }

  /// ⟲ The successor exits while the lock moves to it, and its own exit found the lock still the
  /// predecessor's: once the hand-over is done its exit's rule runs too, so the lock is not left naming
  /// a dead pane.
  func testAHeirThatExitsWhileTheLockMovesGetsItsOwnExitsRule() async {
    let copyLock = CopyLock(live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)])
    copyLock.handOver = { _, to in
      copyLock.exit(to)
      return .moved
    }

    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: copyLock.asSteps)

    XCTAssertEqual(copyLock.steps, ["hand over \(predecessor) to \(successor)", "release \(successor)"])
    XCTAssertEqual(copyLock.logs, [])
  }

  /// ⟲ The same, with a third live pane of the agent in the copy: the lock goes on to it.
  func testAHeirThatExitsWhileTheLockMovesHandsItOnToTheNextLivePane() async {
    let next = UUID()
    let copyLock = CopyLock(live: [
      OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy),
      OwnCopyLockOnExit.LivePane(paneID: next, agent: agent, copyPath: copy),
    ])
    copyLock.handOver = { _, to in
      if to == self.successor { copyLock.exit(to) }
      return .moved
    }

    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: copyLock.asSteps)

    XCTAssertEqual(copyLock.steps, ["hand over \(predecessor) to \(successor)", "hand over \(successor) to \(next)"])
  }

  /// A successor still live once the lock moved keeps it: nothing else runs. With none, the lock goes.
  func testALiveHeirKeepsTheLockAndNoHeirReleasesIt() async {
    let kept = CopyLock(live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)])
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: kept.asSteps)
    XCTAssertEqual(kept.steps, ["hand over \(predecessor) to \(successor)"])

    let released = CopyLock(live: [])
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: released.asSteps)
    XCTAssertEqual(released.steps, ["release \(predecessor)"])
  }

  /// ⟲ A hand-over that did not move the lock says where it stayed in the log, as a step that threw
  /// always did — and releases the exited pane's lock instead (see the next test).
  func testAHandOverThatDidNotMoveTheLockIsLogged() async {
    let stayed = CopyLock(live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)])
    stayed.handOver = { _, _ in .notMoved("still locked for the old session") }
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: stayed.asSteps)
    XCTAssertTrue(stayed.logs.first?.contains("still locked for the old session") ?? false, "\(stayed.logs)")

    let failed = CopyLock(live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)])
    failed.handOver = { _, _ in throw GitFailed() }
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: failed.asSteps)
    XCTAssertTrue(failed.logs.first?.contains("git failed") ?? false, "\(failed.logs)")
  }

  /// ⟲ (I1c residual) A failed hand-over is tried once more: that also locks the copy for a live heir,
  /// which a release would leave unlocked. One failure then a move: two hand-overs, no release.
  func testAHandOverThatFailsOnceIsRetriedAndNeverReleases() async {
    let live = [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)]
    for failure in [{ throw GitFailed() }, { .notMoved("lockedForPrevious") }] as [() throws -> OwnCopyLockOnExit.HandOverOutcome] {
      let copyLock = CopyLock(live: live)
      var tries = 0
      copyLock.handOver = { _, _ in
        tries += 1
        return tries == 1 ? try failure() : .moved
      }
      await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: copyLock.asSteps)
      let hand = "hand over \(predecessor) to \(successor)"
      XCTAssertEqual(copyLock.steps, [hand, hand])
      XCTAssertEqual(copyLock.logs.count, 1, "\(copyLock.logs)")
    }
  }

  /// ⟲ The heir exits after the first try failed: the second decision is a release of the exited pane.
  func testAHeirThatExitsAfterAFailedHandOverGetsTheRelease() async {
    let copyLock = CopyLock(live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)])
    copyLock.handOver = { _, to in
      copyLock.exit(to)
      throw GitFailed()
    }
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: copyLock.asSteps)
    XCTAssertEqual(copyLock.steps, ["hand over \(predecessor) to \(successor)", "release \(predecessor)"])
  }

  /// ⟲ Two failed hand-overs: the exited pane's lock is released (it removes only a lock that names it),
  /// and the log says so.
  func testTwoFailedHandOversFallBackToReleasingTheDeadPanesLock() async {
    let live = [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)]
    let hand = "hand over \(predecessor) to \(successor)"

    let threw = CopyLock(live: live)
    threw.handOver = { _, _ in throw GitFailed() }
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: threw.asSteps)
    XCTAssertEqual(threw.steps, [hand, hand, "release \(predecessor)"])
    XCTAssertEqual(threw.logs.count, 3, "\(threw.logs)")
    XCTAssertTrue(threw.logs.last?.contains("tries") ?? false, "\(threw.logs)")

    let stayed = CopyLock(live: live)
    stayed.handOver = { _, _ in .notMoved("lockedForPrevious") }
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: stayed.asSteps)
    XCTAssertEqual(stayed.steps, [hand, hand, "release \(predecessor)"])
  }

  /// ⟲ lane-mark16 item 6 (review-mark6 MJ, MJ2), mutants "a held close may release the lock" and "…after two failed hand-overs": with `mayRelease` false (the App's close of a
  /// replaced pane, whose CLI may still run for a `git` in the copy), the lock only moves to a live heir and is never released: not with no heir, and not after two failed
  /// hand-overs.
  func testAHeldCloseNeverReleasesTheLock() async {
    let alone = CopyLock(live: [])
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: alone.asSteps, mayRelease: false)
    XCTAssertEqual(alone.steps, [], "MJ: a held close released the copy's lock with no heir")

    let failing = CopyLock(live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)])
    failing.handOver = { _, _ in throw GitFailed() }
    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: failing.asSteps, mayRelease: false)
    let hand = "hand over \(predecessor) to \(successor)"
    XCTAssertEqual(failing.steps, [hand, hand], "MJ2: a held close released the copy's lock after two failed hand-overs")
  }

  /// ⟲ Git fails every time, the release too: all of it is logged, and the steps end.
  func testTwoGitFailuresInARowAreBothLoggedAndEnd() async {
    let copyLock = CopyLock(live: [OwnCopyLockOnExit.LivePane(paneID: successor, agent: agent, copyPath: copy)])
    copyLock.handOver = { _, _ in throw GitFailed() }
    copyLock.release = { _ in throw GitFailed() }

    await OwnCopyLockOnExit.carryOut(exitedPane: predecessor, agent: agent, copyPath: copy, steps: copyLock.asSteps)

    let hand = "hand over \(predecessor) to \(successor)"
    XCTAssertEqual(copyLock.steps, [hand, hand, "release \(predecessor)"])
    XCTAssertEqual(copyLock.logs.count, 4, "\(copyLock.logs)")
    XCTAssertTrue(copyLock.logs.last?.contains("release") ?? false, "\(copyLock.logs)")
  }
}
