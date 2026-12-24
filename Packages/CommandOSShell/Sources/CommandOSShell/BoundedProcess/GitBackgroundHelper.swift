import Darwin
import Foundation

/// git's own background helpers: the fsmonitor daemon and the credential-cache daemon (lane-mark15 item 1). They are no git work. They hold no lock in the repository, and git
/// starts them again when it next needs one. Chase's ruling (2026-11-06): Corc may end them with the old session, while real git work (commit,
/// fetch, rebase, status, gc, any other git) is still never stopped. Measured on macOS 27 with Xcode's git: each one runs as `<git-core>/git <subcommand> …`, its executable
/// named `git`, its parent launchd, in the process group of the git that started it (so in the CLI's own group for the CLI's own `git status`), and each one ends on SIGHUP.
/// So every git rule leaves them out (the root's wait, the group check, the tree's look, the click, the scan's waits and words), and the kernel's hang-up ends them with the CLI.
public enum GitBackgroundHelper {
  /// The subcommands git runs its helpers as.
  public static let subcommands: Set<String> = ["fsmonitor--daemon", "credential-cache--daemon"]
  /// The same helpers as executables of their own (older builds, and the `git-core` folder's links).
  public static let executables: Set<String> = ["git-fsmonitor--daemon", "git-credential-cache--daemon"]

  /// Whether a process with the executable `name` and the arguments `arguments` (its `argv`, the program first) is one of git's helpers: one of `executables`, or the git
  /// executable (`git`, or a path that ends in `/git`, as git's own `git-core/git`) with one of `subcommands` as its first argument. Anything else, and arguments that can't be
  /// read, is not: it stays git work, which is waited for (a leak, never a kill).
  public static func isHelper(name: String, arguments: [String]?) -> Bool {
    if executables.contains(name) { return true }
    guard name == "git", let arguments, arguments.count >= 2 else { return false }
    let program = arguments[0]
    guard program == "git" || program.hasSuffix("/git") else { return false }
    return subcommands.contains(arguments[1])
  }

  /// `isHelper(name:arguments:)` for a running process; the arguments are read only for an executable named `git`. False when it can't be read.
  public static func isHelper(pid: Int32, name: String) -> Bool {
    if executables.contains(name) { return true }
    guard name == "git" else { return false }
    return isHelper(name: name, arguments: ProcessTable.arguments(of: pid))
  }

  /// `name` is `git` or one of its helpers by name (`TrackedProcessTree.isGit(name:)`), and the process is git work: not one of the helpers above.
  public static func isGitWork(pid: Int32, name: String) -> Bool {
    TrackedProcessTree.isGit(name: name) && !isHelper(pid: pid, name: name)
  }
}
