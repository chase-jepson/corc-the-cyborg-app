import AppKit
import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI

/// Settings ▸ Editor. The Theme row (themes plan P3, taken over from SH3): Automatic follows the app
/// theme; Light and Dark show the macOS light or dark editor whatever the app theme is. SH3's font size,
/// wrapping and line numbers apply to open files at once, in place (`EditorViewOptions`).
struct EditorSettingsTab: View {
  @Environment(AppModel.self) private var model
  /// The installed families, read when the tab appears.
  @State private var fonts = InstalledFonts()

  /// Tab size choices; a saved size outside them (an import) is kept in the list.
  private static let tabSizeChoices = [1, 2, 3, 4, 6, 8]

  var body: some View {
    @Bindable var settings = model.settings
    Form {
      Section {
        Picker("Theme", selection: $settings.editorTheme) {
          Text("Automatic").tag(EditorThemeSetting.automatic)
          Text("Light").tag(EditorThemeSetting.light)
          Text("Dark").tag(EditorThemeSetting.dark)
        }
      } footer: {
        Text("Automatic follows the app theme. Light and Dark show the macOS light or dark editor in any theme.")
      }

      Section {
        Picker("Font", selection: fontFamily) {
          Text("Automatic (System Monospaced)").tag("")
          Divider()
          ForEach(fonts.choices(keeping: fontFamily.wrappedValue), id: \.self) { name in
            Text(fonts.isInstalledAnywhere(name) ? name : "\(name) (not installed)").tag(name)
          }
        }
        Picker("Font size", selection: $settings.editorFontSize) {
          ForEach(Array(SettingDefaults.fontSizeRange), id: \.self) { size in
            Text("\(size) pt").tag(size)
          }
        }
        Toggle("Wrap long lines", isOn: $settings.editorWrapsLines)
        Toggle("Show line numbers", isOn: $settings.editorShowsLineNumbers)
      } header: {
        Text("Text")
      } footer: {
        Text("Changes apply to open files at once. Unsaved changes, the cursor and undo are kept.")
      }

      Section {
        Picker("Tab size", selection: $settings.editorTabSize) {
          ForEach(tabSizeChoices(keeping: settings.editorTabSize), id: \.self) { size in
            Text("\(size)").tag(size)
          }
        }
        Toggle("Insert spaces", isOn: $settings.editorInsertSpaces)
        Toggle("Detect indentation", isOn: $settings.editorDetectIndentation)
      } header: {
        Text("Indentation")
      } footer: {
        Text(
          "A new file indents with these. With Detect indentation on, a file that already shows spaces or tabs "
            + "keeps them. Tab, Shift-Tab and Return follow this.")
      }

      Section {
        Toggle("Auto save", isOn: $settings.editorAutoSave)
      } footer: {
        Text("Off by default. When on, Corc saves a second after typing stops. A changed, missing or read-only file stays unsaved until you choose what to do with ⌘S.")
      }
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
    .onAppear { fonts = InstalledFonts.current() }
  }

  /// The font family as the picker's tag: "" for Automatic, the same as the stored value.
  private var fontFamily: Binding<String> {
    Binding(
      get: {
        if case .family(let name) = model.settings.editorFont { name } else { "" }
      },
      set: { model.settings.editorFont = $0.isEmpty ? .automatic : .family($0) })
  }

  private func tabSizeChoices(keeping saved: Int) -> [Int] {
    Self.tabSizeChoices.contains(saved) ? Self.tabSizeChoices : (Self.tabSizeChoices + [saved]).sorted()
  }
}
