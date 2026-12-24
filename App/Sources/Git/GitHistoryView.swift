import SwiftUI
import GitPanelCore

/// Recent commit history for the current branch (see `GitPanelViewModel.refreshLog`). Read-only in
/// v1 — no per-commit diff drill-down.
struct GitHistoryView: View {
  let viewModel: GitPanelViewModel

  var body: some View {
    List(viewModel.log) { entry in
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.subject)
          .lineLimit(2)
        HStack(spacing: 6) {
          Text(String(entry.hash.prefix(7)))
            .font(CockpitStyle.finePrint.monospaced())
            .foregroundStyle(.secondary)
          Text(entry.author)
            .font(CockpitStyle.finePrint)
            .foregroundStyle(.secondary)
          if let date = entry.date {
            Text(date, style: .date)
              .font(CockpitStyle.finePrint)
              .foregroundStyle(.secondary)
          }
        }
      }
      .padding(.vertical, 2)
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .overlay {
      // Like the Changes tab's "No Changes": only once a history load worked.
      if viewModel.isShowingNoCommits {
        ContentUnavailableView("No Commits", systemImage: "clock.arrow.circlepath")
      }
    }
  }
}
