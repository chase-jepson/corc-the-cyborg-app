import CommandOSShell
import SessionPaneCore
import SettingsCore
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI

/// Settings ▸ General: the app theme, what New Session starts on, recent projects, the data folder,
/// and reset.
/// A changed default reaches each New Session field Chase has not picked (`NewSessionDraft`).
struct GeneralSettingsTab: View {
  @Environment(AppModel.self) private var model
  /// The shell field's draft (S1): saved on Return, when the field or the window loses focus, or when
  /// the tab closes — and only when valid.
  @State private var shellDraft = SettingTextDraft(field: .shellProgram, baseline: "")
  @FocusState private var isShellFocused: Bool
  @State private var isConfirmingClearRecents = false
  @State private var isConfirmingReset = false
  @State private var isImportingFromVSCode = false

  var body: some View {
    @Bindable var settings = model.settings
    Form {
      Section {
        Picker("Theme", selection: $settings.appTheme) {
          ForEach(ThemeID.allCases) { theme in
            Text(theme.displayName).tag(theme)
          }
        }
      } header: {
        Text("Appearance")
      } footer: {
        Text(
          "The Corc theme follows macOS light or dark mode, with its own light and dark colors. System follows macOS "
            + "light or dark mode and your accent color. Other themes use their own colors in every window, "
            + "terminal and the editor.")
      }

      Section {
        Picker("Default launch kind", selection: $settings.launchKind) {
          ForEach(LaunchKind.allCases) { kind in
            Text(kind.label).tag(kind)
          }
        }
        .pickerStyle(.segmented)
        TextField("Default shell program", text: $shellDraft.text, prompt: Text(SettingDefaults.shellProgram))
          .focused($isShellFocused)
          .onSubmit(commitShell)
        if let refusal = shellDraft.refusal(inUse: settings.shellProgram) {
          SettingsNote(text: refusal, isError: true)
        } else if let pathWarning {
          SettingsNote(text: pathWarning, isError: false)
        }
      } header: {
        Text("New Sessions")
      } footer: {
        Text(
          "New Session starts on these. A field you changed in New Session keeps your pick until you quit; "
            + "the others follow a changed default.")
      }

      Section {
        Toggle("Show Corc in the menu bar", isOn: $settings.showsMenuBarIcon)
      } header: {
        Text("Menu Bar")
      } footer: {
        Text("A small Corc icon. It fills in while an agent is waiting on you. Its menu lists those agents.")
      }

      Section("Recent Projects") {
        LabeledContent("Project menu") {
          Button("Clear Recent Projects…") { isConfirmingClearRecents = true }
            .disabled(model.recentsKeptWhenClearing.count == model.recentProjects.count)
        }
      }

      Section("Import") {
        LabeledContent("Editor and terminal settings") {
          Button("Import from VS Code…") { isImportingFromVSCode = true }
        }
      }

      Section("Data") {
        LabeledContent("Saved sessions and usage data") {
          Button("Show Data Folder", action: revealDataFolder)
        }
      }

      Section {
        LabeledContent("All settings") {
          Button("Reset Settings…") { isConfirmingReset = true }
        }
      } footer: {
        Text("Puts every tab back to its default. Show usage and the usage alerts are not reset.")
      }
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
    .onAppear { shellDraft = settings.draft(for: .shellProgram) }
    // Refill from the store whenever it changes (a reset, another window) unless the field is being
    // edited — not only on appear, which a revisited tab may not get (F1).
    .onChange(of: settings.shellProgram) { _, _ in
      if !isShellFocused { shellDraft = settings.draft(for: .shellProgram) }
    }
    .onChange(of: isShellFocused) { _, isFocused in
      if !isFocused { commitShell() }
    }
    .onHostingWindowResignKey(perform: commitShell)
    .onDisappear(perform: commitShell)
    .sheet(isPresented: $isImportingFromVSCode) {
      ImportFromVSCodeSheet(store: model.settings) { isImportingFromVSCode = false }
    }
    .confirmationDialog("Clear recent projects?", isPresented: $isConfirmingClearRecents) {
      Button("Clear", role: .destructive) { model.clearRecentProjects() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(clearRecentsMessage)
    }
    .confirmationDialog("Reset all settings?", isPresented: $isConfirmingReset) {
      Button("Reset", role: .destructive) {
        settings.reset()
        shellDraft = settings.draft(for: .shellProgram)
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "General, Agents, Automation, Terminal, Editor, Corc and waiting-alert settings go back to their defaults. "
          + "These stay: recent projects; saved agent sessions and everything else in the data folder; Own copies; "
          + "Show usage and the 75/90% alerts; a dismissed notifications notice; window sizes and layout; "
          + "agent accounts; and macOS notification permission.")
    }
  }

  /// Stores a valid draft and shows the saved form of it; a refused one stays on screen, saying which
  /// value is still in use.
  private func commitShell() {
    if model.settings.commit(shellDraft) { shellDraft = model.settings.draft(for: .shellProgram) }
  }

  /// Says which recents stay and why (owner call 2026-09-30). "Corc", not "the sidebar": the
  /// sidebar no longer lists projects (QA pass 5 B7).
  private var clearRecentsMessage: String {
    let kept = model.recentsKeptWhenClearing
    let base = "No folder or file is changed."
    guard !kept.isEmpty else { return "Corc forgets every recent project. \(base)" }
    let names = kept.map { $0.id == model.selection ? "\($0.name) (open)" : "\($0.name) (running sessions)" }
    return "Corc forgets every other recent project. These stay: \(names.joined(separator: ", ")). \(base)"
  }

  /// A valid name that is not on PATH would not launch. The PATH is the login shell's, the same one a
  /// launched session gets. Nothing is said until the login shell has answered: the tab never waits
  /// for it.
  private var pathWarning: String? {
    guard let name = shellDraft.value, let environment = model.launchEnvironmentAnswer?.environment else {
      return nil
    }
    let path = SessionLauncher.searchPath(commandName: name, environment: environment)
    return path == nil ? "\(name) was not found on PATH, so a shell session with it would not start." : nil
  }

  /// Selects the data folder in Finder, creating it if it is not there yet.
  private func revealDataFolder() {
    let folder = CommandOSDataFolder.url
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    NSWorkspace.shared.activateFileViewerSelecting([folder])
  }
}

/// A one-line caption under a Settings field: red when the value is refused, orange for a warning.
struct SettingsNote: View {
  let text: String
  let isError: Bool

  var body: some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(isError ? .red : .orange)
      .fixedSize(horizontal: false, vertical: true)
  }
}
