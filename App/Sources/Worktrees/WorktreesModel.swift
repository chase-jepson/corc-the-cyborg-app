import CommandOSShell
import FileWorkspaceCore
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore
import WorktreeCore

/// A removal the user started from the Worktrees sheet: the inspection its preview came from, and
/// whether it needs the "Remove anyway" confirmation (unmerged commits).
struct PendingWorktreeRemoval: Identifiable {
  let inspection: WorktreeInspection
  let preview: WorktreeRemovalPreview
  let needsApproval: Bool

  var id: String { inspection.path }
}

/// State behind the Worktrees sheet. Thin: every decision (ownership, what blocks, what removal does)
/// is WorktreeCore's; this only reads the saved sessions, the playbook runs' copies and the live
/// agents, and calls it. A playbook copy is recorded like a saved session's (O7): its run's owner id
/// joins the project's agents, and — while the run is in flight or hasn't released the copy (P2) — the
/// live agents, so it is never offered for removal, locked or not yet (`JoinedCopyOwnership`). The
/// sheet passes `AppModel.playbooks` in.
@MainActor
@Observable
final class WorktreesModel {
  let project: ProjectContext
  private let agentLauncher: AgentLauncher
  /// The recent projects' folders (the app's project list), read fresh each time.
  private let recentProjectFolders: @MainActor () -> [String]
  private let inspector: WorktreeInspector
  private let remover: WorktreeRemover

  private(set) var mine: [WorktreeInventoryRow] = []
  private(set) var others: [WorktreeInventoryRow] = []
  private(set) var isLoading = false
  private(set) var loadError: String?
  /// The saved sessions can't be read: every row is read-only.
  private(set) var savedSessionsError: String?
  /// What a playbook run's copy is, by the row's listed path: the playbook, and running or kept why.
  private(set) var playbookNotes: [String: String] = [:]
  /// Why a playbook run's copy can't be removed from this Corc, by the row's listed path (review
  /// L7, LOW-3): its Remove is off and the row says why.
  private(set) var removalBlocks: [String: String] = [:]
  /// Copies that editor tabs hold unsaved edits in (or on links pointing in), with the row's note, by
  /// the row's listed path (QA pass 5 B5): the row says so and offers no Remove, instead of "Ready to
  /// remove." and a refusal. The removal still asks again (`refuseIfUnsavedEdits`).
  private(set) var unsavedEditBlocks: [String: String] = [:]
  /// This project's copies git lists, for the toolbar's "Worktrees (N)" (`WorktreeCopyCount`).
  private(set) var copyCount = 0
  /// Overlapping count refreshes: only the newest one's count lands.
  private var countRefreshes = LatestOnly()
  var pendingRemoval: PendingWorktreeRemoval?
  private(set) var isRemoving = false
  private(set) var removalError: String?
  private(set) var notice: String?

  init(
    project: ProjectContext, agentLauncher: AgentLauncher, launchEnvironment: ProcessLaunchEnvironment,
    recentProjectFolders: @escaping @MainActor () -> [String]
  ) {
    self.project = project
    self.agentLauncher = agentLauncher
    self.recentProjectFolders = recentProjectFolders
    self.inspector = WorktreeInspector(launchEnvironment: launchEnvironment)
    self.remover = WorktreeRemover(launchEnvironment: launchEnvironment)
  }

  /// Counts what git lists in the copies folder, not only what the saved sessions record: a copy
  /// whose record was lost is still there to clean up. Two git calls; a folder outside any repository
  /// has none.
  func refreshCount(playbooks: (any PlaybooksProviding)?) async {
    let ticket = countRefreshes.begin()
    let owned = await ownership(playbooks)
    let listing = try? await inspector.listing(projectFolder: project.url)
    guard countRefreshes.isLatest(ticket) else { return }
    guard let listing else {
      copyCount = 0
      return
    }
    copyCount = WorktreeCopyCount.count(
      listed: listing.worktrees, repositoryToplevel: listing.repositoryToplevel, projectFolders: projectFolders(),
      recorded: owned.joined.recorded, projectAgentIDs: owned.joined.projectAgentIDs)
  }

  func reload(playbooks: (any PlaybooksProviding)?) async {
    isLoading = true
    defer { isLoading = false }
    let owned = await ownership(playbooks)
    savedSessionsError = owned.error
    do {
      let inventory = try await inspector.inventory(
        projectFolder: project.url, recorded: owned.joined.recorded, liveAgentIDs: owned.joined.liveAgentIDs)
      (mine, others) = inventory.sections(
        projectAgentIDs: owned.joined.projectAgentIDs, projectFolders: projectFolders())
      playbookNotes = Self.notes(for: mine + others, copies: owned.playbookCopies)
      removalBlocks = await removalBlocks(for: mine, owned: owned, playbooks: playbooks)
      unsavedEditBlocks = Self.unsavedEditBlocks(for: mine)
      loadError = nil
    } catch {
      mine = []
      others = []
      playbookNotes = [:]
      removalBlocks = [:]
      unsavedEditBlocks = [:]
      loadError = error.localizedDescription
    }
    await refreshCount(playbooks: playbooks)
  }

  /// The sheet opened: the last time's result ("Removed …", or a refusal) is not news now (QA pass 5 B5).
  func sheetOpened(playbooks: (any PlaybooksProviding)?) async {
    notice = nil
    removalError = nil
    await reload(playbooks: playbooks)
  }

  /// What keeps this row's copy from being removed now: a playbook run's block, then unsaved edits.
  func removalBlock(for path: String) -> String? {
    let reasons = [removalBlocks[path], unsavedEditBlocks[path]].compactMap { $0 }
    return reasons.isEmpty ? nil : reasons.joined(separator: " ")
  }

  /// A project Corc knows (this one or a recent one) is inside the row's copy, so the sheet
  /// never offers to remove it.
  func holdsProject(_ row: WorktreeInventoryRow) -> Bool {
    WorktreeInventory.isProjectInside(row.listing.path, projectFolders: projectFolders())
  }

  /// This project's folder always, plus every recent project's.
  private func projectFolders() -> [String] {
    [project.url.path] + recentProjectFolders()
  }

  func startRemoval(of inspection: WorktreeInspection) {
    removalError = nil
    notice = nil
    switch WorktreeCleanupPlanner.plan(inspection) {
    case let .ready(preview):
      pendingRemoval = PendingWorktreeRemoval(inspection: inspection, preview: preview, needsApproval: false)
    case let .needsApproval(preview):
      pendingRemoval = PendingWorktreeRemoval(inspection: inspection, preview: preview, needsApproval: true)
    case .blocked:
      break
    }
  }

  /// Runs the approved removal. The saved sessions, the playbook copies and the live agents are read
  /// again here (a playbook run may have started since), and the remover re-inspects the copy, so
  /// nothing decided when the sheet opened is trusted blindly.
  func confirmRemoval(deletesBranch: Bool, playbooks: (any PlaybooksProviding)?) async {
    guard let pending = pendingRemoval, !isRemoving else { return }
    // Checked again here: a project may have been opened inside the copy since the sheet listed it.
    guard !WorktreeInventory.isProjectInside(pending.preview.path, projectFolders: projectFolders()) else {
      removalError = "A project you opened in Corc is inside this copy, so nothing was removed."
      pendingRemoval = nil
      await reload(playbooks: playbooks)
      return
    }
    // Every project keeps its editor tabs while Corc runs: an unsaved edit to a file inside the
    // copy would be left with nowhere to be saved. Asked here, and again right before the removal.
    guard refuseIfUnsavedEdits(inside: pending.preview.path) else { return }
    isRemoving = true
    defer { isRemoving = false }
    let owned = await ownership(playbooks)
    // Only the Corc that runs the playbooks can mark a playbook's copy removed: refused here,
    // before anything is removed (review L7).
    if let blocker = await removalBlocker(agentIDs: pending.preview.agentIDs, owned: owned, playbooks: playbooks) {
      removalError = blocker.refusal
      pendingRemoval = nil
      await reload(playbooks: playbooks)
      return
    }
    // Asked again after the awaits above: a file inside the copy may have been edited meanwhile.
    guard refuseIfUnsavedEdits(inside: pending.preview.path) else { return }
    do {
      let outcome = try await remover.remove(
        WorktreeRemovalRequest(
          approved: pending.inspection, acceptsUnmergedCommits: pending.needsApproval, deletesBranch: deletesBranch),
        recorded: owned.joined.recorded, liveAgentIDs: owned.joined.liveAgentIDs)
      notice = outcome.message + (await markRemoved(pending.preview, owned: owned, playbooks: playbooks))
    } catch let error as WorktreeRemovalError {
      // Git stopped part-way: the copy can't come back, so its records are marked removed anyway.
      let isPartial = if case .partiallyRemoved = error { true } else { false }
      let marks = isPartial ? await markRemoved(pending.preview, owned: owned, playbooks: playbooks) : ""
      removalError = error.message + marks
    } catch {
      removalError = error.localizedDescription
    }
    pendingRemoval = nil
    await reload(playbooks: playbooks)
  }

  /// True when no editor tab, in any project, has unsaved edits to a file inside `copyPath` (case- and
  /// symlink-aware: `CopyUnsavedEdits`). Otherwise refuses the pending removal, says why, and returns
  /// false.
  private func refuseIfUnsavedEdits(inside copyPath: String) -> Bool {
    let files = FileWorkspaceViewModel.liveWorkspaces.flatMap(\.unsavedFiles)
    let held = files.compactMap { file in
      CopyUnsavedEdits.reach(of: file.url.path, into: copyPath).map { (file: file, reach: $0) }
    }
    guard !held.isEmpty else { return true }
    removalError = UnsavedChangesText.copyRemovalRefusal(
      inside: held.filter { $0.reach == .inside }.map(\.file),
      pointingIn: held.filter { $0.reach == .pointsIn }.map(\.file))
    pendingRemoval = nil
    return false
  }

  func cancelRemoval() {
    pendingRemoval = nil
    removalError = nil
  }

  // MARK: - Saved sessions and playbook copies

  private struct SavedSessions {
    /// nil when the saved sessions can't be read.
    let entries: [RecordedCopy]?
    let projectAgentIDs: Set<UUID>
    let error: String?
  }

  /// What every ownership decision reads: the saved sessions joined with the playbook copies.
  private struct Ownership {
    let joined: JoinedCopyOwnership
    let playbookCopies: [PlaybookCopy]
    let error: String?
  }

  private func ownership(_ playbooks: (any PlaybooksProviding)?) async -> Ownership {
    let saved = savedSessions()
    var held: [PlaybookCopy] = []
    var copies: [PlaybookCopyOwnership]?
    var playbookError: String?
    // Fail closed (review L6): without the Playbooks service its copies can't be told apart from
    // lost copies, so nothing is owned and nothing can be removed.
    if let playbooks {
      do {
        held = try await playbooks.worktreeCopies()
        copies = held.map { copy in
          PlaybookCopyOwnership(
            recorded: copy.recordedCopy, ownerID: copy.ownerID, projectID: copy.projectID, isInUse: copy.isInUse)
        }
      } catch {
        copies = nil
        playbookError = "Corc can't read its playbook runs, so it can't tell which copies they hold. "
          + "Nothing can be removed until that's fixed. (\(error.localizedDescription))"
      }
    } else {
      playbookError = "Corc's playbooks aren't available, so it can't tell which copies they hold. "
        + "Nothing can be removed here."
    }
    let joined = JoinedCopyOwnership.join(
      savedEntries: saved.entries, savedProjectAgentIDs: saved.projectAgentIDs,
      liveAgentIDs: agentLauncher.runningAgentIDs,
      playbookCopies: copies, projectID: project.id)
    return Ownership(joined: joined, playbookCopies: held, error: saved.error ?? playbookError)
  }

  /// Each row whose copy holds files with unsaved editor edits, in any project (`CopyUnsavedEdits`, as
  /// the refusal reads them), with the row's note.
  private static func unsavedEditBlocks(for rows: [WorktreeInventoryRow]) -> [String: String] {
    let files = FileWorkspaceViewModel.liveWorkspaces.flatMap(\.unsavedFiles)
    guard !files.isEmpty else { return [:] }
    var blocks: [String: String] = [:]
    for row in rows {
      let held = files.filter { CopyUnsavedEdits.reach(of: $0.url.path, into: row.listing.path) != nil }
      if !held.isEmpty { blocks[row.listing.path] = UnsavedChangesText.copyRowBlock(held) }
    }
    return blocks
  }

  /// Each playbook copy's row note (`PlaybookCopyNote`): running, still in use, or kept and why.
  private static func notes(for rows: [WorktreeInventoryRow], copies: [PlaybookCopy]) -> [String: String] {
    var notes: [String: String] = [:]
    for row in rows {
      guard let copy = copies.first(where: { PathIdentity.same($0.worktreePath, row.listing.path) }) else { continue }
      notes[row.listing.path] = PlaybookCopyNote.text(
        playbookName: copy.playbookName, isRunning: copy.isRunning, isInUse: copy.isInUse, keptReason: copy.keptReason)
    }
    return notes
  }

  private func savedSessions() -> SavedSessions {
    do {
      let descriptors = try agentLauncher.previousDescriptors()
      // A removed copy's record owns nothing: whatever is at its path now isn't that copy.
      let entries = descriptors.filter { !$0.isWorktreeRemoved }.compactMap { descriptor in
        descriptor.worktree.map {
          RecordedCopy(
            path: $0.path, branch: $0.branch, baseCommit: $0.baseCommit, baseBranch: $0.baseBranch,
            agentIDs: [descriptor.id])
        }
      }
      return SavedSessions(
        entries: entries, projectAgentIDs: Set(projectDescriptors(descriptors).map(\.id)), error: nil)
    } catch {
      return SavedSessions(
        entries: nil, projectAgentIDs: [],
        error: "Corc can't read its saved sessions, so it can't tell which copies it made. "
          + "Nothing can be removed until that's fixed. (\(agentLauncher.message(for: error)))")
    }
  }

  /// A removed copy's records say so: a playbook run's (its owner id is a playbook's) through the
  /// Playbooks service, the rest through the saved sessions. A failure is reported, never silent.
  private func markRemoved(
    _ preview: WorktreeRemovalPreview, owned: Ownership, playbooks: (any PlaybooksProviding)?
  ) async -> String {
    let sessions = markSessions(preview.agentIDs.filter { !owned.joined.playbookOwnerIDs.contains($0) })
    guard owned.joined.isPlaybookCopy(agentIDs: preview.agentIDs), let playbooks else { return sessions }
    do {
      try await playbooks.markCopyRemoved(at: preview.path)
      return sessions
    } catch {
      return sessions + " Its playbook run couldn't be marked as removed (\(error.localizedDescription))."
    }
  }

  /// `JoinedCopyOwnership.removalBlocker`; the Playbooks service is asked only about a playbook's copy.
  /// No service: ownership already failed closed, so nothing is removable anyway.
  private func removalBlocker(
    agentIDs: [UUID], owned: Ownership, playbooks: (any PlaybooksProviding)?
  ) async -> PlaybookCopyRemovalBlocker? {
    guard owned.joined.isPlaybookCopy(agentIDs: agentIDs), let playbooks else { return nil }
    return owned.joined.removalBlocker(agentIDs: agentIDs, recording: await playbooks.copyRemovalBlocker())
  }

  /// Each of these rows that is a playbook run's copy this Corc can't mark removed, with why. The
  /// service is asked once, and only when there is such a row.
  private func removalBlocks(
    for rows: [WorktreeInventoryRow], owned: Ownership, playbooks: (any PlaybooksProviding)?
  ) async -> [String: String] {
    let playbookRows = rows.filter { owned.joined.isPlaybookCopy(agentIDs: $0.ownership.record?.agentIDs ?? []) }
    guard let first = playbookRows.first,
      let blocker = await removalBlocker(
        agentIDs: first.ownership.record?.agentIDs ?? [], owned: owned, playbooks: playbooks)
    else { return [:] }
    return Dictionary(playbookRows.map { ($0.listing.path, blocker.reason) }) { kept, _ in kept }
  }

  /// Marks the removed copy's saved sessions; a failure is reported, never silent. A lost copy has
  /// none, so there is nothing to mark (and no saved-sessions read that could fail).
  private func markSessions(_ agentIDs: [UUID]) -> String {
    guard !agentIDs.isEmpty else { return "" }
    do {
      try agentLauncher.markWorktreeRemoved(agentIDs: agentIDs)
      return ""
    } catch {
      return " Its saved sessions couldn't be marked as removed (\(agentLauncher.message(for: error))); "
        + "their Relaunch will still refuse because the folder is gone."
    }
  }

  private func projectDescriptors(_ descriptors: [AgentSessionDescriptor]) -> [AgentSessionDescriptor] {
    descriptors.filter { $0.project.id == project.id }
  }
}
