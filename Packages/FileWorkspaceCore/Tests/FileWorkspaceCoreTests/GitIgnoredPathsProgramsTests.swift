import Foundation
import XCTest
@testable import FileWorkspaceCore

/// Listing a folder asks git which files are ignored. A program that the folder's own Git settings name must
/// not start there. The folder's index asks for the file monitor, as a sent folder's can: git then starts that
/// program whenever it reads the index.
final class GitIgnoredPathsProgramsTests: XCTestCase {
  private var root: URL!
  private var repo: URL { root.appendingPathComponent("repo", isDirectory: true) }
  private var hits: URL { root.appendingPathComponent("hits") }

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp/git-ignored-programs-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    let marker = root.appendingPathComponent("marker.sh")
    try "#!/bin/sh\necho ran >> '\(hits.path)'\nexit 1\n".write(to: marker, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: marker.path)
    for (name, text) in ["a.txt": "a\n", ".gitignore": "ignored.txt\n", "ignored.txt": "i\n"] {
      try text.write(to: repo.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try git(["init", "-q"])
    try git(["add", "a.txt", ".gitignore"])
    try git(["-c", "user.name=T", "-c", "user.email=t@example.com", "commit", "-qm", "first"])
    try git(["config", "core.fsmonitor", marker.path])
    try git(["update-index", "--fsmonitor"])
    try? FileManager.default.removeItem(at: hits)
  }

  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  func testListingAFolderDoesNotStartItsFileMonitor() throws {
    let tree = try FileTreeBuilder().build(root: repo)

    XCTAssertFalse(FileManager.default.fileExists(atPath: hits.path), "the folder's own file monitor ran")
    XCTAssertEqual(tree.children.first { $0.name == "ignored.txt" }?.isGitIgnored, true)
    XCTAssertEqual(tree.children.first { $0.name == "a.txt" }?.isGitIgnored, false)
  }

  /// The control: without the switch, the same folder does start its program.
  func testTheSameFolderStartsItsFileMonitorForAPlainGit() throws {
    try git(["check-ignore", "-q", "ignored.txt"])

    XCTAssertTrue(FileManager.default.fileExists(atPath: hits.path))
  }

  /// A Git older than 2.45 ignores `GIT_NO_LAZY_FETCH`. Without it, a missing object must still not start the
  /// folder's own SSH command.
  func testAnOlderGitConnectsNowhereForAMissingObject() throws {
    try git(["update-index", "--no-fsmonitor"])
    try git(["config", "--unset", "core.fsmonitor"])
    for (key, value) in [
      ("core.repositoryFormatVersion", "1"), ("extensions.partialClone", "origin"), ("remote.origin.promisor", "true"),
      ("remote.origin.url", "ssh://host.invalid/repo"), ("core.sshCommand", root.appendingPathComponent("marker.sh").path),
    ] { try git(["config", key, value]) }
    // ".gitignore" is only in the index, as in a sparse checkout, and its blob is missing.
    try git(["update-index", "--skip-worktree", ".gitignore"])
    try FileManager.default.removeItem(at: repo.appendingPathComponent(".gitignore"))
    let objects = repo.appendingPathComponent(".git/objects")
    let blob = try output(["rev-parse", ":.gitignore"])
    try FileManager.default.removeItem(at: objects.appendingPathComponent("\(blob.prefix(2))/\(blob.dropFirst(2))"))
    try? FileManager.default.removeItem(at: hits)

    try git(["check-ignore", "-q", "ignored.txt"])
    XCTAssertTrue(FileManager.default.fileExists(atPath: hits.path), "plain git did not connect, so this proves nothing")
    try FileManager.default.removeItem(at: hits)

    // Only what Corc adds: the variables of whoever runs this test could hide the program.
    let own = ProcessInfo.processInfo.environment
    var older = GitIgnoredPaths.safeEnvironment.filter { $0.key != "GIT_NO_LAZY_FETCH" && own[$0.key] != $0.value }
    older.merge(["PATH": "/usr/bin:/bin", "HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1"]) { _, new in new }
    try git(["check-ignore", "-q", "ignored.txt"], environment: older)
    XCTAssertFalse(FileManager.default.fileExists(atPath: hits.path), "the folder's own SSH command ran")
  }

  private func output(_ arguments: [String]) throws -> String {
    let pipe = Pipe()
    try git(arguments, output: pipe)
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func git(_ arguments: [String], environment: [String: String]? = nil, output: Any = FileHandle.nullDevice) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = repo
    process.environment = environment ?? ["PATH": "/usr/bin:/bin", "HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
  }
}
