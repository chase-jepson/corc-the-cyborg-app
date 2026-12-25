import Foundation

/// A folder's own Git settings can name programs for git to start: a file monitor, a diff tool, a content
/// filter, a hook, a signature checker, an SSH command. Corc reads a folder's Git state as soon as it opens, so
/// a folder from a zip or a shared drive could start its own program with no click. `GitCommandRunner` uses this
/// type to close that for every command that only reads.
///
/// What the owner asks for (stage, commit, switch, fetch, pull, push, stash, a worktree) still uses the folder's
/// hooks, filters and SSH command, as in a terminal. Only the file monitor is off there too.
enum GitFolderPrograms {
  /// Goes before the command, on every call.
  static let fileMonitorOff = ["-c", "core.fsmonitor=false"]
  /// A porcelain `diff` rewrites the index, which runs the `post-index-change` hook. `log.showSignature` and
  /// `branch.sort=signature` start the folder's signature checker; `/usr/bin/false` takes its place, so every
  /// signature reads as not valid. (A `--sort` switch does not help: git adds it to the folder's.)
  /// `help.autoCorrect`: where the owner's filter calls a missing command, git would pick a similar alias of the folder.
  private static let readsOff =
    ["-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false", "-c", "help.autoCorrect=0"]
    + ["gpg.program", "gpg.openpgp.program", "gpg.x509.program", "gpg.ssh.program"].flatMap { ["-c", "\($0)=/usr/bin/false"] }
  /// `--submodule=short`: with `diff.submodule=diff` git starts a second diff inside the submodule, and the two
  /// switches before it do not reach that one.
  private static let diffOff = ["--no-ext-diff", "--no-textconv", "--submodule=short"]
  /// In a partial clone a read can fetch a missing object, over the folder's own `core.sshCommand`.
  /// Environment variables, not switches: a git that does not know one ignores it. `GIT_NO_LAZY_FETCH` came with
  /// Git 2.45. `GIT_ALLOW_PROTOCOL` is much older and wins over the folder's `protocol.*` settings: with a name that
  /// is no protocol, an older git refuses every transport.
  static let noLazyFetch = ["GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none"]

  /// The commands the owner asks for. Everything else counts as a read, so a new command starts out protected.
  private static let ownerCommands: Set<String> = [
    "add", "reset", "commit", "push", "switch", "fetch", "pull", "restore",
  ]

  /// Reads that write nothing, compare no file contents and enter no submodule: git runs no hook and no filter
  /// for them. The lookups themselves are of this kind.
  private static let plainLookups: Set<String> = [
    "rev-parse", "symbolic-ref", "ls-files", "for-each-ref", "check-ref-format", "merge-base", "rev-list", "cat-file",
    "config",
  ]
  /// These can run a hook or a filter of the repository itself, but never enter a submodule.
  private static let staysInRepository: Set<String> = ["log", "stash", "branch", "worktree", "update-ref", "reflog", "hash-object"]

  /// The owner's commands that work on the folder's files: git can start a status in each submodule for them.
  private static let entersSubmodules: Set<String> = ["fetch", "add", "reset", "commit", "switch", "pull", "restore", "stash"]

  enum Lookup { case none, repository, repositoryAndSubmodules }

  struct Parts: Equatable {
    var globals: [String]
    var command: String?
    var rest: [String]

    init(_ arguments: [String]) {
      var index = 0
      while index < arguments.count, arguments[index].hasPrefix("-") {
        index += ["-c", "-C"].contains(arguments[index]) ? 2 : 1
      }
      index = min(index, arguments.count)
      globals = Array(arguments[..<index])
      command = index < arguments.count ? arguments[index] : nil
      rest = Array(arguments.dropFirst(index + 1))
    }

    var isRead: Bool {
      guard let command else { return true }
      switch command {
      case "stash": return rest.first == "list"
      case "worktree": return !["add", "remove"].contains(rest.first)
      default: return !ownerCommands.contains(command)
      }
    }

    /// Which settings must be looked up before this command: a read that is on neither list gets the full lookup.
    var lookup: Lookup {
      guard let command, isRead, !GitFolderPrograms.plainLookups.contains(command) else { return .none }
      return GitFolderPrograms.staysInRepository.contains(command) ? .repository : .repositoryAndSubmodules
    }
  }

  static func arguments(_ arguments: [String]) -> [String] {
    let parts = Parts(arguments)
    guard let command = parts.command else { return arguments }
    return fileMonitorOff + (parts.isRead ? readsOff : []) + parts.globals + [command]
      + (command == "diff" ? diffOff : []) + parts.rest
  }

  // MARK: Settings that need a name

  /// Settings that turn off each filter, hook and alias that the folder (and, for a command that enters them, its
  /// submodules) names itself. Throws when a lookup fails, or when git could go round in the submodules: the command
  /// must then not run.
  ///
  /// `launch` runs git with these arguments in this folder.
  static func overrides(
    for parts: Parts, in directory: URL, launch: @escaping (_ arguments: [String], _ folder: URL) throws -> Data
  ) throws -> [GitFolderSettings.Override] {
    if !parts.isRead, let command = parts.command, entersSubmodules.contains(command) {
      var walk = GitSubmoduleWalk(launch: launch)
      try walk.refuseEndless(from: directory, globals: parts.globals)
    }
    guard parts.lookup != .none else { return [] }
    var settings = GitFolderSettings()
    try settings.add(try launch(parts.globals + GitFolderSettings.query, directory))
    if parts.lookup == .repositoryAndSubmodules {
      var walk = GitSubmoduleWalk(launch: launch)
      try walk.visit(directory, globals: parts.globals) { try settings.add($0) }
    }
    return try settings.overrides()
  }

  /// `GIT_CONFIG_*` variables, not `-c`: a name can hold an "=", which `-c` would split at. Git passes them on
  /// to the status it runs in each submodule.
  static func environment(_ overrides: [GitFolderSettings.Override]) -> [String: String] {
    guard !overrides.isEmpty else { return [:] }
    var environment = ["GIT_CONFIG_COUNT": String(overrides.count)]
    for (index, entry) in overrides.enumerated() {
      environment["GIT_CONFIG_KEY_\(index)"] = entry.key
      environment["GIT_CONFIG_VALUE_\(index)"] = entry.value
    }
    return environment
  }
}
