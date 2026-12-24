import XCTest

@testable import FileWorkspaceCore

@MainActor
final class ProjectSearchSchedulerTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp")
      .appendingPathComponent("pss-fixture-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try "alpha\nbravo\ncharlie\n".write(
      to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  func testDebouncesRapidCallsIntoASingleSearchOfTheLatestQuery() async {
    let scheduler = ProjectSearchScheduler(debounceInterval: .milliseconds(30))
    var deliveries: [[ProjectSearchMatch]] = []
    let delivered = expectation(description: "search delivered")

    await scheduler.scheduleSearch(for: "alpha", in: root, caseSensitive: false) { _ in }
    await scheduler.scheduleSearch(for: "bravo", in: root, caseSensitive: false) { _ in }
    await scheduler.scheduleSearch(for: "charlie", in: root, caseSensitive: false) { results in
      deliveries.append(results)
      delivered.fulfill()
    }

    await fulfillment(of: [delivered], timeout: 1)

    XCTAssertEqual(deliveries.count, 1, "only the latest, coalesced call should ever deliver")
    XCTAssertEqual(deliveries.first?.first?.lineText, "charlie")
  }

  func testDeliversResultsFromTheRealFilesystem() async {
    let scheduler = ProjectSearchScheduler(debounceInterval: .milliseconds(10))
    let delivered = expectation(description: "search delivered")
    var received: [ProjectSearchMatch] = []

    await scheduler.scheduleSearch(for: "bravo", in: root, caseSensitive: false) { results in
      received = results
      delivered.fulfill()
    }

    await fulfillment(of: [delivered], timeout: 1)

    XCTAssertEqual(received.count, 1)
    XCTAssertEqual(received.first?.lineNumber, 2)
  }
}
