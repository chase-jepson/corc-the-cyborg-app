import Foundation
import XCTest

@testable import SnapshotCore

/// The fixture is what the Git panel, the file tree and the editor show in every snapshot: a branch,
/// history, one modified file and one untracked file — and the same history on every run.
final class SnapshotFixtureTests: XCTestCase {
  private var parent: URL!

  override func setUpWithError() throws {
    parent = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-fixture-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: parent)
  }

  private var baseEnvironment: [String: String] {
    ["PATH": "/usr/bin:/bin", "HOME": parent.path]
  }

  func testTheProjectHasABranchHistoryAndUncommittedWork() throws {
    let project = try SnapshotFixture.createProject(named: "cockpit-demo", in: parent, environment: baseEnvironment)
    XCTAssertEqual(project.lastPathComponent, "cockpit-demo")
    XCTAssertEqual(try git(["branch", "--show-current"], in: project), "feature/usage-bar")
    XCTAssertEqual(
      try git(["log", "--format=%s"], in: project).split(separator: "\n"),
      ["Print usage at launch", "Test the usage model", "Add the usage model", "Initial commit"])
    XCTAssertEqual(
      try git(["status", "--porcelain"], in: project).split(separator: "\n"),
      [" M Sources/Demo/Model.swift", "?? Sources/Demo/UsageBar.swift"])
  }

  func testTheHistoryIsTheSameEveryRun() throws {
    let first = try SnapshotFixture.createProject(named: "same", in: parent, environment: baseEnvironment)
    let otherParent = parent.appendingPathComponent("again", isDirectory: true)
    let second = try SnapshotFixture.createProject(named: "same", in: otherParent, environment: baseEnvironment)
    XCTAssertEqual(try git(["rev-parse", "HEAD"], in: first), try git(["rev-parse", "HEAD"], in: second))
  }

  func testAnAmbientGitDirCannotRedirectTheFixture() throws {
    // A GIT_DIR inherited from the caller (a git hook, a terminal inside another repo) would point
    // every command at another repository.
    let elsewhere = parent.appendingPathComponent("elsewhere.git", isDirectory: true)
    var environment = baseEnvironment
    environment["GIT_DIR"] = elsewhere.path
    environment["GIT_WORK_TREE"] = parent.path
    let project = try SnapshotFixture.createProject(named: "guarded", in: parent, environment: environment)
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent(".git/HEAD").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: elsewhere.path))
  }

  func testAnExistingFolderIsNeverReused() throws {
    try FileManager.default.createDirectory(
      at: parent.appendingPathComponent("taken"), withIntermediateDirectories: true)
    XCTAssertThrowsError(try SnapshotFixture.createProject(named: "taken", in: parent, environment: baseEnvironment))
  }

  private func git(_ arguments: [String], in directory: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.environment = SnapshotFixture.gitEnvironment(from: baseEnvironment)
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    try process.run()
    guard finished.wait(timeout: .now() + 20) == .success else {
      process.terminate()
      throw SnapshotFixtureError("git \(arguments) timed out")
    }
    return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .newlines)
  }
}
