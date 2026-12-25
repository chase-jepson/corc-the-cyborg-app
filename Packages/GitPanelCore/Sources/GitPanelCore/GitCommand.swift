import Foundation

/// Pure `git` argument-array builders — no execution here (see `GitCommandRunner`). Keeping these
/// as plain functions returning `[String]` means every flag choice is unit-testable without a real
/// git process, and the runner never hand-assembles argument strings inline.
public enum GitCommand {
  /// Git's own switch that keeps `git status` from taking the folder's index lock (lane-mark12 item 10, headed-mark3 N1 and N3). `git status` refreshes the index's stat data and,
  /// when it can take `index.lock`, writes it back: the panel's refresh, on every change in the folder, then showed in a rotation's banner as "Git is busy in this folder." for a
  /// second, with no git under the agent's CLI. With this, the refresh is done in memory and nothing is written. The runner strips every `GIT_*` variable, so it is this switch, not
  /// `GIT_OPTIONAL_LOCKS=0`. It goes before the command. Porcelain `git diff` writes the index all the same (git 2.55, measured): it runs only when the owner picks a file.
  public static let noOptionalLocks = "--no-optional-locks"

  public static func status() -> [String] {
    [noOptionalLocks, "status", "--porcelain=v2", "--branch", "-z"]
  }

  /// The separator ends option parsing, but git still interprets wildcards and exclusions.
  /// Porcelain names are relative to the repository root even from a nested project.
  private static func statusPath(_ path: String) -> String {
    ":(top,literal)" + path
  }

  public static func diff(path: String, staged: Bool) -> [String] {
    ["diff", "--no-relative"] + (staged ? ["--cached"] : []) + ["--", statusPath(path)]
  }

  public static func stage(_ paths: [String]) -> [String] {
    ["add", "--"] + paths.map(statusPath)
  }

  public static func unstage(_ paths: [String]) -> [String] {
    ["reset", "--"] + paths.map(statusPath)
  }

  /// The message is NOT passed here — the caller pipes it via stdin (`-F -`) to avoid
  /// arg-length limits and shell-quoting hazards for multi-line messages.
  public static func commit() -> [String] {
    ["commit", "-F", "-"]
  }

  /// `branch` defaults to "HEAD" (not omitted) — `git push -u <remote>` alone, with no ref, fails
  /// with "no upstream branch" even on a first push; `git push -u <remote> HEAD` is the form that
  /// actually works without the caller needing to already know the current branch's name.
  public static func push(setUpstream: Bool, remote: String = "origin", branch: String? = nil) -> [String] {
    guard setUpstream else { return ["push"] }
    return ["push", "-u", remote, branch ?? "HEAD"]
  }

  /// One line per local branch: `%(HEAD)` is `*` for the checked-out ref (or the detached-HEAD
  /// display string) and a single space otherwise, tab-separated from `%(refname:short)`. Branch
  /// names cannot contain whitespace (a git ref-naming rule), so newline-delimited, tab-split
  /// parsing is unambiguous here — unlike paths, this needs no `-z`/NUL handling.
  public static func branchList() -> [String] {
    ["branch", "--list", "--format=%(HEAD)\t%(refname:short)"]
  }

  /// `switch` (not `checkout`) — unambiguous "move to an existing branch" with no path-vs-ref
  /// guessing. `--quiet`, here and for a stash: git otherwise runs a status at the end, in submodules that the check
  /// before the command (`GitSubmoduleWalk`) could not see yet. Git still prints its errors.
  public static func switchBranch(_ name: String) -> [String] {
    ["switch", "--quiet", name]
  }

  /// `startPoint` omitted branches from the current HEAD, matching `git switch -c` on its own.
  public static func createBranch(_ name: String, from startPoint: String? = nil) -> [String] {
    guard let startPoint else { return ["switch", "--quiet", "-c", name] }
    return ["switch", "--quiet", "-c", name, startPoint]
  }

  public static func fetch(remote: String = "origin") -> [String] {
    ["fetch", remote]
  }

  /// `--ff-only` is the deliberate default (not a plain merge-or-rebase pull): a diverged branch
  /// surfaces as a git error the panel can show, rather than silently creating a merge commit the
  /// user never asked for.
  public static func pull() -> [String] {
    ["pull", "--ff-only", "--no-autostash"]
  }

  /// `%H`/author/`%aI` (strict ISO 8601 author date) are fixed-shape fields that can never contain
  /// the `\u{1f}` (unit separator) delimiter; `%s` (subject) is free text and goes last so the
  /// parser can take "everything after the third delimiter" as the subject even if a subject
  /// happens to contain a stray `\u{1f}` itself. Records are NUL-terminated — a commit message can
  /// never contain a NUL byte (git's object format is NUL-terminated internally), so unlike the
  /// field delimiter this one is a hard guarantee, not just a practical one.
  ///
  /// The record terminator MUST be the literal 4-character text `%x00` (git's own pretty-format
  /// escape, which git expands into a real NUL byte when it WRITES its output) — never an actual
  /// embedded `\u{0}` in this Swift string. `Process`/`execve` arguments are C strings under the
  /// hood: an embedded NUL byte silently truncates the ARGUMENT itself at that point, so the
  /// separator would never even reach git. (Caught by `GitCommandRunnerTests` running the real
  /// binary — the two-commit log output collapsed into one mis-parsed record with an embedded
  /// newline before this was fixed.)
  public static func log(limit: Int = 50) -> [String] {
    ["log", "--pretty=format:%H\u{1f}%an\u{1f}%aI\u{1f}%s%x00", "-n", String(limit)]
  }

  /// Message is an explicit flag (`-m`), never bare `stash push <message>` — an unflagged trailing
  /// argument is a pathspec to `git stash push`, not a message.
  public static func stashPush(message: String? = nil) -> [String] {
    guard let message else { return ["stash", "push"] }
    return ["stash", "push", "-m", message]
  }

  /// Same delimiter scheme (and the same "`%x00` literal text, never an embedded `\u{0}`" rule) as
  /// `log()`: `%gd` (e.g. "stash@{0}") is fixed-shape, `%s` is free text and goes last.
  public static func stashList() -> [String] {
    ["stash", "list", "--pretty=format:%gd\u{1f}%s%x00"]
  }

  /// `reference` omitted pops the most recent stash (`stash@{0}`), matching `git stash pop` alone.
  public static func stashPop(reference: String? = nil) -> [String] {
    guard let reference else { return ["stash", "pop", "--quiet"] }
    return ["stash", "pop", "--quiet", reference]
  }

  public static func stashApply(reference: String? = nil) -> [String] {
    guard let reference else { return ["stash", "apply", "--quiet"] }
    return ["stash", "apply", "--quiet", reference]
  }

  /// `restore` (not `checkout --`) — reverts the WORKTREE only, leaving the index untouched. This
  /// is the "discard changes to a file" the panel exposes; it never touches staged content.
  public static func discardChanges(_ paths: [String]) -> [String] {
    ["restore", "--"] + paths.map(statusPath)
  }

  // MARK: - Worktrees and ref inspection
  //
  // No builder in this file may emit a force, force-create/reset-branch, or force-delete flag —
  // `GitWorktreeCommandTests` scans this file's source text and fails if one appears.

  /// Create-only: makes branch `name` at `commit` and fails if the ref already exists (the empty
  /// old value means "must not exist yet"). Unlike `worktree add -b`, success proves the branch was
  /// made by THIS call, so a later cleanup can never delete someone else's branch.
  public static func createBranchRef(_ name: String, at commit: String) -> [String] {
    ["update-ref", "refs/heads/\(name)", commit, ""]
  }

  /// Checks out the existing local `branch` at `path`. git allows a branch in only one worktree, so a
  /// worktree listed on `branch` afterwards is this checkout.
  public static func worktreeAdd(path: String, branch: String) -> [String] {
    ["worktree", "add", "--", path, branch]
  }

  /// Marks the worktree in use so `worktree remove`, `prune`, and `move` refuse it. git refuses to
  /// lock an already-locked worktree.
  public static func worktreeLock(path: String, reason: String) -> [String] {
    ["worktree", "lock", "--reason", reason, "--", path]
  }

  public static func worktreeUnlock(path: String) -> [String] {
    ["worktree", "unlock", "--", path]
  }

  public static func worktreeList() -> [String] {
    ["worktree", "list", "--porcelain", "-z"]
  }

  /// Plain remove: git itself refuses when the worktree has modified or untracked files, or is
  /// locked. (It still deletes gitignored files — callers must inspect before calling this.)
  public static func worktreeRemove(path: String) -> [String] {
    ["worktree", "remove", "--", path]
  }

  /// Prints the full commit SHA `revision` names, or exits non-zero silently when it names no
  /// commit (including HEAD in a repository with no commits yet).
  public static func verifyCommit(_ revision: String) -> [String] {
    ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(revision)^{commit}"]
  }

  public static func showToplevel() -> [String] {
    ["rev-parse", "--show-toplevel"]
  }

  /// The current directory's path relative to its worktree root (empty line at the root itself).
  public static func showPrefix() -> [String] {
    ["rev-parse", "--show-prefix"]
  }

  /// The shared `.git` directory — the same for the main worktree and every linked worktree.
  public static func gitCommonDir() -> [String] {
    ["rev-parse", "--path-format=absolute", "--git-common-dir"]
  }

  /// Exits non-zero silently when HEAD is detached.
  public static func currentBranchName() -> [String] {
    ["symbolic-ref", "--quiet", "--short", "HEAD"]
  }

  /// Exits non-zero silently when no local branch `name` exists.
  public static func branchExists(_ name: String) -> [String] {
    ["rev-parse", "--verify", "--quiet", "--end-of-options", "refs/heads/\(name)"]
  }

  /// One full ref name per line for every local branch whose name starts with `prefix`.
  public static func branchRefs(under prefix: String) -> [String] {
    ["for-each-ref", "--format=%(refname)", "refs/heads/\(prefix)"]
  }

  public static func checkRefFormat(branch: String) -> [String] {
    ["check-ref-format", "--branch", branch]
  }

  /// Compare-and-delete: git deletes the branch only if its tip is still `expectedTip`, so a branch
  /// that gained commits since it was inspected is never lost.
  public static func deleteBranch(_ name: String, ifAt expectedTip: String) -> [String] {
    ["update-ref", "-d", "refs/heads/\(name)", expectedTip]
  }

  /// Exits 0 when `ancestor` is reachable from `descendant` (a merged branch tip is an ancestor of
  /// its base), 1 when it is not, and anything else on an error. Unlike `branch -d`, this ignores
  /// upstreams: a pushed-but-unmerged branch is NOT an ancestor of its base.
  public static func isAncestor(_ ancestor: String, of descendant: String) -> [String] {
    ["merge-base", "--is-ancestor", "--end-of-options", ancestor, descendant]
  }

  /// How many commits are reachable from `tip` but not from `base` — the commits a branch has that
  /// `base` doesn't.
  public static func commitCount(from base: String, to tip: String) -> [String] {
    ["rev-list", "--count", "--end-of-options", "\(base)..\(tip)"]
  }

  /// This worktree's own git directory (`.git/worktrees/<name>` for a linked worktree), where its
  /// rebase / merge / cherry-pick / revert / bisect state files live.
  public static func gitDir() -> [String] {
    ["rev-parse", "--path-format=absolute", "--git-dir"]
  }

  public static func version() -> [String] {
    ["--version"]
  }

  /// Empty output means nothing in the worktree would be lost by removing it: no changes, no
  /// untracked files, and no gitignored files (which a plain `worktree remove` deletes silently).
  /// `--no-show-stash` keeps a user's `status.showStash=true` from adding a `# stash` header line.
  /// `core.fsmonitor=false`: a user's fsmonitor setting would otherwise start a daemon working inside
  /// the worktree — a process that then blocks its own cleanup.
  public static func ignoredAwareStatus() -> [String] {
    [noOptionalLocks, "-c", "core.fsmonitor=false", "status", "--porcelain=v2", "-z", "--no-show-stash", "--ignored=matching", "--untracked-files=all"]
  }

  /// Every tracked file with its one-letter tag (`-v`): lowercase = assume-unchanged, `S` =
  /// skip-worktree. Edits to those files never show in `status`, yet `worktree remove` deletes them.
  public static func trackedFilesWithTags() -> [String] {
    ["ls-files", "-v", "-z"]
  }

  /// Every tracked file with its mode (`-s`): mode 160000 is a gitlink — a submodule.
  public static func trackedFilesWithModes() -> [String] {
    ["ls-files", "-s", "-z"]
  }

  /// Every commit this worktree's HEAD has pointed at, newest first (its per-worktree reflog).
  public static func headReflog() -> [String] {
    ["reflog", "show", "--format=%H", "HEAD", "--"]
  }

  /// Up to `limit` commits reachable from the revisions piped on stdin (one per line; `^<sha>`
  /// excludes) that no branch, tag, or remote-tracking ref reaches — commits only a reflog
  /// remembers. Revisions go on stdin, never as arguments: a reflog can hold thousands. Stdin
  /// revisions are read as given (git 2.55 treats them the same whether `--stdin` comes before or
  /// after `--not`). `ignoringBranch`: that branch doesn't count as a ref (what deleting it would
  /// lose). Missing objects are skipped.
  public static func commitsOnNoRef(limit: Int, ignoringBranch: String? = nil) -> [String] {
    ["rev-list", "--stdin", "--ignore-missing", "-n", String(limit), "--not"]
      + (ignoringBranch.map { ["--exclude=\($0)"] } ?? []) + ["--branches", "--tags", "--remotes"]
  }

  /// Every commit local branch `name` has pointed at (its own reflog, shared by all worktrees).
  public static func branchReflog(_ name: String) -> [String] {
    ["reflog", "show", "--format=%H", "refs/heads/\(name)", "--"]
  }

  /// Absolute path of `name` inside the git directory of the worktree it runs in (e.g. "index").
  public static func gitPath(_ name: String) -> [String] {
    ["rev-parse", "--path-format=absolute", "--git-path", name]
  }

  /// Tracked files missing from the worktree — evidence that something deleted files there.
  public static func deletedTrackedFiles() -> [String] {
    ["ls-files", "--deleted", "-z"]
  }

  /// Refs private to the worktree the command runs in (`refs/worktree/…`).
  public static func worktreeOnlyRefs() -> [String] {
    ["for-each-ref", "--format=%(refname)", "refs/worktree/"]
  }

  /// Prints "true" or "false".
  public static func isBareRepository() -> [String] {
    ["rev-parse", "--is-bare-repository"]
  }

  /// The absolute path of the current repository's own Git folder (for a bare repository, the
  /// repository itself).
  public static func absoluteGitDir() -> [String] {
    ["rev-parse", "--absolute-git-dir"]
  }

  /// The superproject's worktree path when the current repository is a submodule; an empty line
  /// otherwise.
  public static func showSuperprojectWorkingTree() -> [String] {
    ["rev-parse", "--show-superproject-working-tree"]
  }

  /// Exits non-zero when `path` (relative to the repository root) is not in `commit`'s tree.
  public static func pathExists(_ path: String, inCommit commit: String) -> [String] {
    ["cat-file", "-e", "\(commit):\(path)"]
  }
}
