import XCTest

@testable import FileWorkspaceCore

/// Exercises the `FileSystemWatching` seam itself against a REAL FSEvents-backed conformer, on a
/// REAL temp directory. The seam exists so higher layers (Phase 2) can depend on the protocol and
/// swap in a fake in their own tests — this file proves the real conformer actually detects change.
final class FSEventsWatcherTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("FSEventsWatcherTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testDetectsAFileCreatedInTheWatchedDirectory() throws {
    let watcher = FSEventsWatcher()
    let sawChange = expectation(description: "change detected")
    let token = watcher.watch(tempDir) { _ in
      sawChange.fulfill()
    }
    defer { token.stop() }

    try Data("hello".utf8).write(to: tempDir.appendingPathComponent("new-file.txt"))

    wait(for: [sawChange], timeout: 5)
  }

  func testStopPreventsFurtherNotifications() throws {
    let watcher = FSEventsWatcher()
    // Inverted: fulfilling this would mean a notification arrived after stop() — the test wants
    // that to NEVER happen.
    let noNotification = expectation(description: "no notification arrives after stop")
    noNotification.isInverted = true
    let token = watcher.watch(tempDir) { _ in
      noNotification.fulfill()
    }
    token.stop()

    try Data("hello".utf8).write(to: tempDir.appendingPathComponent("after-stop.txt"))

    // No reliable "it will never fire" signal, so give the stream a beat to (not) deliver.
    wait(for: [noNotification], timeout: 1.5)
  }
}
