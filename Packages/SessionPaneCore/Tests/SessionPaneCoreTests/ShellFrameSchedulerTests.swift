import Foundation
import TerminalCore
import XCTest
@testable import SessionPaneCore

final class ShellFrameSchedulerTests: XCTestCase {
  private final class Turns: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [@MainActor @Sendable () -> Void] = []
    private var clock: TimeInterval = 0
    var pending: Int { lock.withLock { actions.count } }
    func now() -> TimeInterval { lock.withLock { clock } }
    func advance() { lock.withLock { clock += 1 } }
    func wake(_ action: @escaping @MainActor @Sendable () -> Void) {
      lock.withLock { actions.append(action) }
    }
    @MainActor func run() {
      let action = lock.withLock { actions.removeFirst() }
      action()
    }
  }

  @MainActor
  func testBusyAndQuietPanesShareOneBudgetAndWakeWithoutLosingTheirTails() {
    let turns = Turns()
    let scheduler = ShellFrameScheduler(budget: 2, now: { turns.now() }, wake: { turns.wake($0) }, wakeAfterContention: { turns.wake($0) })
    let host = ReattachableFrameHost()
    for offset in 0..<20 { host.ingest(frame(offset)) }
    var fed: [String] = []
    let flood = ShellFrameDrain(scheduler: scheduler, read: { host.tryFrames(in: $0, limit: $1) }) {
      fed.append("f\($0.sequence)")
      turns.advance()
    }
    let quiet = ShellFrameDrain(scheduler: scheduler, read: { host.tryFrames(in: $0, limit: $1) }) {
      fed.append("q\($0.sequence)")
      turns.advance()
    }
    flood.handed(0..<5)
    flood.handed(5..<10)
    quiet.handed(12..<13)
    XCTAssertEqual(turns.pending, 1)
    turns.run()
    XCTAssertEqual(fed, ["f0", "q12"])
    XCTAssertEqual(turns.pending, 1)
    flood.handed(10..<11)
    for _ in 0..<32 where turns.pending > 0 { turns.run() }
    XCTAssertEqual(turns.pending, 0, "the scheduler must finish within the bounded number of turns")
    XCTAssertEqual(fed.filter { $0.first == "f" }, (0...10).map { "f\($0)" })
    quiet.handed(13..<14)
    XCTAssertEqual(turns.pending, 1)
    turns.run()
    XCTAssertEqual(fed.last, "q13")
    XCTAssertEqual(turns.pending, 0)
  }

  @MainActor
  func testBusyLogYieldsAndCancellationCannotFeedTheReplacement() {
    let turns = Turns()
    let scheduler = ShellFrameScheduler(budget: 2, now: { turns.now() }, wake: { turns.wake($0) }, wakeAfterContention: { turns.wake($0) })
    let host = ReattachableFrameHost()
    for offset in 0..<10 { host.ingest(frame(offset)) }
    let blocked = ShellFrameDrain(scheduler: scheduler, read: { _, _ in nil }) { _ in XCTFail("busy renderer fed") }
    var seen: [UInt64] = []
    let old = ShellFrameDrain(scheduler: scheduler, read: { host.tryFrames(in: $0, limit: $1) }) {
      seen.append($0.sequence)
      turns.advance()
    }
    blocked.handed(0..<2)
    old.handed(0..<10)
    turns.run()
    XCTAssertEqual(seen, [0, 1])
    blocked.cancel()
    old.cancel()
    old.handed(10..<11)
    let fresh = ShellFrameDrain(scheduler: scheduler, read: { host.tryFrames(in: $0, limit: $1) }) {
      seen.append($0.sequence)
      turns.advance()
    }
    fresh.handed(8..<10)
    for _ in 0..<32 where turns.pending > 0 { turns.run() }
    XCTAssertEqual(turns.pending, 0, "the scheduler must finish within the bounded number of turns")
    XCTAssertEqual(seen, [0, 1, 8, 9])
  }

  @MainActor
  func testAnEntirelyContendedTurnBacksOffUntilAnotherAttemptCanRead() {
    let normal = Turns()
    let delayed = Turns()
    let scheduler = ShellFrameScheduler(budget: 1, now: { normal.now() }, wake: { normal.wake($0) },
      wakeAfterContention: { delayed.wake($0) })
    let unavailable = ShellFrameDrain(scheduler: scheduler, read: { _, _ in nil }) { _ in XCTFail() }
    unavailable.handed(0..<1)
    normal.run()
    XCTAssertEqual(normal.pending, 0)
    XCTAssertEqual(delayed.pending, 1)
    delayed.run()
    XCTAssertEqual(normal.pending, 0)
    XCTAssertEqual(delayed.pending, 1)
    unavailable.cancel()
    delayed.run()
    XCTAssertEqual(delayed.pending, 0)
  }

  private func frame(_ offset: Int) -> TerminalFrame {
    TerminalFrame(sessionID: UUID(), sequence: UInt64(offset), monotonicNanoseconds: UInt64(offset),
      bytes: Data([UInt8(offset)]))
  }
}
