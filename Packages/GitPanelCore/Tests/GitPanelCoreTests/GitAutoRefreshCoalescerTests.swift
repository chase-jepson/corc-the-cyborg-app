import XCTest

@testable import GitPanelCore

@MainActor
final class GitAutoRefreshCoalescerTests: XCTestCase {
  func testCoalescesABurstOfSignalsIntoASingleRefresh() async {
    let coalescer = GitAutoRefreshCoalescer(debounceInterval: .milliseconds(30))
    var callCount = 0

    let delivered = expectation(description: "refresh delivered")
    await coalescer.signalChange { callCount += 1 }
    await coalescer.signalChange { callCount += 1 }
    await coalescer.signalChange {
      callCount += 1
      delivered.fulfill()
    }

    await fulfillment(of: [delivered], timeout: 1)

    XCTAssertEqual(callCount, 1, "a burst of signals within the debounce window must refresh once, not once per signal")
  }

  func testDeliversARefreshAfterAQuietPeriodWithNoFurtherSignals() async {
    let coalescer = GitAutoRefreshCoalescer(debounceInterval: .milliseconds(10))

    let delivered = expectation(description: "refresh delivered")
    await coalescer.signalChange { delivered.fulfill() }

    await fulfillment(of: [delivered], timeout: 1)
  }

  func testASecondBurstAfterTheFirstRefreshCompletesTriggersItsOwnRefresh() async {
    let coalescer = GitAutoRefreshCoalescer(debounceInterval: .milliseconds(10))
    var callCount = 0

    let firstDelivered = expectation(description: "first refresh delivered")
    await coalescer.signalChange {
      callCount += 1
      firstDelivered.fulfill()
    }
    await fulfillment(of: [firstDelivered], timeout: 1)

    let secondDelivered = expectation(description: "second refresh delivered")
    await coalescer.signalChange {
      callCount += 1
      secondDelivered.fulfill()
    }
    await fulfillment(of: [secondDelivered], timeout: 1)

    XCTAssertEqual(callCount, 2, "signals in two separate quiet periods must each produce their own refresh")
  }
}
