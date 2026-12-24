import CommandOSShell
import Foundation
import XCTest

@testable import GitPanelCore

/// Real git, in a Spanish locale: Homebrew git then words its errors in Spanish, and the panel's
/// "not a Git repository" check read English (review 2026-09-30).
final class GitRepositoryProbeTests: XCTestCase {
  private var folders: [URL] = []

  override func tearDown() {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }
    folders = []
    super.tearDown()
  }

  /// Chase's environment with Spanish as its language.
  private let spanish = ProcessLaunchEnvironment(
    base: ProcessInfo.processInfo.environment.merging(
      ["LANG": "es_MX.UTF-8", "LC_ALL": "es_MX.UTF-8", "LANGUAGE": "es"], uniquingKeysWith: { $1 }))

  private func folder(git commands: [String] = []) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    for command in commands {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", command]
      process.currentDirectoryURL = folder
      process.environment = GitCommandRunner.strippingGitEnvironment(ProcessInfo.processInfo.environment)
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
    }
    return folder
  }

  private static let newRepository = [
    "git init -q -b main", "git config user.email test@example.com", "git config user.name Test",
  ]

  private struct GitDidNotAnswer: Error {}
  private struct FolderIsInARepository: Error {}

  /// What the probe's git — the same PATH, GIT_* stripped — says outside any repository under
  /// `environment`, WITHOUT the probe's `LC_ALL=C`. A git still running after 30 s is stopped and the
  /// test fails.
  private static func notARepositoryMessage(
    in folder: URL, environment: ProcessLaunchEnvironment
  ) async throws -> String {
    let runner = GitCommandRunner(launchEnvironment: environment)
    return try await withThrowingTaskGroup(of: String?.self) { group in
      group.addTask {
        do {
          _ = try await runner.runCancellable(["rev-parse", "--git-dir"], in: folder)
          throw FolderIsInARepository()
        } catch let failure as GitProcessFailure {
          return failure.standardError
        }
      }
      group.addTask {
        try await Task.sleep(for: .seconds(30))
        return nil
      }
      defer { group.cancelAll() }
      guard let message = try await group.next() ?? nil else { throw GitDidNotAnswer() }
      return message
    }
  }

  /// Proves the probe's C locale only when git really answers in Spanish here. Apple's git
  /// (`/usr/bin/git`) has no translations and answers in English anyway, so with it first on PATH this
  /// test would pass without the fix: it skips instead (review 2026-09-30).
  func testAFolderOutsideAnyRepositoryIsRecognizedInSpanish() async throws {
    let probe = GitRepositoryProbe(launchEnvironment: spanish)
    let plain = try folder()
    let message = try await Self.notARepositoryMessage(in: plain, environment: spanish)
    try XCTSkipUnless(
      message.contains("no es un repositorio"),
      "The git on PATH answers in English under es_MX (Apple's git has no translations), so this test "
        + "cannot tell the probe's C locale from none. Put a git that speaks Spanish, such as Homebrew's, "
        + "first on PATH. git said: \(message)")
    let repository = try folder(git: Self.newRepository)
    let plainIsOutside = await probe.isOutsideAnyRepository(plain)
    let repositoryIsOutside = await probe.isOutsideAnyRepository(repository)
    XCTAssertTrue(plainIsOutside)
    XCTAssertFalse(repositoryIsOutside)
  }

  /// A new repository has no history yet; that is not an error.
  func testANewRepositoryHasAnUnbornHead() async throws {
    let probe = GitRepositoryProbe(launchEnvironment: spanish)
    let fresh = try folder(git: Self.newRepository)
    let committed = try folder(git: Self.newRepository + ["echo x > f", "git add f", "git commit -q -m one"])
    let plain = try folder()
    let freshIsUnborn = await probe.isHeadUnborn(fresh)
    let committedIsUnborn = await probe.isHeadUnborn(committed)
    let plainIsUnborn = await probe.isHeadUnborn(plain)
    XCTAssertTrue(freshIsUnborn)
    XCTAssertFalse(committedIsUnborn)
    XCTAssertFalse(plainIsUnborn, "outside a repository is not an unborn HEAD")
  }
}
