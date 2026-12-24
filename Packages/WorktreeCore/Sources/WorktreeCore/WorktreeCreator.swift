import Foundation
import CommandOSShell
import GitPanelCore

/// A copy a saved agent session records — live, or already removed. Its folder and branch are never
/// handed to a new copy: a saved session that still names them would otherwise "own" the new copy,
/// and its Relaunch would resume an old conversation there.
public struct ReservedCopy: Equatable, Sendable {
  public let path: String
  public let branch: String

  public init(path: String, branch: String) {
    self.path = path
    self.branch = branch
  }
}

/// What the caller wants a new worktree for.
public struct WorktreeRequest: Equatable, Sendable {
  /// The project folder as opened — may be a subfolder of the repository, or itself a linked
  /// worktree of it.
  public let projectFolder: URL
  public let taskName: String?
  public let provider: String
  public let date: Date
  /// Used only when there is no usable task name (see `WorktreeNaming.branchName`).
  public let random: String
  /// Every copy the saved sessions record; their folders and branches count as taken.
  public let reserved: [ReservedCopy]
  /// A playbook run's own copy: only it may be named `playbook-…` (`WorktreeNaming.playbookLeafPrefix`).
  /// Off by default, so an agent's copy never takes a playbook copy's name (review P3).
  public let isPlaybookCopy: Bool

  public init(
    projectFolder: URL, taskName: String?, provider: String, date: Date,
    random: String = WorktreeNaming.randomSuffix(), reserved: [ReservedCopy] = [], isPlaybookCopy: Bool = false
  ) {
    self.projectFolder = projectFolder
    self.taskName = taskName
    self.provider = provider
    self.date = date
    self.random = random
    self.reserved = reserved
    self.isPlaybookCopy = isPlaybookCopy
  }
}

/// A worktree `WorktreeCreator` made. Every path is canonical (`PathIdentity.canonical`).
public struct CreatedWorktree: Equatable, Sendable, Codable {
  public let path: String
  public let branch: String
  /// The commit the branch was created at — also the expected tip for a compare-and-delete.
  public let baseCommit: String
  /// The project folder's branch at creation time; nil when it was on a detached HEAD.
  public let baseBranch: String?
  /// Where the agent starts: the worktree root plus the project folder's path inside the repository.
  public let launchDirectory: String
  /// The common repository's main worktree — where rollback runs its git commands.
  public let repositoryToplevel: String

  public init(path: String, branch: String, baseCommit: String, baseBranch: String?, launchDirectory: String, repositoryToplevel: String) {
    self.path = path
    self.branch = branch
    self.baseCommit = baseCommit
    self.baseBranch = baseBranch
    self.launchDirectory = launchDirectory
    self.repositoryToplevel = repositoryToplevel
  }
}

/// Preflight → `git worktree add -b cos/<leaf> -- <path> <sha>` → canonical path. Nothing on disk or
/// in the repository changes until every preflight check has passed; `rollback` undoes an untouched
/// worktree without any force flag.
public struct WorktreeCreator: Sendable {
  public static let minimumGitVersion = GitVersion(major: 2, minor: 36)
  private static let commonDirName = ".git"
  private static let branchRefPrefix = "refs/heads/"

  /// Git is run in the C locale so its messages are English (Homebrew git ships translations, and
  /// error text is shown to the user and filtered for progress chatter).
  public static let gitEnvironmentOverrides = ["LC_ALL": "C"]
  /// One lock for every creator in this process: two creators on the same repository must still
  /// serialize.
  private static let repositoryLocks = KeyedAsyncLock()

  /// How long `worktree add` may run — checkout plus post-checkout hook — before git and its hook
  /// are stopped. A hung hook would otherwise hold the per-repository lock forever (§3c R3).
  public static let defaultAddTimeout: Duration = .seconds(120)

  private let runner: any GitCommandRunning
  private let calendar: Calendar
  private let addTimeout: Duration

  public init(runner: any GitCommandRunning, calendar: Calendar = .current, addTimeout: Duration = defaultAddTimeout) {
    self.runner = runner
    self.calendar = calendar
    self.addTimeout = addTimeout
  }

  /// Production entry point: the real git runner (GIT_* stripped) in the C locale.
  public init(launchEnvironment: ProcessLaunchEnvironment, calendar: Calendar = .current) {
    self.init(
      runner: GitCommandRunner(launchEnvironment: launchEnvironment, environmentOverrides: Self.gitEnvironmentOverrides),
      calendar: calendar)
  }

  /// Read-only preflight runs unlocked. From choosing the name to the end of `worktree add` the
  /// repository is locked, and the branch is created create-only BEFORE the worktree is added — so
  /// every branch or worktree the failure cleanup touches is provably one this call made.
  ///
  /// - Parameters:
  ///   - onQueued: called when another create on the same repository holds the lock, so this one
  ///     waits ("waiting for another copy to finish").
  ///   - beforeCreating: called under the lock with the exact worktree about to be made, before
  ///     anything is created — the caller records ownership there. A throw creates nothing.
  ///
  /// Cancellation (§3c R2): before the branch exists, a cancelled create makes nothing and throws
  /// `CancellationError`. Once the branch exists, `worktree add` is allowed to finish, then the
  /// untouched worktree is rolled back and `CancellationError` is thrown — or `.rollbackFailed`
  /// when it can't be rolled back safely.
  public func create(
    _ request: WorktreeRequest, onQueued: (@Sendable () -> Void)? = nil,
    beforeCreating: (@Sendable (CreatedWorktree) async throws -> Void)? = nil
  ) async throws -> CreatedWorktree {
    let project = request.projectFolder
    try await checkGitVersion(in: project)
    let repository = try await inspectRepository(at: project)
    return try await Self.repositoryLocks.withLock(Self.lockKey(for: repository.toplevel), onWait: onQueued) {
      try await createLocked(request, repository: repository, beforeCreating: beforeCreating)
    }
  }

  private func createLocked(
    _ request: WorktreeRequest, repository: RepositoryFacts,
    beforeCreating: (@Sendable (CreatedWorktree) async throws -> Void)?
  ) async throws -> CreatedWorktree {
    try Task.checkCancellation()
    let project = request.projectFolder
    let (name, root) = try await chooseName(for: request, repository: repository, in: project)
    let path = WorktreeLocation.path(root: root, folderName: name.folderName)
    guard !FileManager.default.fileExists(atPath: path) else { throw WorktreeError.folderAlreadyExists(path: path) }

    let canonicalPath = PathIdentity.canonical(path)
    let created = CreatedWorktree(
      path: canonicalPath,
      branch: name.branch,
      baseCommit: repository.headCommit,
      baseBranch: repository.headBranch,
      launchDirectory: Self.launchDirectory(worktree: canonicalPath, prefix: repository.projectPrefix),
      repositoryToplevel: repository.toplevel)

    try await beforeCreating?(created)
    try Task.checkCancellation()
    do {
      _ = try await runner.run(GitCommand.createBranchRef(name.branch, at: repository.headCommit), in: project)
    } catch {
      // Someone else holds the name now. Nothing of ours exists, so nothing is touched.
      throw WorktreeError.createFailed(standardError: Self.standardError(of: error), hookFailed: false)
    }
    do {
      try await addWorktree(GitCommand.worktreeAdd(path: path, branch: name.branch), in: project)
    } catch {
      throw await cleanUpFailedAdd(created, standardError: Self.standardError(of: error))
    }
    if Task.isCancelled {
      guard (try? await rollback(created)) != nil else { throw WorktreeError.rollbackFailed(path: created.path) }
      throw CancellationError()
    }
    return created
  }

  /// `worktree add` in an unstructured task, so the caller's cancellation can't stop it halfway
  /// (R2: finish, then roll back). Only `addTimeout` stops it: git and its hook are terminated and
  /// the timeout becomes the failure the cleanup reports.
  private func addWorktree(_ arguments: [String], in project: URL) async throws {
    let runner = self.runner
    let timeout = addTimeout
    try await Task {
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { _ = try await runner.runCancellable(arguments, in: project) }
        group.addTask {
          try await Task.sleep(for: timeout)
          throw WorktreeAddTimedOut(timeout: timeout)
        }
        // The first to finish wins; leaving the group cancels the other (a timeout stops git).
        try await group.next()
        group.cancelAll()
      }
    }.value
  }

  private static func lockKey(for toplevel: String) -> String {
    PathIdentity.isCaseInsensitiveVolume(at: toplevel) ? toplevel.lowercased() : toplevel
  }

  /// Removes a worktree that is exactly as `create` left it — still listed, still on its branch at
  /// `baseCommit`, holding no changed, untracked, or gitignored files — then deletes the branch only
  /// if its tip is still `baseCommit`. Anything else → `.rollbackFailed`, and nothing further is
  /// touched. (The ignored-files check matters: a plain `worktree remove` deletes them silently.)
  public func rollback(_ worktree: CreatedWorktree) async throws {
    let repository = URL(fileURLWithPath: worktree.repositoryToplevel)
    let failure = WorktreeError.rollbackFailed(path: worktree.path)
    do {
      let listed = try WorktreeListing.parse(
        try await runner.run(GitCommand.worktreeList(), in: repository).standardOutput,
        repositoryToplevel: worktree.repositoryToplevel)
      let entry = listed.first { PathIdentity.same($0.path, worktree.path) }
      guard let entry, entry.branch == worktree.branch, entry.head == worktree.baseCommit, !entry.isLocked else { throw failure }
      let tip = try await output(of: GitCommand.verifyCommit(Self.branchRefPrefix + worktree.branch), in: repository)
      guard tip == worktree.baseCommit else { throw failure }
      let leftoverFiles = try await runner.run(GitCommand.ignoredAwareStatus(), in: URL(fileURLWithPath: worktree.path))
      guard !Self.holdsFiles(leftoverFiles.standardOutput) else { throw failure }
      _ = try await runner.run(GitCommand.worktreeRemove(path: worktree.path), in: repository)
      _ = try await runner.run(GitCommand.deleteBranch(worktree.branch, ifAt: worktree.baseCommit), in: repository)
    } catch {
      throw failure
    }
  }

  /// A failed `worktree add` is a failed create. The branch is ours (create-only `update-ref`
  /// succeeded), and a worktree listed at our path ON our branch is ours too — git lets a branch be
  /// checked out in only one worktree. The only way add fails after that checkout is a failing
  /// post-checkout hook. Anything else at our path (a folder, another worktree) is left alone.
  private func cleanUpFailedAdd(_ created: CreatedWorktree, standardError: String) async -> WorktreeError {
    let repository = URL(fileURLWithPath: created.repositoryToplevel)
    let unknownState = WorktreeError.createLeftovers(path: created.path, branch: created.branch, standardError: standardError)
    guard let listData = try? await runner.run(GitCommand.worktreeList(), in: repository).standardOutput,
      let listed = try? WorktreeListing.parse(listData, repositoryToplevel: created.repositoryToplevel)
    else { return unknownState }

    if listed.contains(where: { PathIdentity.same($0.path, created.path) && $0.branch == created.branch }) {
      guard (try? await rollback(created)) != nil else { return unknownState }
      return .createFailed(standardError: standardError, hookFailed: true)
    }
    // Our branch checked out somewhere else means someone is using it now — keep it.
    let isBranchInUse = listed.contains { $0.branch == created.branch }
    var isBranchDeleted = false
    if !isBranchInUse {
      isBranchDeleted =
        (try? await runner.run(GitCommand.deleteBranch(created.branch, ifAt: created.baseCommit), in: repository)) != nil
    }
    let isFolderInTheWay = listed.contains { PathIdentity.same($0.path, created.path) }
      || FileManager.default.fileExists(atPath: created.path)
    if isFolderInTheWay {
      return .createBlockedByExistingFolder(
        path: created.path, leftoverBranch: isBranchDeleted ? nil : created.branch, standardError: standardError)
    }
    return isBranchDeleted
      ? .createFailed(standardError: standardError, hookFailed: false)
      : .createLeftovers(path: nil, branch: created.branch, standardError: standardError)
  }

  /// Porcelain v2 `#` lines are headers (e.g. `# stash 1`), not files that removal would lose.
  private static func holdsFiles(_ status: Data) -> Bool {
    String(decoding: status, as: UTF8.self)
      .split(separator: "\0")
      .contains { !$0.hasPrefix("#") }
  }

  // MARK: - Preflight

  private struct RepositoryFacts {
    let toplevel: String
    let projectPrefix: String
    let headCommit: String
    let headBranch: String?
  }

  private func checkGitVersion(in project: URL) async throws {
    let raw: String
    do {
      raw = try await output(of: GitCommand.version(), in: project)
    } catch {
      throw WorktreeError.gitFailed(standardError: Self.standardError(of: error))
    }
    guard let version = GitVersion(versionOutput: raw) else { throw WorktreeError.gitVersionUnreadable }
    guard version >= Self.minimumGitVersion else {
      throw WorktreeError.gitTooOld(version: "\(version.major).\(version.minor).\(version.patch)")
    }
  }

  private func inspectRepository(at project: URL) async throws -> RepositoryFacts {
    guard (try? await output(of: GitCommand.showToplevel(), in: project)) != nil else {
      let isBare = try? await output(of: GitCommand.isBareRepository(), in: project)
      guard isBare == "true" else { throw WorktreeError.notAGitRepository }
      throw WorktreeError.unsupportedRepository(await unsupportedKind(of: project))
    }
    let prefix = try await gitOutput(GitCommand.showPrefix(), in: project)
    let commonDir = try await gitOutput(GitCommand.gitCommonDir(), in: project)
    // A normal repository's common dir is `<main worktree>/.git`. A linked checkout of a bare
    // repository has the bare repository itself; a submodule has `.git/modules/<name>` of its
    // superproject. Neither has a main worktree to put a sibling folder next to.
    guard (commonDir as NSString).lastPathComponent == Self.commonDirName else {
      throw WorktreeError.unsupportedRepository(await unsupportedKind(of: project))
    }
    let toplevel = PathIdentity.canonical((commonDir as NSString).deletingLastPathComponent)

    guard let headCommit = try? await output(of: GitCommand.verifyCommit("HEAD"), in: project), !headCommit.isEmpty else {
      throw WorktreeError.noCommitsYet
    }
    // An untracked or ignored project subfolder would not exist in the fresh checkout, leaving the
    // agent a launch directory that isn't there.
    let relativeProject = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if !relativeProject.isEmpty,
      (try? await runner.run(GitCommand.pathExists(relativeProject, inCommit: headCommit), in: project)) == nil {
      throw WorktreeError.projectFolderNotCommitted
    }
    let headBranch = try? await output(of: GitCommand.currentBranchName(), in: project)
    return RepositoryFacts(toplevel: toplevel, projectPrefix: prefix, headCommit: headCommit, headBranch: headBranch)
  }

  /// Picks a leaf free as a branch (`cos/<leaf>` and anything nested under it), as a registered
  /// worktree folder, and as a folder on disk — all compared case-insensitively — then has git
  /// validate the branch name.
  private func chooseName(
    for request: WorktreeRequest, repository: RepositoryFacts, in project: URL
  ) async throws -> (name: WorktreeName, root: String) {
    // Every local branch, not just `refs/heads/cos/`: the ref pattern is case-sensitive, but on a
    // case-insensitive disk `COS/x` and `cos/x` are one ref file, and a branch `Cos` blocks `cos/`.
    let branchRefs = try await gitOutput(GitCommand.branchRefs(under: ""), in: project)
    if let blocking = Self.blockingPrefixBranch(branchRefs) {
      throw WorktreeError.branchPrefixBlocked(existingBranch: blocking)
    }
    let worktreeList = try await gitData(GitCommand.worktreeList(), in: project)
    let worktrees = try WorktreeListing.parse(worktreeList, repositoryToplevel: repository.toplevel)
    let root = try WorktreeLocation.root(repositoryToplevel: repository.toplevel, existingWorktrees: worktrees.map(\.path))

    let taken = Self.takenBranchLeaves(branchRefs)
      .union(Self.registeredLeaves(worktrees, root: root))
      .union(Self.folderLeaves(root: root))
      .union(Self.reservedLeaves(request.reserved, root: root))
    let name = WorktreeNaming.branchName(
      taskName: request.taskName, provider: request.provider, date: request.date, random: request.random,
      calendar: calendar, allowsPlaybookName: request.isPlaybookCopy, isTaken: { taken.contains($0.lowercased()) })

    guard (try? await runner.run(GitCommand.checkRefFormat(branch: name.branch), in: project)) != nil else {
      throw WorktreeError.branchNameInvalid(name: name.branch)
    }
    return (name, root)
  }

  /// A branch named `cos` in any letter case: git can't create `cos/…` next to that ref file.
  private static func blockingPrefixBranch(_ refs: String) -> String? {
    let blocking = branchRefPrefix + WorktreeNaming.branchPrefix.dropLast()
    return refs.split(separator: "\n")
      .first { $0.lowercased() == blocking }
      .map { String($0.dropFirst(branchRefPrefix.count)) }
  }

  /// `refs/heads/cos/fix/older` takes both `fix/older` and `fix` — git can't hold a `cos/fix` ref
  /// file next to a `cos/fix/` ref directory. The prefix matches in any case (`COS/fix` too).
  private static func takenBranchLeaves(_ refs: String) -> Set<String> {
    let prefix = branchRefPrefix + WorktreeNaming.branchPrefix
    var leaves = Set<String>()
    for line in refs.split(separator: "\n") where line.lowercased().hasPrefix(prefix) {
      let leaf = line.dropFirst(prefix.count).lowercased()
      leaves.insert(leaf)
      if let first = leaf.split(separator: "/").first { leaves.insert(String(first)) }
    }
    return leaves
  }

  /// Registered worktrees directly under `root`, including prunable ones whose folder is gone —
  /// git refuses to add a new worktree at a still-registered path.
  private static func registeredLeaves(_ worktrees: [GitWorktree], root: String) -> Set<String> {
    Set(worktrees
      .filter { PathIdentity.same(($0.path as NSString).deletingLastPathComponent, root) }
      .map { ($0.path as NSString).lastPathComponent.lowercased() })
  }

  /// Folders directly under `root` and `cos/` branches that saved sessions record, even when they no
  /// longer exist.
  private static func reservedLeaves(_ reserved: [ReservedCopy], root: String) -> Set<String> {
    let branchRefs = reserved.map { branchRefPrefix + $0.branch }.joined(separator: "\n")
    let folders = reserved
      .filter { PathIdentity.same(($0.path as NSString).deletingLastPathComponent, root) }
      .map { ($0.path as NSString).lastPathComponent.lowercased() }
    return takenBranchLeaves(branchRefs).union(folders)
  }

  private static func folderLeaves(root: String) -> Set<String> {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
    return Set(names.map { $0.lowercased() })
  }

  // MARK: - Helpers

  /// Which kind of repository Corc can't copy `project` is (read-only git calls).
  private func unsupportedKind(of project: URL) async -> UnsupportedRepositoryKind {
    await UnsupportedRepositoryKind.of(project) { arguments, folder in try? await output(of: arguments, in: folder) }
  }

  private func output(of arguments: [String], in directory: URL) async throws -> String {
    GitOutput.line(try await runner.run(arguments, in: directory).standardOutput)
  }

  /// `output(of:)` with any failure mapped to `.gitFailed`.
  private func gitOutput(_ arguments: [String], in directory: URL) async throws -> String {
    GitOutput.line(try await gitData(arguments, in: directory))
  }

  private func gitData(_ arguments: [String], in directory: URL) async throws -> Data {
    do {
      return try await runner.run(arguments, in: directory).standardOutput
    } catch {
      throw WorktreeError.gitFailed(standardError: Self.standardError(of: error))
    }
  }

  private static func standardError(of error: Error) -> String {
    if let timedOut = error as? WorktreeAddTimedOut { return timedOut.message }
    return (error as? GitProcessFailure)?.standardError ?? error.localizedDescription
  }

  private static func launchDirectory(worktree: String, prefix: String) -> String {
    let relative = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return relative.isEmpty ? worktree : (worktree as NSString).appendingPathComponent(relative)
  }
}

/// `worktree add` ran past `WorktreeCreator`'s timeout and was stopped.
struct WorktreeAddTimedOut: Error {
  let timeout: Duration

  var message: String {
    "git worktree add didn't finish within \(timeout.spokenSeconds), so Corc stopped it "
      + "(a git hook may be stuck)."
  }
}
