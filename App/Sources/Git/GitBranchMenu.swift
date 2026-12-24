import SwiftUI
import GitPanelCore
import WorktreeCore

/// Branch switcher for the git panel header: current branch as a `Menu` button, other local
/// branches listed below it (tap to `git switch`; a branch another copy has checked out is shown but
/// disabled), plus a "New Branch…" row that opens an inline
/// popover for `git switch -c`. `viewModel.branches` is refreshed by the header's own `.task`.
/// A `ShrinkingMenu`, so a long branch name middle-truncates inside the Git rail.
struct GitBranchMenu: View {
  let viewModel: GitPanelViewModel
  /// The Git panel's "Showing:" list — a refused switch points there when the other copy is in it.
  let locations: [GitPanelLocation]

  @State private var isCreatingBranch = false
  @State private var newBranchName = ""

  var body: some View {
    let current = viewModel.branch.headName ?? "(detached)"
    // VoiceOver: "Branch, <name>", one menu (QA P2-2).
    ShrinkingMenu(current, systemImage: "arrow.triangle.branch", accessibilityName: "Branch") {
      ForEach(viewModel.branches) { branch in
        // A checked menu item marks the current branch: macOS 27 hides symbol images in menus, so a
        // checkmark icon would vanish. Choosing the current branch again does nothing.
        Toggle(isOn: Binding(get: { branch.isCurrent }, set: { isOn in
          guard isOn, !branch.isCurrent else { return }
          Task { await viewModel.switchBranch(branch.name, locations: locations) }
        })) {
          Text(isInOtherCopy(branch) ? "\(branch.name) — open in another copy" : branch.name)
        }
        // git refuses to switch to a branch another copy has checked out ("already used by worktree").
        .disabled(isInOtherCopy(branch))
      }
      Divider()
      Button("New Branch…") { isCreatingBranch = true }
    }
    .font(.subheadline.weight(.medium))
    .help(current)
    .disabled(viewModel.isBusy)
    .popover(isPresented: $isCreatingBranch) {
      newBranchPopover
    }
  }

  private var newBranchPopover: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("New Branch").font(.headline)
      TextField("Branch name", text: $newBranchName)
        .borderedTextFieldStyle()
        .frame(width: 220)
        .onSubmit(createBranch)
      HStack {
        Spacer()
        Button("Cancel") { isCreatingBranch = false }
        Button("Create", action: createBranch)
          .disabled(trimmedBranchName.isEmpty)
      }
    }
    .padding(12)
  }

  private func isInOtherCopy(_ branch: GitBranch) -> Bool {
    !branch.isCurrent && viewModel.branchesInOtherCopies[branch.name] != nil
  }

  private var trimmedBranchName: String {
    newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func createBranch() {
    let name = trimmedBranchName
    guard !name.isEmpty else { return }
    Task {
      await viewModel.createBranch(name)
      newBranchName = ""
      isCreatingBranch = false
    }
  }
}
