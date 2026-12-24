import CommandOSShell
import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// Add Starter Playbooks… (plan §3.11, §4): the 4 starters, checked, each with the folder it adds. A
/// folder that is already there is shown and never added again (the service skips it too, PB3 #8).
/// The added playbooks start Off (D11) and live in the repository, so the sheet says to commit them.
struct AddStarterPlaybooksSheet: View {
  let playbooks: any PlaybooksProviding
  let project: ProjectContext
  @Environment(\.dismiss) private var dismiss
  /// nil while loading.
  @State private var options: [PlaybookStarterOption]?
  @State private var chosen: Set<String> = []
  @State private var problem: String?
  @State private var isAdding = false
  @FocusState private var isAddFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Add Starter Playbooks")
          .font(.title2.weight(.semibold))
        Text(
          "Adds these playbooks to \(project.name). They start Off: nothing runs until you turn one on. They are "
            + "files in the project, so commit them to keep them.")
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      list
      if let problem {
        PlaybookNoteLine(note: PlaybookNote(.problem, problem))
      }
      HStack {
        Spacer()
        // Return adds and Esc cancels, like the app's other sheets (QA pass 3 B5).
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(addTitle, action: add)
          .keyboardShortcut(.defaultAction)
          .disabled(chosen.isEmpty || isAdding)
          .focused($isAddFocused)
      }
    }
    .padding(20)
    .frame(width: 480)
    .cockpitSheet()
    // The starters can load (about 1 ms) before the sheet's window is key, and a focus request made
    // then is dropped: the window's first focus went to Cancel. Default focus covers that order; the
    // request below covers a slower load, when Add was still disabled as the window became key.
    .defaultFocus($isAddFocused, true)
    .task { await load() }
    // Full Keyboard Access (QA pass 4 LOW-2): focus went to Cancel, the only control that could take
    // it while the starters loaded, so Space cancelled. Add takes it once they load and it is enabled.
    // Only then, so a later uncheck-and-recheck never pulls focus off a toggle.
    .onChange(of: options) { _, loaded in
      if loaded != nil, !chosen.isEmpty { isAddFocused = true }
    }
  }

  @ViewBuilder
  private var list: some View {
    if let options {
      if options.isEmpty {
        Text(PlaybooksWindow.startersUnavailable)
          .foregroundStyle(.secondary)
      } else {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(options) { option in
            Toggle(isOn: isChosen(option)) {
              VStack(alignment: .leading, spacing: 2) {
                Text(option.name)
                  .fontWeight(.semibold)
                Text(option.role)
                  .foregroundStyle(.secondary)
                Text(option.isAlreadyThere ? "\(folder(option)) is already there" : "Adds \(folder(option))")
                  .font(.caption.monospaced())
                  .foregroundStyle(.secondary)
              }
            }
            .disabled(option.isAlreadyThere)
          }
        }
      }
    } else {
      ProgressView()
        .controlSize(.small)
    }
  }

  private var addTitle: String {
    chosen.count == 1 ? "Add 1 Playbook" : "Add \(chosen.count) Playbooks"
  }

  /// `.commandos/playbooks/<id>/`, from the project folder.
  private func folder(_ option: PlaybookStarterOption) -> String {
    let root = project.url.path
    let path = option.folder.path
    let relative = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    return relative.hasSuffix("/") ? relative : relative + "/"
  }

  private func isChosen(_ option: PlaybookStarterOption) -> Binding<Bool> {
    Binding(
      get: { chosen.contains(option.id) },
      set: { isOn in
        if isOn { chosen.insert(option.id) } else { chosen.remove(option.id) }
      })
  }

  private func load() async {
    do {
      let options = try await playbooks.starterOptions(for: project)
      self.options = options
      chosen = Set(options.filter { !$0.isAlreadyThere }.map(\.id))
    } catch {
      options = []
      problem = error.localizedDescription
    }
  }

  private func add() {
    let ids = (options ?? []).map(\.id).filter(chosen.contains)
    isAdding = true
    Task {
      do {
        _ = try await playbooks.addStarters(ids, to: project)
        playbooks.rescan()
        dismiss()
      } catch {
        problem = error.localizedDescription
        isAdding = false
      }
    }
  }
}
