import XCTest

@testable import CorcAnswerCore

final class CorcPaneOrderTests: XCTestCase {
  private func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }

  func testProjectsInOrderEachInLaunchOrderThenTheRestSortedById() {
    let all = [id(9), id(5), id(1), id(2), id(7), id(3)]
    let order = CorcPaneOrder.ordered(all: all, groups: [[id(2), id(1)], [id(7)], [id(3)]])
    XCTAssertEqual(order, [id(2), id(1), id(7), id(3), id(5), id(9)])
  }

  func testTheSameInputsGiveTheSameOrderWhateverTheInputOrder() {
    let a = CorcPaneOrder.ordered(all: [id(4), id(2), id(8)], groups: [])
    let b = CorcPaneOrder.ordered(all: [id(8), id(4), id(2)], groups: [])
    XCTAssertEqual(a, b)
    XCTAssertEqual(a, [id(2), id(4), id(8)])
  }

  func testAnUnknownIdAndARepeatedIdAreDropped() {
    let order = CorcPaneOrder.ordered(all: [id(1), id(2)], groups: [[id(2), id(99)], [id(2), id(1)]])
    XCTAssertEqual(order, [id(2), id(1)])
  }

  func testNoPanesGiveNoOrder() {
    XCTAssertEqual(CorcPaneOrder.ordered(all: [], groups: [[id(1)]]), [])
  }
}
