import Foundation
import XCTest
@testable import OrchestrationCore

/// review-f3 B4: a folder that is not in a repository no longer runs `git rev-parse` every tick, and a
/// slow or failed git never turns the index-lock check off for longer than one tick.
final class GitDirectoryCacheTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_800_000_000)
  private var scratch: URL!

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-b4-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: scratch)
  }

  /// ⟲ No `.git` in the folder or above it: not a repository, and git never runs.
  func testAFolderOutsideAnyRepositoryRunsNoGit() throws {
    let folder = scratch.appendingPathComponent("plain/deeper").path
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    var gitRuns = 0

    let found = GitDirectoryCache.look(folder, gitDirectory: { _ in
      gitRuns += 1
      return nil
    })

    XCTAssertEqual(found, .notRepository)
    XCTAssertEqual(gitRuns, 0)
  }

  /// A `.git` above the folder (a file, as in a worktree, counts too): only git can say.
  func testAGitEntryAboveTheFolderAsksGit() throws {
    let folder = scratch.appendingPathComponent("repo/sub").path
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try Data("gitdir: /nowhere\n".utf8).write(to: scratch.appendingPathComponent("repo/.git"))
    let directory = URL(fileURLWithPath: "/private/tmp/some/.git", isDirectory: true)

    XCTAssertEqual(GitDirectoryCache.look(folder, gitDirectory: { _ in directory }), .directory(directory))
    XCTAssertEqual(GitDirectoryCache.look(folder, gitDirectory: { _ in nil }), .unknown, "a failed git is no answer")
  }

  /// ⟲ review-f3b MF-1: git walks the folder's REAL parents. A link outside the repository to a folder
  /// inside it is in the repository: its git must run, or the index lock is never checked.
  func testALinkIntoARepositoryAsksGit() throws {
    try FileManager.default.createDirectory(
      atPath: scratch.appendingPathComponent("repo/.git").path, withIntermediateDirectories: true)
    let target = scratch.appendingPathComponent("repo/services/api").path
    try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      atPath: scratch.appendingPathComponent("work").path, withIntermediateDirectories: true)
    let link = scratch.appendingPathComponent("work/api").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
    var gitRuns = 0

    let found = GitDirectoryCache.look(link, gitDirectory: { _ in
      gitRuns += 1
      return nil
    })

    XCTAssertEqual(found, .unknown, "a link into a repository read as no repository")
    XCTAssertEqual(gitRuns, 1)
  }

  /// ⟲ "Not in a repository" holds for its lifetime, then the folder is looked at again; a clock set
  /// back forgets it.
  func testNotARepositoryIsKeptForItsLifetimeOnly() {
    var cache = GitDirectoryCache()
    cache.record(.notRepository, of: "/w", at: start)

    XCTAssertEqual(cache.known("/w", now: start), .notRepository)
    XCTAssertEqual(cache.known("/w", now: start.addingTimeInterval(GitDirectoryCache.notRepositoryLifetime - 1)), .notRepository)
    XCTAssertNil(cache.known("/w", now: start.addingTimeInterval(GitDirectoryCache.notRepositoryLifetime)))
    XCTAssertNil(cache.known("/w", now: start.addingTimeInterval(-1)), "a clock set back looks again")
  }

  /// ⟲ A git that failed once is never kept: the next tick runs it again.
  func testAFailedGitIsNotKept() {
    var cache = GitDirectoryCache()
    cache.record(.notRepository, of: "/w", at: start)
    cache.record(.unknown, of: "/w", at: start)

    XCTAssertNil(cache.known("/w", now: start))
  }

  func testAFoundDirectoryIsKeptAndOnlyLiveFoldersStay() {
    let directory = URL(fileURLWithPath: "/private/tmp/r/.git", isDirectory: true)
    var cache = GitDirectoryCache()
    cache.record(.directory(directory), of: "/r", at: start)
    cache.record(.notRepository, of: "/w", at: start)

    XCTAssertEqual(cache.known("/r", now: start.addingTimeInterval(86_400)), .directory(directory))
    cache.keep(only: ["/r"])
    XCTAssertNil(cache.known("/w", now: start))
    XCTAssertEqual(cache.known("/r", now: start), .directory(directory))
  }

  func testTheFoldersAboveRunToTheRoot() {
    XCTAssertEqual(GitDirectoryCache.folders(from: "/a/b/"), ["/a/b", "/a", "/"])
    XCTAssertEqual(GitDirectoryCache.folders(from: "/"), ["/"])
  }
}
