import PlaybookCore
import XCTest

/// review-pbfix round 2 LOW-A: SwiftUI cancels a run detail's `.task(id:)` when its summary changes
/// (running → ended, unread → read) and starts a new load of the same run. The old load, finishing
/// later, must not land over the newer one: the ended run would show no report until the next reload.
final class PlaybookLoadTests: XCTestCase {
  /// ⟲ A load whose task was cancelled while it ran throws `CancellationError`, even though the work
  /// itself ended with a value.
  func testALoadCancelledWhileItRanDoesNotLand() async {
    executionTimeAllowance = 60
    let task = Task {
      try await PlaybookLoad.fresh { () async -> String in
        // Ends at once when the task is cancelled, then returns its value like a finished fetch.
        try? await Task.sleep(for: .seconds(10))
        return "the older run detail"
      }
    }
    task.cancel()

    let result = await task.result
    XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
  }

  func testALoadThatWasNotCancelledLands() async throws {
    let value = try await PlaybookLoad.fresh { () async -> Int in 7 }
    XCTAssertEqual(value, 7)
  }
}
