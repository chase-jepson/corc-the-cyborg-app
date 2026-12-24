import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Step 6 U2 (corc1's addendum on FYI 1): every board change asks for a refresh, at most one per turn, so a post and
/// its banner's publish in one turn are swept exactly once, after both. The board is the real one; a turn is the work
/// done before the queued refreshes run.
@MainActor
final class RefreshGateTests: XCTestCase {
  func testTheFirstChangeQueuesAndTheRestRideOnIt() {
    var gate = CorcRefreshGate()
    XCTAssertTrue(gate.changed())
    XCTAssertFalse(gate.changed())
    gate.running()
    XCTAssertTrue(gate.changed(), "the next turn's change queues again")
  }

  /// ⟲ One turn: another source clears on the pane, the pending notice is posted, then its banner is published
  /// (`RotationService+Agents`' order: post, then `refreshDisplay`). Exactly ONE sweep runs, after both, and it keeps
  /// the notice: its slot holds the ask.
  func testAPostAndItsPublishInOneTurnAreSweptOnceAfterBoth() throws {
    let board = PaneAutomationBoard()
    board.publish(Ask.messageLoop(), pane: Ask.api)
    var gate = CorcRefreshGate()
    var queued: [() -> Void] = []
    var map = CorcNoticeMap()
    var sweeps: [[String]] = []
    let refresh = {
      gate.running()
      let sources = Ask.sources([AskPane(id: Ask.api, label: "api", entries: board.entries(for: Ask.api, at: Ask.t0))])
      let sweep = map.sweep(liveAsks: Set(CorcAskFeed.asks(from: sources).map(\.id)))
      map = sweep.map
      sweeps.append(sweep.remove)
    }
    _ = board.addChangeObserver { _ in
      if gate.changed() { queued.append(refresh) }
    }
    // The turn.
    board.clear(.messages, pane: Ask.api)
    map = map.posting(id: "rotation-a", .rotationPending(pane: Ask.api, banner: Ask.rotation(Ask.pending(.context))))
    board.publish(try XCTUnwrap(Ask.rotation(Ask.pending(.context))), pane: Ask.api)
    XCTAssertEqual(sweeps, [], "no sweep inside the turn")
    // The next turn.
    for work in queued { work() }
    XCTAssertEqual(sweeps, [[]], "exactly one sweep, and it removes nothing")
    XCTAssertNotNil(map.posts["rotation-a"], "the pending notice stays: its slot holds the ask")
  }
}
