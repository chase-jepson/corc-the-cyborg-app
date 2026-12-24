import Foundation
import FileWorkspaceCore
import GitPanelCore
import WorktreeCore

/// A file preview cap so a huge or binary untracked file can't hang the panel rendering a giant
/// synthetic diff — 512 KB is generous for anything a "new file" diff view is actually useful for.
private let untrackedPreviewByteLimit = 512 * 1024

/// Drives the git panel for one folder — the project's, or an agent's copy of it (`directory`): fetches status, groups it into sections, loads a selected
/// file's diff, and runs stage/unstage/commit/push — all through `GitCommandRunning`, off the main
/// actor per call (the runner itself hops to `Task.detached`), with results published back here.
///
/// Auto-refresh (headed-QA finding: the panel showed stale status after a commit made from a
/// terminal outside the app): `start()` begins an FSEvents watch on `directory` — mirroring
/// `FileWorkspaceViewModel`'s own watcher — and routes every change through `GitAutoRefreshCoalescer`
/// so a burst of writes (a commit touches `.git/index`, `HEAD`, a ref, and the worktree at once)
/// collapses into one `git status` call. `refreshStatus()` never touches `commitMessage`, so an
/// auto-refresh — from the watcher, from `scenePhase` going active, or from the panel appearing —
/// can never clobber a commit message the user is mid-typing.
@MainActor
@Observable
final class GitPanelViewModel {
  /// Where every git call of the panel runs: the project folder, or an agent's copy of it.
  let directory: URL
  private let runner: GitCommandRunning
  /// Locale-proof checks: no repository, a HEAD with no commit yet.
  private let probe: GitRepositoryProbe
  private let watcher: any FileSystemWatching = FSEventsWatcher()
  private var watchToken: (any FileSystemWatchToken)?
  /// In an agent's copy: the watch on its private git folder (see `start()`).
  private var gitDirectoryWatchToken: (any FileSystemWatchToken)?
  private let autoRefreshCoalescer = GitAutoRefreshCoalescer()

  private(set) var branch = GitBranchStatus()
  private(set) var sections = GitPanelSections(staged: [], unstaged: [], untracked: [], conflicted: [])
  private(set) var selectedDiff: FileDiff?
  private(set) var branches: [GitBranch] = []
  /// Branch → folder of another copy that has it checked out; git refuses to switch to these.
  private(set) var branchesInOtherCopies: [String: String] = [:]
  private(set) var log: [GitLogEntry] = []
  private(set) var stashes: [GitStashEntry] = []
  private(set) var isRefreshing = false
  private(set) var isBusy = false
  /// A failed action stays until dismissed or until it succeeds; a failed load clears when it next
  /// works — never on an unrelated refresh (`GitPanelErrors`).
  private(set) var errors = GitPanelErrors()
  var errorMessage: String? { errors.message }
  /// The folder is gone (deleted or moved): the panel shows a plain notice instead of git's state.
  private(set) var isDirectoryMissing = false
  /// The folder is in no Git repository: the panel says so instead of git's state.
  private(set) var isNotARepository = false
  /// The last `git status` succeeded, so `sections` is this folder's state — false before the first
  /// load and after a failed one (a folder git cannot read also has empty sections).
  private(set) var hasLoadedStatus = false
  /// The last `git log` succeeded, so `log` is this folder's history — false before the first load
  /// and after a failed one.
  private(set) var hasLoadedLog = false

  /// "No Changes": the status load succeeded and every section is empty. Only status says whether
  /// the tree is clean — a failed history or diff load does not hide it.
  var isShowingCleanTree: Bool {
    hasLoadedStatus && !errors.hasFailed(.status) && sections.isClean
  }

  /// "No Commits": the same rule as "No Changes", for the history (`GitHistoryEmptyState`).
  var isShowingNoCommits: Bool {
    GitHistoryEmptyState.showsNoCommits(log: log, hasLoadedLog: hasLoadedLog, errors: errors)
  }

  func dismissError() {
    errors.dismiss()
  }

  var selection: GitFileSelection? {
    didSet {
      // The last file's diff error says nothing about this one.
      errors.clear(.diff)
      let ticket = diffLoads.begin()
      Task { [selection] in await loadDiff(of: selection, ticket: ticket) }
    }
  }
  /// Only the newest selection's diff load may show its result (`LatestLoad`).
  @ObservationIgnored private var diffLoads = LatestLoad()

  var commitMessage: String = "" {
    didSet { onCommitMessageChange?(commitMessage) }
  }
  /// Keeps the draft outside this view model (`GitPanelFocus`), which is rebuilt per folder.
  @ObservationIgnored var onCommitMessageChange: ((String) -> Void)?
  /// `git status` failed — e.g. the folder shown was removed. The owner re-checks the folder list.
  @ObservationIgnored var onRefreshFailed: (() -> Void)?
  var canCommit: Bool {
    !sections.staged.isEmpty && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  init(directory: URL, runner: GitCommandRunning, probe: GitRepositoryProbe) {
    self.directory = directory
    self.runner = runner
    self.probe = probe
  }

  /// Begins auto-refresh: an FSEvents watch on `directory` (working tree + `.git`), debounced
  /// through `autoRefreshCoalescer`. Call once per view-model lifetime, paired with `stop()` on
  /// teardown — mirrors `FileWorkspaceViewModel.start()`/`stop()`.
  ///
  /// In an agent's copy (a linked worktree) its index and HEAD live outside `directory`, in
  /// `<main>/.git/worktrees/<name>` — watched too, so a commit made in the copy refreshes the panel.
  func start() {
    watchToken = watcher.watch(directory) { [weak self] _ in
      Task { @MainActor in self?.signalExternalChange() }
    }
    if let gitDirectory = LinkedGitDirectory.find(from: directory.path) {
      gitDirectoryWatchToken = watcher.watch(URL(fileURLWithPath: gitDirectory, isDirectory: true)) { [weak self] _ in
        Task { @MainActor in self?.signalExternalChange() }
      }
    }
  }

  func stop() {
    watchToken?.stop()
    watchToken = nil
    gitDirectoryWatchToken?.stop()
    gitDirectoryWatchToken = nil
  }

  /// Routes one external-change signal (an FSEvents callback, the scene becoming active, or the
  /// panel appearing) through the coalescer so a burst collapses into a single `refreshStatus()`.
  func signalExternalChange() {
    Task { [autoRefreshCoalescer, weak self] in
      await autoRefreshCoalescer.signalChange { [weak self] in
        await self?.refreshStatus()
      }
    }
  }

  func refreshStatus() async {
    isRefreshing = true
    defer { isRefreshing = false }
    do {
      let result = try await runner.run(GitCommand.status(), in: directory)
      let snapshot = GitStatusParser.parse(result.standardOutput)
      branch = snapshot.branch
      sections = GitPanelSections.build(from: snapshot)
      errors.loadSucceeded(.status)
      isDirectoryMissing = false
      isNotARepository = false
      // `--branch` always prints a `# branch.oid` line: empty output was lost, not a clean tree.
      hasLoadedStatus = !result.standardOutput.isEmpty
    } catch {
      isDirectoryMissing = !GitPanelErrorText.isDirectory(directory.path)
      let isOutsideAnyRepository = isDirectoryMissing ? false : await probe.isOutsideAnyRepository(directory)
      isNotARepository = isOutsideAnyRepository
      if isNotARepository {
        errors.loadSucceeded(.status)
      } else {
        errors.loadFailed(.status, message: message(for: error))
      }
      hasLoadedStatus = false
      onRefreshFailed?()
    }
  }

  /// Shows `selection`'s diff, or why it failed — unless Chase selected another file while it loaded.
  /// Then the result belongs to a file no longer selected and is dropped, diff or error (review
  /// 2026-09-30: a slow diff for A failed after B was selected, posted A's error and blanked B's diff).
  private func loadDiff(of selection: GitFileSelection?, ticket: LatestLoad.Ticket) async {
    let outcome: Result<FileDiff?, any Error>
    switch selection {
    case nil:
      outcome = .success(nil)
    case .tracked(let path, let staged):
      do {
        let result = try await runner.run(GitCommand.diff(path: path, staged: staged), in: directory)
        let text = String(data: result.standardOutput, encoding: .utf8) ?? ""
        outcome = .success(GitDiffParser.parse(text).first)
      } catch {
        outcome = .failure(error)
      }
    case .untracked(let path):
      outcome = .success(Self.loadUntrackedDiff(path: path, projectURL: directory))
    }
    guard diffLoads.isLatest(ticket) else { return }
    switch outcome {
    case .success(let diff):
      selectedDiff = diff
      errors.loadSucceeded(.diff)
    case .failure(let error):
      selectedDiff = nil
      errors.loadFailed(.diff, message: message(for: error))
    }
  }

  private static func loadUntrackedDiff(path: String, projectURL: URL) -> FileDiff {
    let fileURL = projectURL.appendingPathComponent(path)
    guard let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]),
          data.count <= untrackedPreviewByteLimit,
          let text = String(data: data, encoding: .utf8)
    else {
      return FileDiff(oldPath: nil, newPath: path, changeType: .added, isBinary: true)
    }
    return UntrackedFileDiff.build(path: path, content: text)
  }

  func stage(_ paths: [String]) async {
    await runAndRefresh(GitCommand.stage(paths), action: .stage)
  }

  func unstage(_ paths: [String]) async {
    await runAndRefresh(GitCommand.unstage(paths), action: .unstage)
  }

  func commit() async {
    guard canCommit else { return }
    // Clear the drafted message ONLY when the commit actually succeeds. `runAndRefresh` swallows a
    // failed command into `errorMessage`; clearing unconditionally discarded the user's message on a
    // failed commit (e.g. a rejected pre-commit hook), forcing them to retype it.
    let didCommit = await runAndRefresh(
      GitCommand.commit(), action: .commit, standardInput: Data(commitMessage.utf8))
    if didCommit { commitMessage = "" }
  }

  func push() async {
    await runAndRefresh(GitCommand.push(setUpstream: branch.upstream == nil), action: .push)
  }

  func fetch() async {
    await runAndRefresh(GitCommand.fetch(), action: .fetch)
  }

  /// ff-only (see `GitCommand.pull()`): a diverged branch surfaces here as `errorMessage` instead
  /// of silently creating a merge commit.
  func pull() async {
    await runAndRefresh(GitCommand.pull(), action: .pull)
  }

  /// DESTRUCTIVE — reverts a tracked file's worktree edits with no undo. Callers (the sidebar row)
  /// must gate this behind an explicit confirmation; the view model itself performs no confirmation
  /// of its own, so never wire it to a bare tap.
  func discardChanges(_ paths: [String]) async {
    await runAndRefresh(GitCommand.discardChanges(paths), action: .discard)
  }

  func refreshBranches() async {
    do {
      let result = try await runner.run(GitCommand.branchList(), in: directory)
      let text = String(data: result.standardOutput, encoding: .utf8) ?? ""
      branches = GitBranchListParser.parse(text)
      errors.loadSucceeded(.branches)
    } catch {
      errors.loadFailed(.branches, message: message(for: error))
    }
    await refreshBranchesInOtherCopies()
  }

  /// Best-effort: if the listing fails, the menu offers every branch and a refused switch still
  /// explains itself (`switchBranch`).
  private func refreshBranchesInOtherCopies() async {
    guard let result = try? await runner.run(GitCommand.worktreeList(), in: directory) else {
      branchesInOtherCopies = [:]
      return
    }
    branchesInOtherCopies = BranchesInOtherCopies.find(
      listed: GitWorktreeListParser.parse(result.standardOutput), directory: directory.path)
  }

  /// `locations`: the "Showing:" list, so a refused switch can point there when it helps.
  func switchBranch(_ name: String, locations: [GitPanelLocation] = []) async {
    isBusy = true
    defer { isBusy = false }
    do {
      _ = try await runner.run(GitCommand.switchBranch(name), in: directory)
      errors.actionSucceeded(.switchBranch)
    } catch let failure as GitProcessFailure {
      errors.actionFailed(
        .switchBranch,
        message: BranchesInOtherCopies.switchRefusedMessage(
          standardError: failure.standardError, branch: name, locations: locations)
          ?? message(for: failure))
    } catch {
      errors.actionFailed(.switchBranch, message: message(for: error))
    }
    await refreshStatus()
    await refreshBranches()
  }

  func createBranch(_ name: String, from startPoint: String? = nil) async {
    isBusy = true
    defer { isBusy = false }
    do {
      _ = try await runner.run(GitCommand.createBranch(name, from: startPoint), in: directory)
      errors.actionSucceeded(.createBranch)
    } catch {
      errors.actionFailed(.createBranch, message: message(for: error))
    }
    await refreshStatus()
    await refreshBranches()
  }

  func refreshLog(limit: Int = 50) async {
    do {
      let result = try await runner.run(GitCommand.log(limit: limit), in: directory)
      log = GitLogParser.parse(result.standardOutput)
      errors.loadSucceeded(.history)
      hasLoadedLog = true
    } catch {
      // A new repository has no commits: an empty history, not an error.
      if await probe.isHeadUnborn(directory) {
        log = []
        errors.loadSucceeded(.history)
        hasLoadedLog = true
      } else {
        errors.loadFailed(.history, message: message(for: error))
        hasLoadedLog = false
      }
    }
  }

  func refreshStashes() async {
    do {
      let result = try await runner.run(GitCommand.stashList(), in: directory)
      stashes = GitStashParser.parse(result.standardOutput)
      errors.loadSucceeded(.stashes)
    } catch {
      errors.loadFailed(.stashes, message: message(for: error))
    }
  }

  func stashPush(message: String? = nil) async {
    await runAndRefresh(GitCommand.stashPush(message: message), action: .stash)
    await refreshStashes()
  }

  func stashPop(_ reference: String? = nil) async {
    await runAndRefresh(GitCommand.stashPop(reference: reference), action: .stash)
    await refreshStashes()
  }

  func stashApply(_ reference: String? = nil) async {
    await runAndRefresh(GitCommand.stashApply(reference: reference), action: .stash)
    await refreshStashes()
  }

  /// Runs `action`'s git command, then refreshes status. Returns whether the command itself
  /// succeeded — the runner throws `GitProcessFailure` on any nonzero exit, so a non-throwing run is a
  /// real success. A failure's message outlasts the refresh (`GitPanelErrors`).
  @discardableResult
  private func runAndRefresh(
    _ arguments: [String], action: GitPanelErrors.Action, standardInput: Data? = nil
  ) async -> Bool {
    isBusy = true
    defer { isBusy = false }
    var succeeded = false
    do {
      _ = try await runner.run(arguments, in: directory, standardInput: standardInput)
      errors.actionSucceeded(action)
      succeeded = true
    } catch {
      errors.actionFailed(action, message: message(for: error))
    }
    await refreshStatus()
    return succeeded
  }

  /// Plain text — never a raw NSError dump (see `GitPanelErrorText`).
  private func message(for error: Error) -> String {
    GitPanelErrorText.message(for: error, directory: directory)
  }
}

/// Which file is selected in the sidebar, and — for a tracked change — whether to show the staged
/// or unstaged diff (a partially-staged file has both, shown as separate rows).
enum GitFileSelection: Hashable {
  case tracked(path: String, staged: Bool)
  case untracked(path: String)
}
