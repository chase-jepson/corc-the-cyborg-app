import Foundation

/// What a save asks before it writes (owner rulings R7 and R9, 2026-10-02). Nothing is written until
/// the user answers, and Cancel keeps the edits in their tab, unsaved.
public enum SaveQuestion: Sendable, Equatable {
  /// The user may not write the file: its permissions say so (a mode such as 0444, an access list), or
  /// it belongs to someone else. Overwrite saves it through the usual save, and its mode stays as it
  /// was; an access list or another owner does not.
  case readOnly
  /// Save As chose another file there, and the user may not write it, or even read it (review-saveas
  /// LOW-2, LOW-2b). The same question as `readOnly`, but Overwrite replaces the whole file with the
  /// tab's text, and its mode stays as it was.
  case replacingReadOnly
  /// Nothing is at the file's path any more: it was deleted, or moved or renamed (or
  /// the file a link points to was). Save Here Again saves it again there, as a new file with the mode
  /// it had. `isFolderThere` is false when its folder is gone too: Save Here Again then asks where to
  /// save it (Save As), as it does for a link that now points out of the project.
  case missing(isFolderThere: Bool)

  /// The alert's title: the file as its tab names it, then what is wrong.
  public func title(for url: URL) -> String {
    let name = "“\(url.lastPathComponent)”"
    switch self {
    case .readOnly, .replacingReadOnly: return "\(name) is read-only."
    case .missing: return "\(name) is no longer in its folder."
    }
  }

  /// Under the title: what happened, and what each answer does.
  public var message: String {
    switch self {
    case .readOnly:
      return "Overwrite saves your changes to it anyway. The file keeps its permission mode."
    case .replacingReadOnly:
      return "Overwrite replaces it with this tab’s text. The file keeps its permission mode."
    case .missing(isFolderThere: true):
      return "It was deleted, moved or renamed. Your text is still here. "
        + "Save Here Again saves it as a new file in the same place. Finder tags are not kept."
    case .missing(isFolderThere: false):
      return "Its folder is gone too. Your text is still here. Save Here Again asks where to save it."
    }
  }

  /// The alert's buttons, in the order the alert adds them. An alert answers with the position of the
  /// button pressed, so this order IS the answer: the App builds the alert from this list and reads the
  /// answer back with `answer(forButtonAt:)`.
  public var promptButtons: [SavePromptButton] {
    switch self {
    case .readOnly, .replacingReadOnly:
      return [
        SavePromptButton(title: "Overwrite", key: .returnKey, answer: .overwrite),
        SavePromptButton(title: "Cancel", key: .escape, answer: .cancel),
      ]
    case .missing:
      return [
        SavePromptButton(title: "Save Here Again", key: .returnKey, answer: .saveHereAgain),
        SavePromptButton(title: "Save As…", key: nil, answer: .saveAs),
        SavePromptButton(title: "Cancel", key: .escape, answer: .cancel),
      ]
    }
  }

  /// The answer for the button at `index` in `promptButtons` (0 is the first one added). Any other
  /// index — the alert ended some other way — is Cancel, which writes nothing.
  public func answer(forButtonAt index: Int) -> SaveAnswer {
    let buttons = promptButtons
    return buttons.indices.contains(index) ? buttons[index].answer : .cancel
  }
}

/// The user's answer to a `SaveQuestion`.
public enum SaveAnswer: Sendable, Equatable {
  /// Read-only: save over the file anyway (`EditorBufferSaver.save(_:overwritingReadOnly:)`).
  case overwrite
  /// Missing: put the file back at its path (`EditorBufferSaver.saveAgain`).
  case saveHereAgain
  /// Missing: choose a new place in a save panel (`EditorTabs.savingAs`). The tab follows the file.
  case saveAs
  case cancel
}

/// Why Save Here Again does not put the file back, and Save As asks where to save it instead.
public enum SaveElsewhereReason: Sendable, Equatable {
  /// The file's folder is gone too.
  case folderGone
  /// The place is not inside the project: a link there, or a folder on the way, now leads out of it.
  case outsideProject

  /// The Save As panel's message: why it asks.
  public func panelMessage(for url: URL) -> String {
    let name = "“\(url.lastPathComponent)”"
    switch self {
    case .folderGone:
      return "The folder that held \(name) is gone. Choose where to save it."
    case .outsideProject:
      return "\(name) would be saved outside the project, so Corc won’t put it back there. "
        + "Choose where to save it."
    }
  }
}

/// One button of a save question's alert: its title, its key (nil: none of its own), and its answer.
public struct SavePromptButton: Sendable, Equatable {
  public let title: String
  public let key: TabClosePromptButton.Key?
  public let answer: SaveAnswer
}

/// A save that will not write, whatever the user answers.
public enum SaveRefusal: Error, Sendable, Equatable, LocalizedError {
  /// The file is locked (Finder's Locked, or a system flag that forbids any change). Overwriting it
  /// would mean unlocking it, and a lock is a deliberate choice, so the save leaves that to the user.
  case locked(URL)
  /// Save As chose a file that another tab holds: two tabs would hold one file.
  case openInAnotherTab(URL)

  public var errorDescription: String? {
    switch self {
    case .locked(let url):
      return "“\(url.lastPathComponent)” is locked. Unlock it in the Finder (File ▸ Get Info), then save again."
    case .openInAnotherTab(let url):
      return "“\(url.lastPathComponent)” is open in another tab. Close that tab, or choose another name."
    }
  }
}
