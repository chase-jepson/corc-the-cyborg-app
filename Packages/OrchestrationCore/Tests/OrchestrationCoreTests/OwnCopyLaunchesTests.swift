import Foundation
import XCTest

@testable import OrchestrationCore

/// Review L1: an Own-copy launch records its copy (saved session), makes it, locks it, and only then
/// starts the pane. Until the pane is live the copy is owned, clean, and (briefly) unlocked — so its
/// agent must count as running from the first step, or the Worktrees sheet could offer to remove it.
final class OwnCopyLaunchesTests: XCTestCase {
  private struct Failed: Error {}

  func testAnAgentCountsAsRunningForTheWholeLaunchSuccessOrFailure() async {
    let launches = OwnCopyLaunches()
    let id = UUID()
    let during = await launches.during(id) { launches.runningAgentIDs(live: { [] }) }
    XCTAssertEqual(during, [id])
    XCTAssertEqual(launches.runningAgentIDs(live: { [] }), [], "a finished launch is up to the live panes")

    do {
      try await launches.during(id) {
        XCTAssertEqual(launches.runningAgentIDs(live: { [] }), [id])
        throw Failed()
      }
      XCTFail("the launch's error was swallowed")
    } catch {}
    XCTAssertEqual(launches.runningAgentIDs(live: { [] }), [], "a failed launch is undone; nothing is running")
  }

  func testLiveAgentsAndConcurrentLaunchesAllCount() async {
    let launches = OwnCopyLaunches()
    let (first, second, live) = (UUID(), UUID(), UUID())
    let seen = await launches.during(first) {
      await launches.during(second) { launches.runningAgentIDs(live: { [live] }) }
    }
    XCTAssertEqual(seen, [first, second, live])
  }

  /// ⟲ The read order: launches in progress FIRST, then the live panes. An agent whose launch ends
  /// between the two reads — its pane not yet live when read, its launch over right after — is seen
  /// in one or the other, never in neither.
  func testAnAgentMovingFromLaunchingToLiveIsNeverMissed() {
    let launches = OwnCopyLaunches()
    let id = UUID()
    launches.begin(id)
    let seen = launches.runningAgentIDs(live: {
      let notYetLive: Set<UUID> = []
      launches.end(id)
      return notYetLive
    })
    XCTAssertEqual(seen, [id])
  }

  /// ⟲ lane-nits N4, review-nits L3: Relaunch refuses an agent whose Own-copy launch is still in
  /// progress, as it refuses a live pane — a second process would run in the same copy. The launcher
  /// takes this answer from `isRunning` as is.
  func testRelaunchCountsAnOwnCopyLaunchInProgressAsRunning() async {
    let launches = OwnCopyLaunches()
    let (id, live) = (UUID(), UUID())

    let duringLaunch = await launches.during(id) { launches.isRunning(id, live: { [] }) }

    XCTAssertTrue(duringLaunch)
    XCTAssertFalse(launches.isRunning(id, live: { [] }), "a finished launch is up to the live panes")
    XCTAssertTrue(launches.isRunning(live, live: { [live] }))
  }
}
