import CommandOSShell
import Foundation
import XCTest
@testable import GitPanelCore

/// The lookups that `GitFolderPrograms` makes before a command: what happens when one fails, stops halfway or hangs,
/// and with a git too old for `GIT_NO_LAZY_FETCH`.
final class GitFolderLookupTests: GitMarkerTestCase {
  /// Puts a `git` in front that runs `body` first. `$real` is the real git.
  private func putInFront(_ body: String) throws {
    let real = try XCTUnwrap(searchPath.split(separator: ":").map { "\($0)/git" }.first(where: FileManager.default.isExecutableFile))
    let tools = root.appendingPathComponent("front-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    let file = tools.appendingPathComponent("git")
    try Data("#!/bin/sh\nreal='\(real)'\n\(body)\nexec \"$real\" \"$@\"\n".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    searchPath = tools.path + ":" + searchPath
  }

  /// `core.sshCommand` of the folder must not start for a missing object, also where git ignores `GIT_NO_LAZY_FETCH`.
  func testAnOlderGitFetchesNoMissingObject() async throws {
    try putInFront("unset GIT_NO_LAZY_FETCH")
    XCTAssertEqual(
      try shell(
        """
        set -e; git config remote.o.url ssh://example.invalid/x; git config remote.o.promisor true
        git config extensions.partialClone o; git config core.repositoryformatversion 1; git config core.sshCommand '\(marker)'
        git config protocol.ssh.allow always
        blob=$(git rev-parse HEAD:a.txt); rm -f ".git/objects/$(echo $blob | cut -c1-2)/$(echo $blob | cut -c3-)"
        """, in: repo), 0)
    try touch(repo)
    _ = didRun()
    try shell("git diff", in: repo)
    XCTAssertTrue(didRun(), "plain git did not fetch, so this case proves nothing")
    do {
      _ = try await runner.run(GitCommand.diff(path: "a.txt", staged: false), in: repo)
      XCTFail("the diff has nothing to compare with")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("transport 'ssh' not allowed"), error.localizedDescription)
    }
    XCTAssertFalse(didRun(), "the read started the folder's SSH command")
  }

  func testSettingsThatAreCutShortAreRefused() throws {
    let end = "command\0core.fsmonitor\nfalse\0"
    for output in ["", "local\0core.bare\nfalse\0", "local\0\0" + end, "\0a.b\nc\0" + end, "local", "local\0", "local\0core.bare\nfalse", "local\0\0", "\0core.bare\nfalse\0", "local\0a.b\nc\0local\0"] {
      var settings = GitFolderSettings()
      XCTAssertThrowsError(try settings.add(Data(output.utf8)), output.debugDescription) {
        XCTAssertEqual($0 as? GitFolderNotReadable, .incompleteAnswer)
      }
    }
    var whole = GitFolderSettings()
    XCTAssertNoThrow(try whole.add(Data("local\0core.bare\nfalse\0local\0a.novalue\0\(end)".utf8)))
  }

  func testAListOfSubmodulesThatIsCutShortIsRefused() throws {
    let id = String(repeating: "a", count: 40)
    XCTAssertEqual(try GitSubmoduleWalk.submodulePaths(from: Data("100644 \(id) 0\ta\0160000 \(id) 0\tb\0".utf8)), [Data("b".utf8)])
    XCTAssertEqual(try GitSubmoduleWalk.submodulePaths(from: Data()), [])
    for output in ["160000 \(id) 0\tb", "160000 \(id) 0\0", "100644 \(id) 0\ta\0160000 \(id)", "60000 \(id) 0\tb\0", "160000 \(id) 0\tb\0\0", "\0"] {
      XCTAssertThrowsError(try GitSubmoduleWalk.submodulePaths(from: Data(output.utf8)), output)
    }
  }

  /// The whole way: a lookup that exits well but stops halfway must stop the read.
  func testALookupThatStopsHalfwayStopsTheRead() async throws {
    XCTAssertEqual(
      try shell("echo '*.txt filter=f' > .gitattributes; git config filter.f.clean '\(marker) clean'", in: repo), 0)
    try putInFront(#"for a; do [ "$a" = --show-scope ] && { "$real" "$@" | head -c 40; exit 0; }; done"#)
    try touch(repo)
    _ = didRun()
    do {
      _ = try await runner.run(GitCommand.status(), in: repo)
      XCTFail("the status ran")
    } catch {
      XCTAssertEqual(error as? GitFolderNotReadable, .incompleteAnswer)
    }
    XCTAssertFalse(didRun())
  }

  /// The walk could not look into a repository that has submodules: the command must not run, because a circle could be
  /// there. In a folder where git does not work at all, git itself says so.
  func testAFailedSubmoduleLookupStopsAnOwnersCommand() async throws {
    XCTAssertEqual(
      try shell("git init -q inner && cd inner && echo one > a && git add a && git commit -qm i && cd .. && git add inner && git commit -qm s && echo more > c.txt", in: repo), 0)
    let realPath = searchPath
    try putInFront(#"for a; do [ "$a" = --show-toplevel ] && { echo broken >&2; exit 9; }; done"#)
    do {
      _ = try await runner.run(GitCommand.stage(["c.txt"]), in: repo)
      XCTFail("the stage ran")
    } catch {
      XCTAssertEqual((error as? GitProcessFailure)?.exitStatus, 9, "\(error)")
    }
    XCTAssertEqual(try shell("git diff --cached --quiet", in: repo), 0, "nothing was staged")

    // The list and the question after it fail, and not because git finds no repository.
    searchPath = realPath
    try putInFront(#"for a; do case "$a" in ls-files|--git-dir) echo broken >&2; exit 9;; esac; done"#)
    do {
      _ = try await runner.run(GitCommand.stage(["c.txt"]), in: repo)
      XCTFail("the stage ran")
    } catch {
      XCTAssertEqual((error as? GitProcessFailure)?.exitStatus, 9, "\(error)")
    }
    XCTAssertEqual(try shell("git diff --cached --quiet", in: repo), 0, "nothing was staged")

    searchPath = realPath
    let plain = root.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    do {
      _ = try await runner.run(GitCommand.stage(["c.txt"]), in: plain)
      XCTFail("the stage ran")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("not a git repository"), error.localizedDescription)
    }
  }

  /// A lookup that hangs must stop with the task, or it holds the caller's lock without end. Then the next lookup and
  /// the command do not start.
  func testCancelStopsALookupThatHangs() async throws {
    let ready = root.appendingPathComponent("ready").path
    let later = root.appendingPathComponent("later").path
    try putInFront(
      """
      for a; do [ "$a" = --show-scope ] && { : > '\(ready)'; exec sleep 20; }; done
      : > '\(later)'
      """)
    let runner = self.runner
    let folder = repo!
    let task = Task { try await runner.runCancellable(GitCommand.status(), in: folder) }
    let deadline = Date().addingTimeInterval(10)
    while !FileManager.default.fileExists(atPath: ready), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "the lookup did not start")
    let cancelledAt = Date()
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("a cancelled run must throw")
    } catch is CancellationError {
    }
    XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 10)
    XCTAssertFalse(FileManager.default.fileExists(atPath: later))
  }

  /// The command after the lookups must still stop on a cancel: each lookup before it was reaped.
  func testCancelStillStopsTheCommandAfterItsLookups() async throws {
    let ready = root.appendingPathComponent("ready").path
    try putInFront(#"for a; do [ "$a" = status ] && { : > '"# + ready + #"'; exec sleep 20; }; done"#)
    let runner = self.runner
    let folder = repo!
    let task = Task { try await runner.runCancellable(GitCommand.status(), in: folder) }
    let deadline = Date().addingTimeInterval(10)
    while !FileManager.default.fileExists(atPath: ready), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: ready), "the status did not start")
    let cancelledAt = Date()
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("a cancelled run must throw")
    } catch is CancellationError {
    }
    XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 10)
  }
}
