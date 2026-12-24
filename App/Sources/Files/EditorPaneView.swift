import FileWorkspaceCore
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI

/// The editor side of the split: the open-tabs strip, the save-conflict banner, the find bar (⌘F), and
/// the code editor for the ACTIVE buffer. Empty until a file is opened. The tabs are the only header:
/// the active tab names the file, and Save is File ▸ Save (⌘S).
struct EditorPaneView: View {
  var model: FileWorkspaceViewModel
  @Environment(\.cockpitTheme) private var theme
  @Environment(AppModel.self) private var app

  var body: some View {
    VStack(spacing: 0) {
      if !model.tabs.isEmpty {
        EditorTabBarView(model: model)
        Divider()
      }
      if model.isFindPresented, model.activeBuffer != nil {
        Divider()
        FindBarView(model: model)
      }
      if let conflict = model.conflict {
        SaveConflictBanner(conflict: conflict, note: model.conflictNote) { choice in
          model.resolveConflict(choosing: choice)
        }
      }
      if let notice = model.autoSaveNotice {
        Text(notice)
          .font(.callout)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
      }
      if let buffer = model.activeBuffer {
        if !model.isActiveBufferEditable {
          readOnlyNotice
        }
        if model.isNotOnDisk(buffer.url) {
          notOnDiskNotice(buffer.url)
        }
        CodeEditorView(
          attributedText: model.displayedAttributedText ?? NSAttributedString(string: ""),
          isEditable: model.isActiveBufferEditable,
          jump: model.pendingJump,
          onJumpMade: { model.jumpMade($0) },
          saveCount: model.activeSaveCount,
          contentGeneration: model.contentGeneration,
          expectedText: model.expectedScreenText,
          look: theme.editor,
          options: editorOptions,
          indentSettings: indentSettings,
          viewState: model.viewState(for: buffer.url),
          onViewStateChange: { model.rememberViewState($0, for: buffer.url) },
          onTextChange: { model.textDidChange($0, from: buffer.url, screenGeneration: $1) },
          onEscape: { model.escapeInText() }
        )
        // Rebind the NSTextView per file AND per workspace: without an identity keyed to both, SwiftUI
        // reuses one text view (and its coordinator, which keeps the model it reports to) across tab
        // switches — or across a project switch when both projects have the same file open — so the
        // newly shown tab would inherit the previous one's on-screen text. The identity tears the
        // editor down and rebuilds it — the display-side half of the write guard.
        .id(EditorTextViewIdentity(workspace: model, url: buffer.url))
      } else {
        ContentUnavailableView(
          "No File Open", systemImage: "doc.text",
          description: Text("Select a file in the tree, or press ⌘P to open one by name."))
      }
    }
    .background(hiddenShortcuts)
    // The editor follows the app theme's editor look (Settings ▸ Editor ▸ Theme; Automatic follows the
    // app theme and macOS), including a switch while a file is open. `initial` reports it as soon as
    // the pane appears. A project switch hands this same view a fresh model (starting from its light
    // default), which must be told too.
    .onChange(of: theme.editor, initial: true) { model.setEditorLook(theme.editor) }
    // Settings ▸ Editor ▸ Font size re-shows the file at the new size; the options below resize the
    // text view itself. Wrap and line numbers need nothing from the model.
    .onChange(of: editorOptions.fontSize, initial: true) { model.setEditorFontSize(editorOptions.fontSize) }
    .onChange(of: editorOptions.fontFamily, initial: true) { model.setEditorFontFamily(editorOptions.fontFamily) }
    .onChange(of: editorOptions.tabSize, initial: true) { model.setEditorTabSize(editorOptions.tabSize) }
    .onChange(of: ObjectIdentifier(model)) {
      model.setEditorLook(theme.editor)
      model.setEditorFontSize(editorOptions.fontSize)
      model.setEditorFontFamily(editorOptions.fontFamily)
      model.setEditorTabSize(editorOptions.tabSize)
    }
  }

  /// Settings ▸ Editor's font, font size, wrapping and line numbers. Plain values into the one editor view —
  /// never a branch or an identity — so a change is applied in place and unsaved edits stay.
  private var editorOptions: EditorViewOptions {
    let settings = app.settings
    var family: String?
    if case .family(let name) = settings.editorFont { family = name }
    return EditorViewOptions(
      fontSize: CGFloat(settings.editorFontSize), wrapsLines: settings.editorWrapsLines,
      showsLineNumbers: settings.editorShowsLineNumbers, fontFamily: family,
      tabSize: settings.editorTabSize)
  }

  /// Settings ▸ Editor's tab size, insert spaces and detect indentation, for the Tab and Return keys.
  private var indentSettings: EditorIndentSettings {
    let settings = app.settings
    return EditorIndentSettings(
      tabSize: settings.editorTabSize, insertsSpaces: settings.editorInsertSpaces,
      detectsIndentation: settings.editorDetectIndentation)
  }

  /// ⌘W (Close Tab) as an invisible button so it fires while focus is in the editor and this pane is in
  /// the key window. This one stays local rather than moving to `FileWorkspaceCommands`: ⌘W is already
  /// the system-provided File ▸ Close, whose `.saveItem` group must stay (File ▸ Save goes after it) —
  /// a menu-level ⌘W here would race the standard Close for the same key equivalent. ⌘F (Find) moved to
  /// the menu bar, since it has no such collision — see `FileWorkspaceCommands`.
  private var hiddenShortcuts: some View {
    Button("Close Tab") { model.closeActiveTab() }
      .keyboardShortcut("w", modifiers: .command)
      .disabled(!model.canCloseTab)
      .opacity(0)
      .frame(width: 0, height: 0)
      .accessibilityHidden(true)
  }

  /// The active file was deleted, renamed or moved outside the app (or its folder is gone): its text
  /// stays, and Save asks where to put it (`NotOnDiskText`, `SaveQuestion`).
  private func notOnDiskNotice(_ url: URL) -> some View {
    Label(NotOnDiskText.notice(for: url), systemImage: "doc.questionmark")
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(8)
      .background(ThemeRoleStyle(.subtleFill))
  }

  private var readOnlyNotice: some View {
    Label(
      "This file is not valid UTF-8. It is shown read-only to protect its exact bytes.",
      systemImage: "lock.fill"
    )
    .font(.callout)
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(ThemeRoleStyle(.subtleFill))
  }
}
