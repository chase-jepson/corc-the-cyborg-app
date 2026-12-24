import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI

/// Extra exact names hidden in the Files tree and project content search.
struct FilesSettingsTab: View {
  @Environment(AppModel.self) private var model
  @State private var newName = ""

  var body: some View {
    Form {
      Section {
        HStack {
          TextField("Name", text: $newName)
            .onSubmit(addName)
          Button("Add") { addName() }
            .disabled(HiddenFileNames.normalized([newName]).isEmpty)
        }
        ForEach(model.settings.filesHiddenNames, id: \.self) { name in
          HStack {
            Text(name)
            Spacer()
            Button("Remove") {
              model.settings.filesHiddenNames.removeAll { $0 == name }
            }
            .accessibilityLabel("Remove \(name)")
          }
        }
      } header: {
        Text("Additional hidden names")
      } footer: {
        Text("The six built-in names stay hidden. Add exact file or folder names, not paths. Gitignored entries remain visible but dimmed in Files; project content search skips them.")
      }
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
  }

  private func addName() {
    guard let name = HiddenFileNames.normalized([newName]).first else { return }
    model.settings.filesHiddenNames.append(name)
    newName = ""
  }
}
