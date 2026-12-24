import XCTest
@testable import UsageCore

final class UsageStateTests: XCTestCase {
  private let reading = UsageReading(
    plan: "max", fiveHour: UsageWindow(usedPercent: 42), weekly: UsageWindow(usedPercent: 61),
    observedAt: Date(timeIntervalSince1970: 0), source: .live)

  func testFreshAndStaleCarryTheirNumbers() {
    XCTAssertEqual(UsageState.fresh(reading).displayableReading, reading)
    XCTAssertEqual(UsageState.stale(reading).displayableReading, reading)
  }

  func testEveryOtherStateHidesNumbers() {
    XCTAssertNil(UsageState.off.displayableReading)
    XCTAssertNil(UsageState.unavailable(reason: "no answer").displayableReading)
    XCTAssertNil(UsageState.unsupported.displayableReading)
  }

  func testReadingListsEveryResetTime() {
    let reset = Date(timeIntervalSince1970: 100)
    let withResets = UsageReading(
      plan: nil, fiveHour: UsageWindow(usedPercent: 1, resetsAt: reset), weekly: nil,
      perModel: ["opus": UsageWindow(usedPercent: 2, resetsAt: reset.addingTimeInterval(60))],
      observedAt: .distantPast, source: .live)
    XCTAssertEqual(withResets.resetDates.sorted(), [reset, reset.addingTimeInterval(60)])
  }
}
