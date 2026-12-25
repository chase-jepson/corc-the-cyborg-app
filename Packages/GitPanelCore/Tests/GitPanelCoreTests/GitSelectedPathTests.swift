import XCTest
@testable import GitPanelCore

final class GitSelectedPathTests: GitMarkerTestCase {
  override func makeRepository(at folder: URL) throws {
    XCTAssertEqual(try shell("git -C '\(folder.path)' init -q", in: folder), 0)
  }

  @discardableResult
  private func git(_ arguments: [String], in folder: URL) async throws -> String {
    let result = try await runner.runCancellable(["-C", folder.path] + arguments, in: folder)
    return GitOutput.line(result.standardOutput)
  }

  private func checkSelection(_ selected: String, beside other: String, from folder: URL) async throws {
    try write("base\n", to: selected)
    try write("base\n", to: other)
    try await git(["add", "-A"], in: repo)
    try await git(["commit", "-qm", "base"], in: repo)
    try write("selected edit\n", to: selected)
    try write("other edit\n", to: other)

    let status = try await git(GitCommand.status(), in: folder)
    XCTAssertTrue(status.contains(" \(selected)\0"))
    let diff = try await git(GitCommand.diff(path: selected, staged: false), in: folder)
    XCTAssertTrue(diff.contains("+selected edit"))
    XCTAssertFalse(diff.contains("+other edit"))
    try await git(GitCommand.stage([selected]), in: folder)
    let staged = try await git(["diff", "--cached", "--name-only"], in: repo)
    XCTAssertEqual(staged, selected)
    try await git(["add", "-A"], in: repo)
    let cached = try await git(GitCommand.diff(path: selected, staged: true), in: folder)
    XCTAssertTrue(cached.contains("+selected edit"))
    XCTAssertFalse(cached.contains("+other edit"))
    try await git(GitCommand.unstage([selected]), in: folder)
    let remaining = try await git(["diff", "--cached", "--name-only"], in: repo)
    XCTAssertEqual(remaining, other)
    try await git(["reset", "--quiet"], in: repo)
    try await git(GitCommand.discardChanges([selected]), in: folder)
    XCTAssertEqual(try Data(contentsOf: repo.appendingPathComponent(selected)), Data("base\n".utf8))
    XCTAssertEqual(try Data(contentsOf: repo.appendingPathComponent(other)), Data("other edit\n".utf8))
  }

  func testWildcardNameSelectsOnlyThatFile() async throws {
    try await checkSelection("*.md", beside: "important.md", from: repo)
  }

  func testExclusionNameSelectsOnlyThatFile() async throws {
    try await checkSelection(":(exclude)other.md", beside: "important.md", from: repo)
  }

  private func nestedProject() throws -> URL {
    let folder = repo.appendingPathComponent("App", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  func testRootFileSelectedFromSubfolder() async throws {
    try await checkSelection("README.md", beside: "App/README.md", from: nestedProject())
  }

  func testNestedFileSelectedFromSubfolderWithRelativeDiffEnabled() async throws {
    try await git(["config", "diff.relative", "true"], in: repo)
    try await checkSelection("App/README.md", beside: "README.md", from: nestedProject())
  }

  func testUntrackedPreviewUsesStatusPathsFromSubfolder() async throws {
    let folder = try nestedProject()
    try write("root\n", to: "new.txt")
    try write("nested\n", to: "App/new.txt")
    for (path, text) in [("new.txt", "root"), ("App/new.txt", "nested")] {
      let diff = try await UntrackedFileDiff.load(path: path, in: folder, runner: runner)
      XCTAssertEqual(diff.newPath, path)
      XCTAssertEqual(diff.hunks.first?.lines.map(\.text), [text])
    }
  }

  func testUntrackedPreviewDoesNotFollowLinkToAnotherFile() async throws {
    try write("private\n", to: "other")
    try FileManager.default.createSymbolicLink(atPath: repo.path + "/new", withDestinationPath: "other")
    let diff = try await UntrackedFileDiff.load(path: "new", in: repo, runner: runner)
    XCTAssertTrue(diff.hunks.isEmpty)
  }
}
