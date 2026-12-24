import CommandOSShell
import SwiftUI
import ThemeCoreSwiftUI

/// Owns one project's `FileWorkspaceViewModel` for every view built on it — the tree/editor split
/// (`FileWorkspaceRootView`), or the window sidebar's tree and search plus the workspace's editor
/// (`ContentView`, `WorkspaceView`).
///
/// The model is SWAPPED whenever `project.id` changes, in the same update: a model kept from the first
/// project would show its file tree and editor after the shell swapped in a different project — the
/// same identity bug the git panel fixes with `.task(id: project.id)`. Each project keeps one model for
/// the app's lifetime (`FileWorkspaceViewModel.workspace(for:)`), so its tabs, active tab and unsaved
/// edits come back with it (owner ruling 2026-10-01): the old project's model is stopped (watcher off,
/// tree let go), never thrown away.
///
/// The workspace-wide parts live here too, whichever views show the model: Quick Open and Go to Line,
/// the error alert, and the menu bar's `FileWorkspaceCommands` value. Closing the window loses nothing
/// (every project's model outlives it), so it asks nothing; quitting asks about every project.
///
/// The model's storage is the caller's `@State` (`model`), so a view outside the scope — the
/// window's sidebar, in another column — can read it too.
struct FileWorkspaceScope<Content: View>: View {
  let project: ProjectContext
  @Binding var model: FileWorkspaceViewModel?
  private let content: (FileWorkspaceViewModel) -> Content

  init(
    project: ProjectContext, model: Binding<FileWorkspaceViewModel?>,
    @ViewBuilder content: @escaping (FileWorkspaceViewModel) -> Content
  ) {
    self.project = project
    _model = model
    self.content = content
  }

  var body: some View {
    Group {
      if let model {
        content(model)
          // Closing either sheet hands typing to the editor after a file opened or a line jumped, else
          // back where it was (QA pass 5 B3, review MED-1).
          .sheet(isPresented: quickOpenPresented(model), onDismiss: { sheetClosed(model) }) {
            QuickOpenView(model: model)
              .cockpitSheet()
          }
          .sheet(isPresented: goToLinePresented(model), onDismiss: { sheetClosed(model) }) {
            GoToLineView(model: model)
              .cockpitSheet()
          }
          // Says what failed, then why (QA pass 5 B7: it was always "File Workspace Error").
          .alert(model.alert?.title ?? "", isPresented: errorPresented(model)) {
            Button("OK") { model.alert = nil }
          } message: {
            Text(model.alert?.message ?? "")
          }
          // Publishes this project's workspace to the menu bar's `FileWorkspaceCommands` (⌘P, ⌘F, ⌘⇧F,
          // etc.) — see that type's doc comment. The app is a single window with one project visible
          // at a time, so a scene-wide value is correct: it just tracks whichever project is selected.
          .focusedSceneValue(\.fileWorkspace, model)
          // The close-tab prompt is a sheet on this window.
          .background(HostWindowReader { window in model.hostWindow = window })
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    // In the same update as the project change, never a frame later: until the swap, the editor fold,
    // the sidebar and the menu-bar value would follow the last project's model.
    .onChange(of: project.id, initial: true) {
      model?.stop()
      let shown = FileWorkspaceViewModel.workspace(for: project)
      model = shown
      shown.start()
    }
    // A switch removed the view that had focus and left the window itself holding it, so typing was
    // dropped until a click (QA pass 5 B3).
    .onChange(of: project.id) { returnKeyboardFocus(after: .projectSwitch) }
    // A stopped model must not linger in the caller's state (the sidebar would show it, stopped, when
    // the same project comes back); the scope fetches and starts it again when it appears.
    .onDisappear {
      model?.stop()
      model = nil
    }
  }

  /// The editor's text when a tab is shown, else the focused session — never focus the user chose
  /// (`WorkspaceKeyboardFocus`).
  private func returnKeyboardFocus(after occasion: KeyboardFocusReturn.Occasion) {
    WorkspaceKeyboardFocus.returnFocus(after: occasion) { model?.hostWindow }
  }

  /// Quick Open or Go to Line closed: the editor after it opened a file or jumped, else back where it was.
  private func sheetClosed(_ model: FileWorkspaceViewModel) {
    returnKeyboardFocus(after: model.focusAfterSheet)
  }

  private func errorPresented(_ model: FileWorkspaceViewModel) -> Binding<Bool> {
    Binding(
      get: { model.alert != nil },
      set: { presented in if !presented { model.alert = nil } })
  }

  private func quickOpenPresented(_ model: FileWorkspaceViewModel) -> Binding<Bool> {
    Binding(
      get: { model.isQuickOpenPresented },
      set: { model.isQuickOpenPresented = $0 })
  }

  private func goToLinePresented(_ model: FileWorkspaceViewModel) -> Binding<Bool> {
    Binding(
      get: { model.isGoToLinePresented },
      set: { model.isGoToLinePresented = $0 })
  }
}
