import XCTest
@testable import WorktreeCore

/// The real scanner against a real process: a `sleep` started inside a folder is found; one started
/// elsewhere is not.
final class WorktreeProcessScannerTests: XCTestCase {
  private var container: URL!
  private var sleepers: [Process] = []

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory.appendingPathComponent("procscan-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: container.appendingPathComponent("copy/nested"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: container.appendingPathComponent("copy-sibling"), withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    for sleeper in sleepers where sleeper.isRunning {
      sleeper.terminate()
      while sleeper.isRunning { usleep(20_000) }
    }
    try? FileManager.default.removeItem(at: container)
  }

  private func startSleeper(in folder: String) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["30"]
    process.currentDirectoryURL = container.appendingPathComponent(folder)
    try process.run()
    sleepers.append(process)
    return process.processIdentifier
  }

  func testFindsAProcessWorkingInASubfolder() throws {
    let pid = try startSleeper(in: "copy/nested")
    let found = try LiveWorktreeProcessScanner().processes(workingInside: container.appendingPathComponent("copy").path)
    XCTAssertTrue(found.contains(pid), "\(found) should contain \(pid)")
  }

  /// `copy-sibling` shares the prefix "copy" but is not inside `copy`.
  func testIgnoresAProcessInASiblingFolderWithTheSamePrefix() throws {
    let pid = try startSleeper(in: "copy-sibling")
    let found = try LiveWorktreeProcessScanner().processes(workingInside: container.appendingPathComponent("copy").path)
    XCTAssertFalse(found.contains(pid))
  }
}
