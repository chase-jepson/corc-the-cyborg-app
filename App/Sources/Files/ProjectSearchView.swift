import FileWorkspaceCore
import SwiftUI

/// The find-in-project panel (⇧⌘F): a search field over `model.projectSearchResults`, grouped by file
/// with line numbers. Clicking a result opens that file in a tab and scrolls/selects the matched line —
/// `model.openSearchResult(_:)` reuses the exact `editorSelection` mechanism find-in-file already
/// established. Search itself runs off the main thread and is debounced (`ProjectSearchScheduler`); this
/// view only renders whatever `model.projectSearchResults` currently holds.
///
/// `isProjectSearchPresented` is tied to this view's own lifecycle rather than a separate toggle
/// button, so the search stops re-scanning disk on every keystroke the moment the sidebar switches away
/// from Search — see `FileWorkspaceViewModel.scheduleProjectSearch()`.
struct ProjectSearchView: View {
  var model: FileWorkspaceViewModel

  @FocusState private var queryFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      searchField
      Divider()
      resultsArea
    }
    .onAppear {
      queryFocused = true
      model.isProjectSearchPresented = true
    }
    .onDisappear { model.isProjectSearchPresented = false }
  }

  private var searchField: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField("Search project files…", text: queryBinding)
          .textFieldStyle(.plain)
          .focused($queryFocused)
      }
      Toggle("Case Sensitive", isOn: caseSensitiveBinding)
        .toggleStyle(.checkbox)
        // A compact control: its size, never a font.
        .controlSize(.small)
        .foregroundStyle(.secondary)
    }
    .padding(8)
  }

  @ViewBuilder
  private var resultsArea: some View {
    if model.projectSearchQuery.isEmpty {
      ContentUnavailableView(
        "Find in Project", systemImage: "magnifyingglass",
        description: Text("Search file contents across the project."))
    } else if model.projectSearchResults.isEmpty {
      ContentUnavailableView.search
    } else {
      resultsList
    }
  }

  private var resultsList: some View {
    List {
      ForEach(groupedResults, id: \.fileURL) { group in
        Section {
          ForEach(group.matches) { match in
            resultRow(match)
          }
        } header: {
          Text(relativePath(group.fileURL))
            .font(CockpitStyle.sectionHeader)
            .lineLimit(1)
            .truncationMode(.head)
        }
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
  }

  private func resultRow(_ match: ProjectSearchMatch) -> some View {
    // On one baseline: the number is smaller than the line it numbers.
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text("\(match.lineNumber)")
        .font(CockpitStyle.finePrint.monospacedDigit())
        // System tertiary, not the theme's: the window shows Search in its sidebar, which keeps the
        // system's colors in every theme (themes plan A14.1).
        .foregroundStyle(.tertiary)
        .frame(minWidth: 28, alignment: .trailing)
      Text(match.lineText.trimmingCharacters(in: .whitespaces))
        .font(CockpitStyle.row.monospaced())
        .lineLimit(1)
    }
    .contentShape(Rectangle())
    .onTapGesture { model.openSearchResult(match) }
  }

  /// `model.projectSearchResults` in document order; grouped by file WITHOUT sorting or reordering, so
  /// files still appear in the order their first match was found.
  private var groupedResults: [(fileURL: URL, matches: [ProjectSearchMatch])] {
    var order: [URL] = []
    var byFile: [URL: [ProjectSearchMatch]] = [:]
    for match in model.projectSearchResults {
      if byFile[match.fileURL] == nil { order.append(match.fileURL) }
      byFile[match.fileURL, default: []].append(match)
    }
    return order.map { (fileURL: $0, matches: byFile[$0] ?? []) }
  }

  private var queryBinding: Binding<String> {
    Binding(get: { model.projectSearchQuery }, set: { model.projectSearchQuery = $0 })
  }

  private var caseSensitiveBinding: Binding<Bool> {
    Binding(get: { model.projectSearchCaseSensitive }, set: { model.projectSearchCaseSensitive = $0 })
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
