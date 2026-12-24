import SwiftUI
import WorktreeCore
import ThemeCoreSwiftUI

/// The "Worktrees (N)" sheet: this project's copies, with any copy no saved session records (a lost
/// copy), removable after a preview and confirm; and the repository's other worktrees (read-only).
/// Everything shown comes from `WorktreesModel`. Playbook runs' copies count as recorded (O7): the
/// sheet hands the app's Playbooks service to every read and to the removal.
struct WorktreesSheet: View {
  @Bindable var model: WorktreesModel
  @Environment(\.dismiss) private var dismiss
  @Environment(AppModel.self) private var app

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Worktrees — \(model.project.name)").font(.headline)
        Spacer()
        if model.isLoading { ProgressView().controlSize(.small) }
        Button("Refresh") { Task { await model.reload(playbooks: app.playbooks) } }
          .disabled(model.isLoading || model.isRemoving)
      }
      messages
      List {
        Section("This project's copies") {
          if model.mine.isEmpty {
            Text(model.isLoading ? "Looking…" : "No copies.").foregroundStyle(.secondary)
          }
          ForEach(model.mine, id: \.listing.path) { row in
            WorktreeRowView(
              row: row, isRemovable: model.savedSessionsError == nil && model.removalBlock(for: row.listing.path) == nil,
              holdsProject: false, playbookNote: model.playbookNotes[row.listing.path],
              removalBlock: model.removalBlock(for: row.listing.path)
            ) {
              if let inspection = row.inspection { model.startRemoval(of: inspection) }
            }
          }
        }
        if !model.others.isEmpty {
          Section("Other worktrees of this repository (read-only)") {
            ForEach(model.others, id: \.listing.path) { row in
              WorktreeRowView(
                row: row, isRemovable: false, holdsProject: model.holdsProject(row),
                playbookNote: model.playbookNotes[row.listing.path], onRemove: {})
            }
          }
        }
      }
      .listStyle(.inset)
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(minWidth: 640, minHeight: 420)
    .cockpitSheet()
    .task { await model.sheetOpened(playbooks: app.playbooks) }
    .sheet(item: $model.pendingRemoval) { pending in
      WorktreeRemovalConfirmView(pending: pending, model: model)
        .cockpitSheet()
    }
  }

  @ViewBuilder
  private var messages: some View {
    if let error = model.savedSessionsError {
      Text(error).foregroundStyle(ThemeRoleStyle(.errorText)).fixedSize(horizontal: false, vertical: true)
    }
    if let error = model.loadError {
      Text("Couldn't list worktrees: \(error)").foregroundStyle(ThemeRoleStyle(.errorText)).fixedSize(horizontal: false, vertical: true)
    }
    if let error = model.removalError {
      Text(error).foregroundStyle(ThemeRoleStyle(.errorText)).fixedSize(horizontal: false, vertical: true)
    }
    if let notice = model.notice {
      Text(notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// One worktree: branch, exact path, and what cleanup would do (or why it can't). A copy no saved
/// session records says so, so it's clear why it is listed. Text that promises a removal appears only
/// when the row offers one.
private struct WorktreeRowView: View {
  let row: WorktreeInventoryRow
  let isRemovable: Bool
  /// A project Corc knows is inside this copy — why it is read-only.
  let holdsProject: Bool
  /// A playbook run's copy: which playbook, and running or kept why (O7).
  let playbookNote: String?
  /// Why this copy can't be removed now: this Corc can't mark a playbook run's copy removed
  /// (review L7, LOW-3), or editor tabs hold unsaved edits in it (QA pass 5 B5).
  var removalBlock: String? = nil
  let onRemove: () -> Void

  private var plan: WorktreeCleanupPlan? {
    row.inspection.map(WorktreeCleanupPlanner.plan)
  }

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text("⎇ " + (row.listing.branch ?? "detached")).font(.body.monospaced())
          if row.hasNoSavedSession {
            Text("No saved session")
              .font(.caption)
              .foregroundStyle(.secondary)
              .help("No saved session points to this copy. Corc may have lost its record, or the copy "
                + "was made by hand." + (isRemovable ? " You can remove it when it is clean." : ""))
          }
        }
        Text(row.listing.path)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
          .help(row.listing.path)
        ForEach(statusLines, id: \.self) { line in
          Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer()
      if isRemovable {
        Button("Remove…", action: onRemove).disabled(plan?.preview == nil)
      }
    }
    .padding(.vertical, 4)
  }

  private var statusLines: [String] {
    let held = "A project you opened in Corc is inside this copy, so it can't be removed here."
    return (playbookNote.map { [$0] } ?? []) + (removalBlock.map { [$0] } ?? []) + (holdsProject ? [held] : [])
      + planLines
  }

  private var planLines: [String] {
    if let failure = row.failure { return ["Couldn't inspect: \(failure)"] }
    switch plan {
    case let .ready(preview)?:
      let merged = preview.isMerged ? ["Merged into \(preview.baseLabel)."] : []
      return isRemovable ? [(merged + ["Ready to remove."]).joined(separator: " ")] : merged
    case let .needsApproval(preview)?:
      let commits = preview.unmergedCommitCount == 1 ? "1 commit" : "\(preview.unmergedCommitCount) commits"
      return ["\(commits) not in \(preview.baseLabel)."]
    case let .blocked(blockers)?:
      return blockers.map(\.message)
    case nil:
      return []
    }
  }
}

/// The exact-path preview and the final confirm. Unmerged commits get the explicit "Remove anyway"
/// wording; "Also delete branch" is offered only for a merged branch (O3) and is off by default (O1).
private struct WorktreeRemovalConfirmView: View {
  let pending: PendingWorktreeRemoval
  let model: WorktreesModel
  @Environment(AppModel.self) private var app
  @State private var deletesBranch = false

  private var confirmTitle: String {
    guard pending.needsApproval else { return "Remove Copy" }
    let commits = pending.preview.unmergedCommitCount == 1 ? "1 commit" : "\(pending.preview.unmergedCommitCount) commits"
    return "Remove anyway (branch and its \(commits) are kept)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Remove this copy?").font(.headline)
      ForEach(pending.preview.summary, id: \.self) { line in
        Text("• " + line).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
      if pending.preview.canDeleteBranch {
        Toggle("Also delete branch \(pending.preview.branch)", isOn: $deletesBranch)
        Text("Commits reachable only from this branch's history log can be lost.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else if let reason = pending.preview.branchDeletionUnavailableReason {
        Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        if model.isRemoving { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel", role: .cancel) { model.cancelRemoval() }
          .keyboardShortcut(.cancelAction)
          .disabled(model.isRemoving)
        Button(confirmTitle, role: .destructive) {
          Task { await model.confirmRemoval(deletesBranch: deletesBranch, playbooks: app.playbooks) }
        }
        .disabled(model.isRemoving)
      }
    }
    .padding(16)
    .frame(width: 520)
    .interactiveDismissDisabled(model.isRemoving)
  }
}
