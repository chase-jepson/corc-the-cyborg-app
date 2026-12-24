import XCTest
@testable import SessionAllocation

/// Plan S4 #6 (gate A15, I23): usage moves to one target account run one at a time, in the order
/// asked, each after a fresh eligibility check; the moves a target ran come back as one batch, for one
/// notification.
final class MoveQueueTests: XCTestCase {
  private typealias Queue = MoveQueue<String>
  private let codex = Subscription.codexPersonal
  private let busy = TargetRefusal.fiveHourBusy(percent: 80, needsBelow: 75)
  /// When a move ends, and a reading taken after it.
  private let endedAt = LimitFixtures.t0
  private let fresh = LimitFixtures.t0 + 60

  /// ⟲ Two agents to one target: the first runs, the second waits until the first finishes.
  func testMovesToOneTargetRunOneAtATime() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: codex)
    let (afterA, answerA) = queue.start("a", to: codex, refusal: nil, usageObservedAt: fresh)
    XCTAssertEqual(answerA, .start)
    XCTAssertEqual(afterA.start("b", to: codex, refusal: nil, usageObservedAt: fresh).answer, .waitBehind("a"))
    let done = afterA.finishing("a", to: codex, didMove: true, at: endedAt)
    XCTAssertEqual(done.start("b", to: codex, refusal: nil, usageObservedAt: fresh).answer, .start)
  }

  /// ⟲ review-handoff F3: a move that runs beside the running one (a retried rotation started it) holds the next start
  /// as the running one does, and ends in the same batch: one batch names both.
  func testAMoveRunningAlongsideHoldsTheLineAndSharesTheBatch() {
    let (running, _) = Queue().requesting("a", to: codex).start("a", to: codex, refusal: nil, usageObservedAt: fresh)
    let both = running.joining("b", to: codex).requesting("c", to: codex)
    let afterA = both.finishing("a", to: codex, didMove: true, at: endedAt)
    XCTAssertEqual(afterA.start("c", to: codex, refusal: nil, usageObservedAt: fresh).answer, .waitBehind("b"))
    XCTAssertTrue(afterA.drainingBatches().batches.isEmpty, "b still runs")
    let done = afterA.withdrawing("c").finishing("b", to: codex, didMove: true, at: endedAt)
    XCTAssertEqual(done.drainingBatches().batches.map(\.moved), [["a", "b"]])
  }

  /// ⟲ The second agent cannot jump the line while the first has not started yet.
  func testNoAgentJumpsTheLine() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: codex)
    XCTAssertEqual(queue.start("b", to: codex, refusal: nil, usageObservedAt: fresh).answer, .waitBehind("a"))
  }

  /// ⟲ The fresh check at the start refuses: the agent leaves the line (it waits for its reset) and the
  /// next agent may go.
  func testAFreshRefusalAtTheStartDropsTheAgent() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: codex)
    let (afterA, answerA) = queue.start("a", to: codex, refusal: busy, usageObservedAt: fresh)
    XCTAssertEqual(answerA, .targetRefused(busy))
    XCTAssertNil(afterA.running[codex])
    XCTAssertEqual(afterA.start("a", to: codex, refusal: nil, usageObservedAt: fresh).answer, .notQueued)
    XCTAssertEqual(afterA.start("b", to: codex, refusal: nil, usageObservedAt: fresh).answer, .start)
  }

  /// ⟲ Review F4: the next start needs a reading taken after the last move to the target ended — an
  /// older one does not hold that move's load. The agent keeps its place.
  func testTheNextStartNeedsAReadingAfterTheLastMove() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: codex)
    let afterA = queue.start("a", to: codex, refusal: nil, usageObservedAt: fresh).queue
      .finishing("a", to: codex, didMove: true, at: endedAt)
    XCTAssertEqual(afterA.start("b", to: codex, refusal: nil, usageObservedAt: endedAt - 1).answer, .waitForFreshUsage)
    XCTAssertEqual(afterA.start("b", to: codex, refusal: nil, usageObservedAt: endedAt).answer, .waitForFreshUsage)
    XCTAssertEqual(afterA.start("b", to: codex, refusal: nil, usageObservedAt: nil).answer, .waitForFreshUsage)
    XCTAssertEqual(afterA.waiting[codex], ["b"])
    XCTAssertEqual(afterA.start("b", to: codex, refusal: nil, usageObservedAt: endedAt + 1).answer, .start)
  }

  /// ⟲ Review N1: a refusal needs no newer reading. After a finished move, usage turned off refuses the
  /// next agent at once, so the line empties and the batch is reported — no stall.
  func testARefusalAfterAMoveDoesNotStallTheLine() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: codex)
    let afterA = queue.start("a", to: codex, refusal: nil, usageObservedAt: fresh).queue
      .finishing("a", to: codex, didMove: true, at: endedAt)
    let (afterB, answer) = afterA.start("b", to: codex, refusal: .usageOff, usageObservedAt: nil)
    XCTAssertEqual(answer, .targetRefused(.usageOff))
    let batches = afterB.drainingBatches().batches
    XCTAssertEqual(batches.map(\.moved), [["a"]])
    XCTAssertEqual(batches.map(\.stayed), [["b"]])
  }

  /// ⟲ I23: three sessions move to Codex back to back — one batch, only once the line is empty.
  func testOneBatchPerLineNotOnePerMove() {
    var queue = Queue().requesting("a", to: codex).requesting("b", to: codex).requesting("c", to: codex)
    var notices: [MoveBatch<String>] = []
    for (agent, didMove) in [("a", true), ("b", false), ("c", true)] {
      queue = queue.start(agent, to: codex, refusal: nil, usageObservedAt: fresh).queue
        .finishing(agent, to: codex, didMove: didMove, at: endedAt)
      let (drained, batches) = queue.drainingBatches()
      queue = drained
      notices += batches
    }
    XCTAssertEqual(notices.count, 1)
    XCTAssertEqual(notices.first?.moved, ["a", "c"])
    XCTAssertEqual(notices.first?.stayed, ["b"])
    XCTAssertEqual(notices.first?.title(targetName: "Codex"), "2 sessions moved to Codex; 1 session could not move")
    XCTAssertEqual(queue.drainingBatches().batches, [], "a batch is reported once")
  }

  /// A refusal at the start counts in the batch; a lone refusal says so.
  func testARefusedMoveIsInTheBatch() {
    let (refused, _) = Queue().requesting("a", to: codex).start("a", to: codex, refusal: busy, usageObservedAt: fresh)
    let batch = refused.drainingBatches().batches.first
    XCTAssertEqual(batch?.stayed, ["a"])
    XCTAssertEqual(batch?.title(targetName: "Codex"), "1 session could not move to Codex")
  }

  /// Different targets do not wait on each other, and report their own batches.
  func testDifferentTargetsRunSideBySide() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: .claudeWork)
    let (afterA, _) = queue.start("a", to: codex, refusal: nil, usageObservedAt: fresh)
    let (afterB, answerB) = afterA.start("b", to: .claudeWork, refusal: nil, usageObservedAt: fresh)
    XCTAssertEqual(answerB, .start)
    let done = afterB.finishing("a", to: codex, didMove: true, at: endedAt)
      .finishing("b", to: .claudeWork, didMove: true, at: endedAt)
    XCTAssertEqual(done.drainingBatches().batches.map(\.target), [.claudeWork, .codexPersonal])
  }

  /// Asking again keeps the agent's place; asking for another target moves it to that line.
  func testAskingAgainKeepsThePlaceAndAnotherTargetMovesIt() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: codex).requesting("a", to: codex)
    XCTAssertEqual(queue.waiting[codex], ["a", "b"])
    let moved = queue.requesting("a", to: .claudeWork)
    XCTAssertEqual(moved.waiting[codex], ["b"])
    XCTAssertEqual(moved.waiting[.claudeWork], ["a"])
  }

  /// A withdrawn agent leaves the line; a running move ends only with `finishing`, by its own agent.
  func testWithdrawingLeavesTheLine() {
    let queue = Queue().requesting("a", to: codex).requesting("b", to: codex)
    XCTAssertEqual(queue.withdrawing("a").start("b", to: codex, refusal: nil, usageObservedAt: fresh).answer, .start)
    let (running, _) = queue.start("a", to: codex, refusal: nil, usageObservedAt: fresh)
    XCTAssertEqual(running.withdrawing("a").running[codex], "a")
    XCTAssertEqual(running.finishing("b", to: codex, didMove: true, at: endedAt).running[codex], "a")
  }
}
