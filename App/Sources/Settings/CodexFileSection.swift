import Observation
import OrchestrationCore
import SettingsCore
import SwiftUI

/// Settings ▸ Automation's rows for Corc's one file in each Codex folder (CX2; `CodexFileRow` holds every decision and
/// `CodexMessageToolsProfileStore` every disk read and write, off the main actor). With Codex automation off and no file
/// there is no row, and the section doesn't show.
@MainActor
@Observable
final class CodexFileModel {
  private(set) var rows: [CodexFileRow] = []
  /// What the last click on a row's button said, by its Codex folder.
  private(set) var notes: [String: String] = [:]

  private var planner: AgentAutomationLaunchPlanner?
  private var settings = AutomationSettings.standard
  private var testHome: String?

  func refresh(planner: AgentAutomationLaunchPlanner?, toolchain: AgentToolchain, settings: AutomationSettings) async {
    self.planner = planner
    self.settings = settings
    testHome = toolchain.codexTestHome
    await reread()
  }

  func addAgain(_ row: CodexFileRow) async {
    guard let store = planner?.codexProfiles else { return }
    let (home, settings, testHome) = (row.codexHome, settings, testHome)
    let state = await Task.detached {
      store.addAgain(codexHome: home, codexWritesEnabled: settings.codexWritesEnabled, testHome: testHome)
    }.value
    notes[home] = CodexMessageToolsProfileText.note(forAdd: state)
    await reread()
  }

  func remove(_ row: CodexFileRow) async {
    guard let store = planner?.codexProfiles else { return }
    let home = row.codexHome
    let removal = await Task.detached { store.remove(codexHome: home) }.value
    notes[home] = CodexMessageToolsProfileText.note(for: removal)
    await reread()
  }

  private func reread() async {
    guard let planner else {
      rows = []
      return
    }
    let settings = settings
    rows = await Task.detached { planner.codexFileRows(settings: settings) }.value
  }
}

struct CodexFileSection: View {
  let model: CodexFileModel

  var body: some View {
    if !model.rows.isEmpty {
      Section {
        ForEach(model.rows) { row in
          CodexFileRowView(row: row, note: model.notes[row.codexHome], model: model)
        }
      } header: {
        Text(CodexMessageToolsProfileText.sectionTitle)
      } footer: {
        Text(CodexMessageToolsProfileText.footer)
      }
    }
  }
}

private struct CodexFileRowView: View {
  let row: CodexFileRow
  let note: String?
  let model: CodexFileModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("\(row.accountName): \(row.status)")
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if !row.userLines.isEmpty {
        Text(row.userLines.joined(separator: "\n"))
          .font(.body.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      ForEach(row.setAsideNotes, id: \.self) { line in
        SettingsNote(text: line, isError: true)
      }
      if let note {
        SettingsNote(text: note, isError: true)
      }
      if row.showsAdd {
        Button(CodexMessageToolsProfileText.addButton) { Task { await model.addAgain(row) } }
      }
      if row.showsRemove {
        Button(CodexMessageToolsProfileText.removeButton) { Task { await model.remove(row) } }
      }
    }
  }
}
