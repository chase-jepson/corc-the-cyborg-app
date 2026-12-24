import CommandOSShell
import SessionPaneCore
import SwiftUI
import ThemeCoreSwiftUI

/// WS-C's top-level view: file tree (or project search) on the left, editor on the right. The model's
/// lifetime, sheets, alert and menu-bar wiring are `FileWorkspaceScope`'s.
struct FileWorkspaceRootView: View {
  let project: ProjectContext

  /// The project's file model; `FileWorkspaceScope` builds and swaps it.
  @State private var model: FileWorkspaceViewModel? = nil

  /// The tree/editor divider, kept per window.
  @SceneStorage("files.treeFraction") private var treeFraction = 0.4
  /// Tree and editor minimums; together they fit the 430 pt Sessions/Files column.
  private static let columns = PaneSplit(leadingMinimum: 160, trailingMinimum: 240)

  var body: some View {
    FileWorkspaceScope(project: project, model: $model) { model in
      ResizableSplit(
        axis: .horizontal, split: Self.columns, fraction: $treeFraction,
        accessibilityLabel: "Files tree divider"
      ) {
        VStack(spacing: 0) {
          Picker("Sidebar", selection: sidebarModeBinding(model)) {
            ForEach(FileWorkspaceViewModel.SidebarMode.allCases, id: \.self) { mode in
              Text(mode.rawValue).tag(mode)
            }
          }
          .labelsHidden()
          // Switches panes, so tabs on macOS 27 (segmented before).
          .paneSwitcherStyle()
          // Leading and natural width: the tabs do not stretch across the pane.
          .fixedSize()
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
          switch model.sidebarMode {
          case .files: FileTreeView(model: model)
          case .search: ProjectSearchView(model: model)
          }
        }
        // The split centres a column shorter than its slot (a "Folder Not Found" notice): keep it at
        // the top.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      } trailing: {
        EditorPaneView(model: model)
      }
      // The theme's text colors, inside the scope: the model it builds (open tabs, unsaved edits)
      // lives above this, so a theme switch rebuilds only the views.
      .cockpitContentForeground()
    }
  }

  private func sidebarModeBinding(_ model: FileWorkspaceViewModel) -> Binding<FileWorkspaceViewModel.SidebarMode> {
    Binding(
      get: { model.sidebarMode },
      set: { model.sidebarMode = $0 })
  }
}
