import Foundation
import XCTest
@testable import OrchestrationCore

/// review-f3 B4: one pane's slow scan (git on a stalled mount) never delays another pane's, and a pane
/// whose scan still runs is skipped at the next tick instead of queueing behind it.
@MainActor
final class PaneScanSchedulerTests: XCTestCase {
  /// ⟲ The fast pane reports while the slow one is still blocked.
  func testASlowScanDelaysOnlyItsOwnPane() async {
    let scheduler = PaneScanScheduler()
    let (slow, fast) = (UUID(), UUID())
    let gate = DispatchSemaphore(value: 0)
    let fastDone = expectation(description: "the fast pane reports")
    let slowDone = expectation(description: "the slow pane reports once released")
    var order: [String] = []

    scheduler.start(slow, scan: { gate.wait(timeout: .now() + 10) == .success }) { released in
      XCTAssertTrue(released)
      order.append("slow")
      slowDone.fulfill()
    }
    scheduler.start(fast, scan: { "fast" }) { _ in
      order.append("fast")
      fastDone.fulfill()
    }

    await fulfillment(of: [fastDone], timeout: 5)
    XCTAssertEqual(order, ["fast"], "the fast pane waited for the slow one")
    XCTAssertEqual(scheduler.scanning, [slow])
    gate.signal()
    await fulfillment(of: [slowDone], timeout: 5)
    XCTAssertEqual(order, ["fast", "slow"])
    XCTAssertEqual(scheduler.scanning, [])
  }

  /// ⟲ A pane whose scan runs is skipped, not queued; once it reports it starts again.
  func testAPaneWhoseScanRunsIsSkipped() async {
    let scheduler = PaneScanScheduler()
    let pane = UUID()
    let gate = DispatchSemaphore(value: 0)
    let done = expectation(description: "the first scan reports")
    var reports = 0

    XCTAssertTrue(scheduler.start(pane, scan: { gate.wait(timeout: .now() + 10) == .success }) { _ in
      reports += 1
      done.fulfill()
    })
    XCTAssertFalse(scheduler.start(pane, scan: { true }) { _ in reports += 1 })
    gate.signal()
    await fulfillment(of: [done], timeout: 5)

    XCTAssertEqual(reports, 1)
    let again = expectation(description: "a new scan reports")
    XCTAssertTrue(scheduler.start(pane, scan: { true }) { _ in again.fulfill() })
    await fulfillment(of: [again], timeout: 5)
  }
}
