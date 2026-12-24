import Foundation

/// Why an agent's own worktree could not be created or rolled back. `message` is plain English
/// meant to be shown to the user as-is.
public enum WorktreeError: Error, Equatable, Sendable {
  case notAGitRepository
  /// A bare repository, a submodule, or another layout with no main worktree to put a copy next to.
  case unsupportedRepository(UnsupportedRepositoryKind)
  case noCommitsYet
  case gitVersionUnreadable
  case gitTooOld(version: String)
  /// The project folder is untracked or ignored, so a fresh checkout would not contain it.
  case projectFolderNotCommitted
  case folderAlreadyExists(path: String)
  /// The sibling worktree folder would land inside the repository or inside another worktree.
  case worktreeRootInsideRepository(path: String)
  /// A branch literally named `cos` exists, so no `cos/…` branch can be created next to it.
  case branchPrefixBlocked(existingBranch: String)
  case branchNameInvalid(name: String)
  case gitFailed(standardError: String)
  /// Creating the copy failed and nothing of ours was left behind. `hookFailed` is structural, not
  /// text-matched: git had already checked the copy out when it failed, which only a failing
  /// post-checkout hook does.
  case createFailed(standardError: String, hookFailed: Bool)
  /// Creating the copy failed and what it made could not be cleaned up safely. `path` is nil when
  /// only the branch is left.
  case createLeftovers(path: String?, branch: String, standardError: String)
  /// A folder (not ours) appeared at the target path after preflight, so git refused. The folder is
  /// never touched; `leftoverBranch` is set if our branch could not be removed.
  case createBlockedByExistingFolder(path: String, leftoverBranch: String?, standardError: String)
  case rollbackFailed(path: String)
  /// The copy was made but could not be locked for its agent, so the agent was not started.
  case lockFailed(path: String, standardError: String)
  /// The agent finished, but its copy's lock could not be released.
  case unlockFailed(path: String)
  /// The copy is already locked by someone else — another agent, or a stale lock left by a crash.
  case alreadyLocked(path: String, reason: String?)

  private static let maxDetailLines = 3
  /// Progress lines git prints on the way to a failure — not the failure itself.
  private static let progressPrefixes = ["Preparing worktree", "HEAD is now at", "Updating files"]

  public var message: String {
    switch self {
    case .notAGitRepository:
      return "This project folder isn't inside a git repository, so it can't get its own copy."
    case let .unsupportedRepository(kind):
      return kind.sentence + " Corc can't make copies of it."
    case .noCommitsYet:
      return "This repository has no commits yet. Make a first commit, then try again."
    case .gitVersionUnreadable:
      return "Couldn't read your git version. Check that git is installed and works in Terminal."
    case let .gitTooOld(version):
      return "Your git (\(version)) is too old. Own copies need git \(WorktreeCreator.minimumGitVersion.display) or newer."
    case .projectFolderNotCommitted:
      return "This folder isn't committed in git yet, so a copy wouldn't include it."
    case let .folderAlreadyExists(path):
      return "A folder already exists at \(path). Pick a different task name."
    case let .worktreeRootInsideRepository(path):
      return "The copies folder \(path) would sit inside the repository or another copy. Corc won't create it there."
    case let .branchPrefixBlocked(existingBranch):
      return "A branch named '\(existingBranch)' exists, so git can't create branches under '\(existingBranch)/'. Rename that branch, then try again."
    case let .branchNameInvalid(name):
      return "Git won't accept '\(name)' as a branch name. Pick a different task name."
    case let .gitFailed(standardError):
      let detail = Self.detail(standardError)
      return detail.isEmpty ? "Git failed without saying why." : "Git failed: \(detail)"
    case let .createFailed(standardError, hookFailed):
      return Self.createFailureLead(hookFailed: hookFailed) + " Nothing was left behind." + Self.gitSaid(standardError)
    case let .createLeftovers(path, branch, standardError):
      let what = path.map { "the folder \($0) and the branch \(branch) may still exist" } ?? "the branch \(branch) may still exist"
      return Self.createFailureLead(hookFailed: false) + " It couldn't be cleaned up safely, so \(what)." + Self.gitSaid(standardError)
    case let .createBlockedByExistingFolder(path, leftoverBranch, standardError):
      let branchNote = leftoverBranch.map { " The branch \($0) it had started couldn't be removed and may still exist." } ?? ""
      return "Couldn't create the copy: a folder appeared at \(path), so git refused. Corc left that folder alone."
        + branchNote + Self.gitSaid(standardError)
    case let .rollbackFailed(path):
      return "The unused copy at \(path) couldn't be fully cleaned up. Anything left over was kept, not forced."
    case let .lockFailed(path, standardError):
      return "Couldn't lock the copy at \(path) for the agent, so the agent wasn't started." + Self.gitSaid(standardError)
    case let .alreadyLocked(path, reason):
      let held = reason.map { " (\($0))" } ?? ""
      return "The copy at \(path) is still locked\(held), so the agent wasn't started. "
        + "If no agent is working in it, release the lock by running this in Terminal:\n"
        + Self.unlockCommand(path) + "\nThen try again."
    case let .unlockFailed(path):
      return "The copy at \(path) is still locked after its agent finished. To release it, run this in Terminal:\n"
        + Self.unlockCommand(path)
    }
  }

  /// A line that works pasted into a new Terminal window in any folder: `-C` runs git inside the copy.
  private static func unlockCommand(_ path: String) -> String {
    "git -C \(shellQuoted(path)) worktree unlock \(shellQuoted(path))"
  }

  /// Single-quoted for a POSIX shell, so the command can be pasted as-is.
  private static func shellQuoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
  }

  private static func createFailureLead(hookFailed: Bool) -> String {
    hookFailed ? "Couldn't finish creating the copy: a git hook failed." : "Couldn't finish creating the copy."
  }

  private static func gitSaid(_ standardError: String) -> String {
    let detail = detail(standardError)
    return detail.isEmpty ? "" : " Git said: \(detail)"
  }

  /// The last few meaningful stderr lines, without git's progress chatter.
  static func detail(_ standardError: String) -> String {
    let lines = standardError
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { line in !line.isEmpty && !progressPrefixes.contains { line.hasPrefix($0) } }
    return lines.suffix(maxDetailLines).joined(separator: " ")
  }
}

/// So any generic error path (e.g. `localizedDescription`) shows the plain message, not a type dump.
extension WorktreeError: LocalizedError {
  public var errorDescription: String? { message }
}
