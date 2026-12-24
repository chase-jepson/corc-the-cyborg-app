import SwiftUI

/// What the workspace's sidebar shows.
enum SidebarTab: String, CaseIterable, Identifiable {
  case files
  case search
  case git

  var id: Self { self }

  var title: String {
    switch self {
    case .files: "Files"
    case .search: "Search"
    case .git: "Git"
    }
  }

  var systemImage: String {
    switch self {
    case .files: "folder"
    case .search: "magnifyingglass"
    case .git: "arrow.triangle.branch"
    }
  }
}

/// The window's sidebar: Files, Search and Git behind a tab switch, in the `NavigationSplitView`'s
/// sidebar column (system glass; the standard sidebar toggle hides it). Opening a file in Files or
/// Search shows it in the editor under the sessions; the tree and the editor share one
/// `FileWorkspaceViewModel`.
struct WorkspaceSidebar: View {
  @Binding var tab: SidebarTab
  let files: FileWorkspaceViewModel
  /// The Git panel (WS-D seam); nil shows its placeholder.
  let git: AnyView?

  var body: some View {
    VStack(spacing: 0) {
      Picker("Sidebar", selection: $tab) {
        ForEach(SidebarTab.allCases) { tab in
          Label(tab.title, systemImage: tab.systemImage).tag(tab)
        }
      }
      .labelsHidden()
      // Switches panes, so tabs on macOS 27 (segmented before).
      .paneSwitcherStyle()
      .padding(8)
      // Files and Git stay mounted while another tab shows: the tree keeps its open folders, and a
      // running Commit, Push or Pull keeps its busy state and reports its error. Search is rebuilt
      // each time, which starts and stops its scheduler.
      ZStack(alignment: .top) {
        FileTreeView(model: files)
          .showsTab(tab == .files)
        Group {
          if let git {
            git
          } else {
            // Not `PlaceholderPane`: its theme background and icon color belong to the content layer,
            // and the sidebar keeps the system's colors (themes plan A14.1).
            ContentUnavailableView("Git", systemImage: "square.dashed", description: Text("Diff, commit, and push"))
          }
        }
        .showsTab(tab == .git)
        if tab == .search {
          ProjectSearchView(model: files)
        }
      }
    }
    // minWidth 0: the column's width is the split's alone (`navigationSplitViewColumnWidth`); a list
    // that reports its current width as its minimum must not push back on it. A "Folder Not Found"
    // notice sits at the top, like the rest of the column.
    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

extension View {
  /// A tab's content that stays mounted: hidden, unclickable, out of VoiceOver and keyboard focus
  /// while another tab shows.
  fileprivate func showsTab(_ isShowing: Bool) -> some View {
    opacity(isShowing ? 1 : 0)
      .allowsHitTesting(isShowing)
      .accessibilityHidden(!isShowing)
      .disabled(!isShowing)
  }
}
