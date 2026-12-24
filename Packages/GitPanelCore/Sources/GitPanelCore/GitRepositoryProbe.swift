import CommandOSShell
import Foundation

/// Answers about a folder's repository that must not depend on git's language (review 2026-09-30):
/// the panel runs git in Chase's locale, and Homebrew git speaks Spanish ("no es un repositorio git"),
/// so reading its English words there fails. The probe runs git in the C locale, or decides from the
/// exit status alone.
public struct GitRepositoryProbe: Sendable {
  public static let environmentOverrides = ["LC_ALL": "C"]

  private let runner: any GitCommandRunning

  public init(runner: any GitCommandRunning) {
    self.runner = runner
  }

  /// Production entry point: the real git runner (GIT_* stripped) in the C locale.
  public init(launchEnvironment: ProcessLaunchEnvironment) {
    self.init(
      runner: GitCommandRunner(launchEnvironment: launchEnvironment, environmentOverrides: Self.environmentOverrides))
  }

  /// The folder is in no git repository.
  public func isOutsideAnyRepository(_ directory: URL) async -> Bool {
    do {
      _ = try await runner.run(["rev-parse", "--git-dir"], in: directory, standardInput: nil)
      return false
    } catch {
      return GitPanelErrorText.isNotARepository(error)
    }
  }

  /// HEAD has no commit yet (a new repository): `git log` fails there, but the history is just empty.
  /// `rev-parse --verify -q` exits 1, silently, for a HEAD that names no commit.
  public func isHeadUnborn(_ directory: URL) async -> Bool {
    do {
      _ = try await runner.run(["rev-parse", "--verify", "-q", "HEAD"], in: directory, standardInput: nil)
      return false
    } catch let failure as GitProcessFailure {
      return failure.exitStatus == 1
    } catch {
      return false
    }
  }
}
