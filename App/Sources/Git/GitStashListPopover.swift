import SwiftUI
import GitPanelCore

/// The existing stashes, each with apply/pop — opened from the Git header's ⋯ menu ("Show
/// Stashes…"). The header loads `viewModel.stashes` when the panel appears and again when this opens.
struct GitStashListPopover: View {
  let viewModel: GitPanelViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if viewModel.stashes.isEmpty {
        Text("No Stashes")
          .foregroundStyle(.secondary)
          .padding(12)
      } else {
        ForEach(viewModel.stashes) { stash in
          GitStashRow(stash: stash, viewModel: viewModel)
          if stash.id != viewModel.stashes.last?.id { Divider() }
        }
      }
    }
    .frame(width: 260)
  }
}

private struct GitStashRow: View {
  let stash: GitStashEntry
  let viewModel: GitPanelViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(stash.subject).lineLimit(2).font(CockpitStyle.row)
      HStack {
        Text(stash.reference)
          .font(CockpitStyle.finePrint)
          .foregroundStyle(.secondary)
        Spacer()
        // Apply keeps the stash entry (safe to click repeatedly); Pop removes it — put Pop last
        // and let Apply take the "default" position so a stray click doesn't drop the stash.
        Button("Apply") { Task { await viewModel.stashApply(stash.reference) } }
        Button("Pop") { Task { await viewModel.stashPop(stash.reference) } }
      }
      .controlSize(.small)
    }
    .padding(8)
    .disabled(viewModel.isBusy)
  }
}
