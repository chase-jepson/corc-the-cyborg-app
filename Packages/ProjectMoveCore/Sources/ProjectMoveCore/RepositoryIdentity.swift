import CommandOSShell
import Foundation

/// Tells one repository from another: its root commits (`git rev-list --max-parents=0 HEAD`). The dry run
/// reads them in the old folder; `--go` reads them in the new folder and refuses a different repository.
public protocol RepositoryIdentityReading: Sendable {
  /// The root commits, sorted; throws when git can't say.
  func rootCommits(of repository: URL) async throws(ProjectMoveError) -> [String]
}

/// The system `git`, time-bounded, with no `GIT_*` variable from the caller (an ambient `GIT_DIR` would
/// name another repository) and in the C locale.
public struct GitRepositoryIdentity: RepositoryIdentityReading {
  public static let timeLimit: TimeInterval = 30

  private let environment: [String: String]

  public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    var cleaned = environment.filter { !$0.key.hasPrefix("GIT_") }
    cleaned["LC_ALL"] = "C"
    cleaned["GIT_NO_LAZY_FETCH"] = "1"
    cleaned["GIT_ALLOW_PROTOCOL"] = "none"  // for a git too old for the line above
    self.environment = cleaned
  }

  public func rootCommits(of repository: URL) async throws(ProjectMoveError) -> [String] {
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/usr/bin/env"),
      arguments: ["git", "-C", repository.path, "-c", "core.fsmonitor=false", "rev-list", "--max-parents=0", "HEAD"], environment: environment,
      workingDirectory: URL(fileURLWithPath: "/", isDirectory: true), standardInput: Data(), inputEnd: .afterInput,
      timeout: Self.timeLimit, killGrace: 1, stdoutLimit: 64 * 1_024, stderrLimit: 4_096)
    let result = await BoundedProcess().run(spec)
    let output = String(decoding: result.stdout, as: UTF8.self)
    let commits = output.split(whereSeparator: \.isNewline).map(String.init).sorted()
    guard result.exitStatus == 0, !commits.isEmpty, commits.allSatisfy(Self.isCommit) else {
      let reason = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw .repositoryUnreadable(repository.path, reason.isEmpty ? "git did not name its first commit" : reason)
    }
    return commits
  }

  static func isCommit(_ text: String) -> Bool {
    (text.count == 40 || text.count == 64) && text.unicodeScalars.allSatisfy {
      ("0"..."9").contains($0) || ("a"..."f").contains($0)
    }
  }
}
