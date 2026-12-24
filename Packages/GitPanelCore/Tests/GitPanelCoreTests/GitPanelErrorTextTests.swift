import CommandOSShell
import Foundation
import XCTest

@testable import GitPanelCore

final class GitPanelErrorTextTests: XCTestCase {
  private let folder = URL(fileURLWithPath: "/private/tmp/some-project", isDirectory: true)
  /// What launching git in a folder that is gone throws.
  private let launchError = NSError(
    domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError,
    userInfo: [NSFilePathErrorKey: "/private/tmp/some-project"])

  func testAMissingFolderIsNamedPlainly() {
    let message = GitPanelErrorText.message(for: launchError, directory: folder, directoryExists: { _ in false })

    XCTAssertEqual(message, "The folder “some-project” no longer exists. It may have been moved or deleted.")
    XCTAssertFalse(message.contains("NSCocoaErrorDomain"))
  }

  func testAGitFailureShowsWhatGitSaid() {
    let failure = GitProcessFailure(
      arguments: ["status"], exitStatus: 128, standardError: "fatal: not a git repository")

    XCTAssertEqual(
      GitPanelErrorText.message(for: failure, directory: folder, directoryExists: { _ in true }),
      failure.errorDescription)
  }

  func testAnyOtherErrorIsItsDescriptionNotADump() {
    let message = GitPanelErrorText.message(for: launchError, directory: folder, directoryExists: { _ in true })

    XCTAssertEqual(message, launchError.localizedDescription)
    XCTAssertFalse(message.contains("Error Domain"))
  }

  /// QA 2026-09-30: a folder that isn't a repository showed "(detached)" as its branch. The panel
  /// now says what it is — told from git's own refusal.
  func testGitsRefusalInAFolderOutsideAnyRepositoryIsRecognized() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-repo-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let runner = GitCommandRunner(
      launchEnvironment: ProcessLaunchEnvironment(base: ProcessInfo.processInfo.environment))

    do {
      _ = try await runner.run(GitCommand.status(), in: folder)
      XCTFail("git status must fail outside a repository")
    } catch {
      XCTAssertTrue(GitPanelErrorText.isNotARepository(error), "\(error)")
    }
  }

  func testOtherGitFailuresAreNotReadAsNoRepository() {
    let lock = GitProcessFailure(
      arguments: ["status"], exitStatus: 128,
      standardError: "fatal: Unable to create '/private/tmp/x/.git/index.lock': File exists.")
    XCTAssertFalse(GitPanelErrorText.isNotARepository(lock))
    XCTAssertFalse(GitPanelErrorText.isNotARepository(launchError))
  }

  func testTheNoRepositoryNoticeNamesTheFolder() {
    XCTAssertEqual(GitPanelErrorText.notARepository(folder), "“some-project” isn't a Git repository.")
  }
}
