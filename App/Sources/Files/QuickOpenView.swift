import FileWorkspaceCore
import SwiftUI
import ThemeCoreSwiftUI

/// The quick-open palette (⌘P): a search field over a fuzzy-ranked list of the project's files. Typing
/// filters; Return opens the top (or selected) result; Escape dismisses. Ranking lives in
/// `FuzzyFileMatcher` — this view only renders `model.quickOpenResults`.
struct QuickOpenView: View {
  var model: FileWorkspaceViewModel

  @FocusState private var queryFocused: Bool
  @State private var selection: URL?

  private var results: [FileNode] { model.quickOpenResults }

  var body: some View {
    VStack(spacing: 0) {
      TextField("Open file by name…", text: queryBinding)
        .textFieldStyle(.plain)
        .font(.title3)
        .padding(12)
        .focused($queryFocused)
        .onSubmit { openSelected() }

      Divider()

      List(results, id: \.url, selection: $selection) { node in
        HStack {
          Image(systemName: "doc")
            .foregroundStyle(.secondary)
          Text(node.name)
          Spacer()
          Text(relativePath(node.url))
            .font(CockpitStyle.metadata)
            .foregroundStyle(ThemeRoleStyle(.tertiaryText))
            .lineLimit(1)
            .truncationMode(.head)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.openFromQuickOpen(node) }
        .tag(node.url)
      }
      .listStyle(.plain)
      .frame(height: 320)
    }
    .frame(width: 560)
    .onAppear { queryFocused = true }
  }

  private var queryBinding: Binding<String> {
    Binding(get: { model.quickOpenQuery }, set: { model.quickOpenQuery = $0 })
  }

  private func openSelected() {
    if let selection, let node = results.first(where: { $0.url == selection }) {
      model.openFromQuickOpen(node)
    } else if let first = results.first {
      model.openFromQuickOpen(first)
    }
  }

  private func relativePath(_ url: URL) -> String {
    let rootParts = model.project.url.standardizedFileURL.pathComponents
    let parts = url.standardizedFileURL.pathComponents
    guard parts.count > rootParts.count, Array(parts.prefix(rootParts.count)) == rootParts else {
      return url.lastPathComponent
    }
    return parts.dropFirst(rootParts.count).joined(separator: "/")
  }
}
