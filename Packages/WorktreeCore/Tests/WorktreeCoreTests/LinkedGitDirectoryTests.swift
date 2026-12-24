import XCTest
@testable import WorktreeCore

final class LinkedGitDirectoryTests: XCTestCase {
  private var root: String!

  override func setUpWithError() throws {
    root = "/private/tmp/linkedgitdirectory-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: root + "/repo/.git/worktrees/fix", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: root + "/repo/sub", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: root + "/repo.worktrees/fix/sub", withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(atPath: root)
  }

  private func writeDotGit(_ contents: String) throws {
    try contents.write(toFile: root + "/repo.worktrees/fix/.git", atomically: true, encoding: .utf8)
  }

  func testFindsTheAbsoluteGitdirFromASubfolderOfTheCopy() throws {
    try writeDotGit("gitdir: \(root!)/repo/.git/worktrees/fix\n")
    XCTAssertEqual(LinkedGitDirectory.find(from: root + "/repo.worktrees/fix/sub"), root + "/repo/.git/worktrees/fix")
  }

  func testResolvesARelativeGitdirAgainstTheCopyRoot() throws {
    try writeDotGit("gitdir: ../../repo/.git/worktrees/fix\n")
    XCTAssertEqual(LinkedGitDirectory.find(from: root + "/repo.worktrees/fix"), root + "/repo/.git/worktrees/fix")
  }

  func testTheMainWorktreeNeedsNoExtraWatch() {
    XCTAssertNil(LinkedGitDirectory.find(from: root + "/repo/sub"))
  }

  func testIgnoresAMalformedDotGitFile() throws {
    try writeDotGit("not a gitdir line\n")
    XCTAssertNil(LinkedGitDirectory.find(from: root + "/repo.worktrees/fix"))
  }
}
