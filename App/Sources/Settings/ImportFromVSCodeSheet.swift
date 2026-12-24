import AppKit
import SettingsCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings ▸ General ▸ Import from VS Code… (#73): a preview of the settings a VS Code `settings.json`
/// would change, then Import. The logic is in SettingsCore (`VSCodeImportPlan`); this is the glue.
struct ImportFromVSCodeSheet: View {
  let store: SettingsStore
  let close: () -> Void

  private enum Phase {
    case missing
    case unreadable
    case preview(VSCodeImportPlan)
    case matches(VSCodeImportPlan)
    case nothing(VSCodeImportPlan)
    case imported(Int)
  }

  @State private var phase: Phase = .missing
  @State private var fonts = InstalledFonts()

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Import from VS Code").font(.headline)
      content
    }
    .padding(20)
    .frame(width: 440, height: 280)
    .onAppear(perform: loadDefaultFile)
  }

  @ViewBuilder private var content: some View {
    switch phase {
    case .missing:
      message("No VS Code settings found.")
      buttons {
        Button("Cancel", role: .cancel, action: close)
        Button("Choose File…", action: chooseFile)
      }
    case .unreadable:
      message(JSONCReadError.malformed.message)
      buttons {
        Button("Cancel", role: .cancel, action: close)
        Button("Choose File…", action: chooseFile)
      }
    case .matches(let plan):
      message("Your Corc settings already match.", note: plan.notImportedNote)
      buttons { Button("Close", action: close) }
    case .nothing(let plan):
      message("Corc found no settings it can import.", note: plan.notImportedNote)
      buttons { Button("Close", action: close) }
    case .imported(let count):
      message(count == 1 ? "Imported 1 setting." : "Imported \(count) settings.")
      buttons { Button("Close", action: close) }
    case .preview(let plan):
      Text("Import will change these settings.").font(.callout)
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(plan.changes, id: \.key) { change in
            LabeledContent(change.name) { Text("\(change.current) → \(newText(change))") }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let note = plan.notImportedNote { Text(note).font(.caption).foregroundStyle(.secondary) }
      buttons {
        Button("Cancel", role: .cancel, action: close)
        Button("Import") { phase = .imported(plan.apply(to: store)) }
      }
    }
  }

  private func message(_ text: String, note: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(text)
      if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// The new value, with the Terminal tab's "(not installed)" label for a terminal font this Mac lacks. It
  /// still imports. An editor font that is not installed is left out of the preview (the plan skips it).
  private func newText(_ change: VSCodeImportChange) -> String {
    guard change.key == .terminalFontFamily, let family = change.familyName, !fonts.isInstalled(family)
    else { return change.new }
    return "\(change.new) (not installed)"
  }

  private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    HStack {
      Spacer()
      content()
    }
  }

  private func loadDefaultFile() {
    fonts = InstalledFonts.current()
    let url = VSCodeSettingsLocation.defaultURL(home: FileManager.default.homeDirectoryForCurrentUser)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    load(url)
  }

  private func load(_ url: URL) {
    switch VSCodeSettingsLocation.load(url) {
    case .failure: phase = .unreadable
    case .success(let values):
      let installed = fonts.allFamilies
      let plan = VSCodeImportPlan.make(
        from: values, current: store,
        installedFamily: { name in installed.first { $0.caseInsensitiveCompare(name) == .orderedSame } })
      if !plan.isEmpty {
        phase = .preview(plan)
      } else {
        phase = plan.importableCount == 0 ? .nothing(plan) : .matches(plan)
      }
    }
  }

  private func chooseFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.message = "Choose a VS Code, Insiders or Cursor settings.json."
    if panel.runModal() == .OK, let url = panel.url { load(url) }
  }
}
