import AppKit
import FileWorkspaceCore

/// The questions a save asks first (`SaveQuestion`, owner rulings R7 and R9, 2026-10-02): "“name” is
/// read-only." (Overwrite, Cancel) and "“name” is no longer in its folder." (Save Here Again, Save As…,
/// Cancel). The text, the buttons, their keys and their order are FileWorkspaceCore's, where they are
/// tested; the alert answers with a button's position, read back through `answer(forButtonAt:)`. What
/// each answer does is `FileWorkspaceViewModel`'s `answer(_:for:closingAfter:)`. A sheet on the workspace
/// window, as the close-tab prompt is, so the window's sheet tracking (`MainWindowSheets`) keeps project
/// switches off while it shows.
@MainActor
enum SaveQuestionPrompt {
  /// Asks `question` about `url`, then calls `answer` once. Without a window it asks in an app-modal alert.
  static func ask(
    _ question: SaveQuestion, about url: URL, in window: NSWindow?,
    answer: @escaping @MainActor (SaveAnswer) -> Void
  ) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = question.title(for: url)
    alert.informativeText = question.message
    for button in question.promptButtons {
      let added = alert.addButton(withTitle: button.title)
      if let key = button.key { PromptButtonKey.bind(key, to: added) }
    }
    let answerFor = { (response: NSApplication.ModalResponse) in
      question.answer(forButtonAt: response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
    }
    guard let window else { return answer(answerFor(alert.runModal())) }
    alert.beginSheetModal(for: window) { response in answer(answerFor(response)) }
  }
}

/// Save As (File ▸ Save As…, R24, and for a tab whose file is gone, R9): the standard save panel, as a
/// sheet on the workspace window, starting with the file's name in `folder`, and `message` above it
/// when it says why the panel opened (`SaveElsewhereReason`). Replacing a file that is there is the
/// panel's own question.
@MainActor
enum SaveAsPanel {
  /// Calls `chosen` once: the place picked, or nil after Cancel.
  static func ask(
    for url: URL, startingIn folder: URL?, message: String?, in window: NSWindow?,
    chosen: @escaping @MainActor (URL?) -> Void
  ) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = url.lastPathComponent
    panel.directoryURL = folder
    if let message { panel.message = message }
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    guard let window else { return chosen(panel.runModal() == .OK ? panel.url : nil) }
    panel.beginSheetModal(for: window) { response in chosen(response == .OK ? panel.url : nil) }
  }
}
