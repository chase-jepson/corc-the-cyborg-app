import Foundation
import XCTest
@testable import OrchestrationCore

/// The check of a folder's `.claude/settings.local.json` asks git whether the file is tracked. A program that
/// the folder's own Git settings name must not start there. The folder's index asks for the file monitor, as a
/// sent folder's can: git then starts that program whenever it reads the index.
final class ClaudeProjectSettingsProgramsTests: XCTestCase {
  private var root: URL!
  private var repo: URL { root.appendingPathComponent("repo", isDirectory: true) }
  private var hits: URL { root.appendingPathComponent("hits") }

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp/claude-settings-programs-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    let marker = root.appendingPathComponent("marker.sh")
    try "#!/bin/sh\necho ran >> '\(hits.path)'\nexit 1\n".write(to: marker, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: marker.path)
    try "{}\n".write(to: repo.appendingPathComponent(".claude/settings.local.json"), atomically: true, encoding: .utf8)
    try git(["init", "-q"])
    try git(["add", "-A"])
    try git(["-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "-qm", "first"])
    try git(["config", "core.fsmonitor", marker.path])
    try git(["update-index", "--fsmonitor"])
    try? FileManager.default.removeItem(at: hits)
  }

  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  func testTheTrackingCheckDoesNotStartTheFoldersFileMonitor() throws {
    XCTAssertEqual(ClaudeProjectSettings.localTracking(in: repo.path, timeout: 10), .tracked)

    XCTAssertFalse(FileManager.default.fileExists(atPath: hits.path), "the folder's own file monitor ran")
  }

  /// The control: without the switch, the same folder does start its program.
  func testTheSameFolderStartsItsFileMonitorForAPlainGit() throws {
    try git(["ls-files", "--error-unmatch", "--", ".claude/settings.local.json"])

    XCTAssertTrue(FileManager.default.fileExists(atPath: hits.path))
  }

  private func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = repo
    process.environment = ["PATH": "/usr/bin:/bin", "HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
  }
}
