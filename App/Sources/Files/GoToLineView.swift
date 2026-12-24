import SwiftUI

/// The go-to-line prompt (⌘L): a single number field over the active buffer. Return (or "Go") jumps;
/// Escape (or "Cancel") dismisses without moving the caret. `model.commitGoToLine()` does the actual
/// parsing/clamping/jump — this view only collects the raw text.
struct GoToLineView: View {
  var model: FileWorkspaceViewModel

  @FocusState private var fieldFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Go to Line")
        .font(.headline)

      TextField("Line number", text: inputBinding)
        .textFieldStyle(.roundedBorder)
        .frame(width: 160)
        .focused($fieldFocused)
        .onSubmit { model.commitGoToLine() }

      HStack {
        Spacer()
        Button("Cancel") { model.cancelGoToLine() }
          .keyboardShortcut(.escape, modifiers: [])
        Button("Go") { model.commitGoToLine() }
          .keyboardShortcut(.return, modifiers: [])
          .disabled(!isValidInput)
      }
    }
    .padding(16)
    .frame(width: 240)
    .onAppear { fieldFocused = true }
  }

  private var inputBinding: Binding<String> {
    Binding(get: { model.goToLineInput }, set: { model.goToLineInput = $0 })
  }

  private var isValidInput: Bool {
    Int(model.goToLineInput.trimmingCharacters(in: .whitespaces)) != nil
  }
}
