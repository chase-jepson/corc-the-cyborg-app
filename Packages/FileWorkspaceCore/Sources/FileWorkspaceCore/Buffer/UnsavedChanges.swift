import DocumentCore
import Foundation

// Unsaved editor tabs when the app quits, a project leaves Recents, or one tab closes. Each project
// keeps its tabs while the app runs (`ProjectWorkspaces`), so any of these would silently throw away
// unsaved edits. The app asks first — Save All (or Save, for one tab), Don't Save, or Cancel — and this
// file holds the parts of that which are not UI: which tabs are dirty, saving through the normal save
// path, whether the quit may go ahead, and the text. Switching projects and closing the window lose
// nothing, so they never ask.

/// What goes ahead if the user lets it: quitting asks about every project's unsaved tabs; removing a
/// project from Recents (or Clear Recent Projects) about the tabs of the projects it removes.
public enum UnsavedChangesAction: Sendable, Equatable {
  case quit
  case removeFromRecents
}

/// The user's answer to the unsaved-changes alert.
public enum UnsavedChangesChoice: Sendable, Equatable {
  case saveAll
  case dontSave
  case cancel

  /// The unsaved-changes alert's buttons, in the order the alert adds them. As with the close-tab
  /// prompt, the alert answers with the position of the button pressed, so this order IS the answer:
  /// the App builds the alert from this list and reads the answer back with `forButton(at:)`.
  public static let promptButtons: [UnsavedChangesPromptButton] = [
    UnsavedChangesPromptButton(title: "Save All", key: .returnKey, choice: .saveAll),
    UnsavedChangesPromptButton(title: "Don’t Save", key: .commandD, choice: .dontSave),
    UnsavedChangesPromptButton(title: "Cancel", key: .escape, choice: .cancel),
  ]

  /// The answer for the button at `index` in `promptButtons` (0 is the first one added). Any other
  /// index — the alert ended some other way — is Cancel, which changes nothing.
  public static func forButton(at index: Int) -> UnsavedChangesChoice {
    promptButtons.indices.contains(index) ? promptButtons[index].choice : .cancel
  }
}

/// One button of the unsaved-changes alert: its title, its key, and the answer it gives.
public struct UnsavedChangesPromptButton: Sendable, Equatable {
  public let title: String
  public let key: TabClosePromptButton.Key
  public let choice: UnsavedChangesChoice
}

/// A dirty file Save or Save All could not save. Any failure calls the close off.
public struct UnsavedSaveFailure: Error, Sendable, Equatable {
  public enum Reason: Sendable, Equatable {
    /// The file changed on disk since it was opened; nothing was written (the save guard refused).
    case conflict(Conflict)
    /// The save threw, e.g. the file is locked or its folder not writable.
    case error(String)
    /// The save asks first (the file is read-only, or gone): nothing was written. It is answered from
    /// the editor; Save All never answers it for the user.
    case question(SaveQuestion)
  }

  public let url: URL
  public let reason: Reason
  /// The project whose tab it was, once known (`inProject`). A file can be open in two nested projects
  /// (qa5 and qa5/repo); the alert must name the one whose tab holds the edits (QA pass 5 B4).
  public let projectRoot: URL?

  public init(url: URL, reason: Reason, projectRoot: URL? = nil) {
    self.url = url
    self.reason = reason
    self.projectRoot = projectRoot
  }

  /// This failure, as a tab of the project at `root`.
  public func inProject(_ root: URL) -> UnsavedSaveFailure {
    UnsavedSaveFailure(url: url, reason: reason, projectRoot: root)
  }
}

/// Whether the quit or the removal may go ahead.
public enum UnsavedChangesResolution: Sendable, Equatable {
  case proceed
  /// Stay open. `failures` is empty when the user cancelled.
  case stayOpen(failures: [UnsavedSaveFailure])

  /// `saveAll` runs only for `.saveAll`, and must save every dirty file — the action goes ahead only
  /// when nothing failed.
  public static func resolve(
    _ choice: UnsavedChangesChoice, saveAll: () -> [UnsavedSaveFailure]
  ) -> UnsavedChangesResolution {
    switch choice {
    case .cancel:
      return .stayOpen(failures: [])
    case .dontSave:
      return .proceed
    case .saveAll:
      let failures = saveAll()
      return failures.isEmpty ? .proceed : .stayOpen(failures: failures)
    }
  }
}

/// What closing one tab must do. Every close path (the tab's ×, ⌘W, Window ▸ Close Tab) goes through
/// this, so a tab with unsaved edits is never closed without asking.
public enum TabCloseRequest: Sendable, Equatable {
  case close
  /// Unsaved edits: ask before discarding them.
  case confirmDiscard
  case notOpen
}

/// The user's answer to the close-tab prompt: Save (Return), Don't Save (⌘D) or Cancel (Esc).
public enum TabCloseChoice: Sendable, Equatable {
  case save
  case dontSave
  case cancel

  /// The close-tab prompt's buttons, in the order the alert adds them. An alert answers with the
  /// position of the button pressed, so this order IS the answer: the App builds the alert from this
  /// list and reads the answer back with `forButton(at:)`, never with an order of its own.
  public static let promptButtons: [TabClosePromptButton] = [
    TabClosePromptButton(title: "Save", key: .returnKey, choice: .save),
    TabClosePromptButton(title: "Don’t Save", key: .commandD, choice: .dontSave),
    TabClosePromptButton(title: "Cancel", key: .escape, choice: .cancel),
  ]

  /// The answer for the button at `index` in `promptButtons` (0 is the first one added). Any other
  /// index — the alert ended some other way — is Cancel, which changes nothing.
  public static func forButton(at index: Int) -> TabCloseChoice {
    promptButtons.indices.contains(index) ? promptButtons[index].choice : .cancel
  }
}

/// One button of the close-tab prompt: its title, its key, and the answer it gives.
public struct TabClosePromptButton: Sendable, Equatable {
  public enum Key: Sendable, Equatable {
    case returnKey
    /// ⌘D
    case commandD
    case escape
  }

  public let title: String
  public let key: Key
  public let choice: TabCloseChoice
}

/// What the answer did to the tab.
public enum TabCloseOutcome: Sendable, Equatable {
  /// The tab closed: its file was saved first, or the answer was Don't Save.
  case closed
  /// The tab stays open with its edits. `failure` says why Save wrote nothing; nil after Cancel.
  case keptOpen(failure: UnsavedSaveFailure?)
}

extension EditorTabs {
  public func closeRequest(for url: URL) -> TabCloseRequest {
    guard let buffer = buffer(for: url) else { return .notOpen }
    return buffer.isDirty ? .confirmDiscard : .close
  }

  /// The open files with unsaved edits, in tab order.
  public var dirtyURLs: [URL] { buffers.filter(\.isDirty).map(\.url) }

  /// Saves every dirty tab through `saver` — the same fail-closed save as ⌘S, so a file changed on
  /// disk is refused as a conflict, never overwritten. Tries every dirty tab even after a failure.
  /// Returns the tabs with each saved buffer replaced, and what could not be saved.
  public func savingAllDirty(
    with saver: EditorBufferSaver
  ) -> (tabs: EditorTabs, failures: [UnsavedSaveFailure]) {
    var tabs = self
    var failures: [UnsavedSaveFailure] = []
    for buffer in buffers where buffer.isDirty {
      switch Self.save(buffer, with: saver) {
      case .success(let saved): tabs = tabs.replacing(saved)
      case .failure(let failure): failures.append(failure)
      }
    }
    return (tabs, failures)
  }

  /// Saves the tab for `url` through `saver` — the same fail-closed save as ⌘S — then closes it. The
  /// tab closes only when the save wrote the file: a file changed on disk (a conflict) or a save that
  /// throws keeps the tab, still dirty, and returns why. A tab with nothing to save just closes. Works
  /// on a tab that is not the active one; closing it never changes the active tab.
  public func savingAndClosing(
    _ url: URL, with saver: EditorBufferSaver
  ) -> (tabs: EditorTabs, failure: UnsavedSaveFailure?) {
    guard let buffer = buffer(for: url), buffer.isDirty else { return (closing(url), nil) }
    switch Self.save(buffer, with: saver) {
    case .success: return (closing(url), nil)
    case .failure(let failure): return (self, failure)
    }
  }

  /// Answers the close-tab prompt for `url`. Cancel changes nothing. Don't Save closes the tab and
  /// writes nothing. Save is `savingAndClosing`: the tab closes only when its file was written.
  public func answeringClosePrompt(
    for url: URL, _ choice: TabCloseChoice, saver: EditorBufferSaver
  ) -> (tabs: EditorTabs, outcome: TabCloseOutcome) {
    switch choice {
    case .cancel:
      return (self, .keptOpen(failure: nil))
    case .dontSave:
      return (closing(url), .closed)
    case .save:
      let (tabs, failure) = savingAndClosing(url, with: saver)
      return (tabs, failure.map { .keptOpen(failure: $0) } ?? .closed)
    }
  }

  /// One dirty buffer through `saver`: the saved buffer, or why nothing was written.
  private static func save(
    _ buffer: EditorBuffer, with saver: EditorBufferSaver
  ) -> Result<EditorBuffer, UnsavedSaveFailure> {
    do {
      switch try saver.save(buffer) {
      case .saved(let saved): return .success(saved)
      case .conflict(let conflict): return .failure(UnsavedSaveFailure(url: buffer.url, reason: .conflict(conflict)))
      case .mustAsk(let question): return .failure(UnsavedSaveFailure(url: buffer.url, reason: .question(question)))
      case .mustSaveElsewhere:
        return .failure(UnsavedSaveFailure(url: buffer.url, reason: .question(.missing(isFolderThere: false))))
      }
    } catch {
      return .failure(UnsavedSaveFailure(url: buffer.url, reason: .error(error.localizedDescription)))
    }
  }
}

/// One unsaved file as the alert names it: its path inside its project, or its name if it is outside.
public struct UnsavedFile: Sendable, Equatable {
  public let url: URL
  public let projectRoot: URL

  public init(url: URL, projectRoot: URL) {
    self.url = url
    self.projectRoot = projectRoot
  }

  /// A separating slash belongs to the prefix exactly once, including when the project is the filesystem root.
  private var relativePath: String? {
    let root = projectRoot.standardizedFileURL.path
    let prefix = root.hasSuffix("/") ? root : root + "/"
    let path = url.standardizedFileURL.path
    guard path.count > prefix.count, path.hasPrefix(prefix) else { return nil }
    return String(path.dropFirst(prefix.count))
  }

  public var displayName: String { relativePath ?? url.lastPathComponent }

  /// Whether the file is inside its project's folder.
  public var isInsideProject: Bool { relativePath != nil }

  /// The project's name, as the project menu shows it (its folder's name).
  public var projectName: String { projectRoot.lastPathComponent }

  /// `displayName` after its project's name, for a list that spans projects.
  public var nameWithProject: String { "\(projectName) — \(displayName)" }
}

/// The alert text: the question, the files, and what a failed Save All means.
public enum UnsavedChangesText {
  /// Files listed by name before the rest are counted ("and 3 more").
  static let listedFileLimit = 8

  /// Under every unsaved-changes question.
  public static let changesLostNote = "If you don’t save, your changes will be lost."

  public static func question(for files: [UnsavedFile], action: UnsavedChangesAction) -> String {
    let what = files.count == 1 ? "“\(files[0].url.lastPathComponent)”" : "\(files.count) files"
    return "Do you want to save the changes to \(what) before \(verb(action, files: files))?"
  }

  /// Files the Worktrees refusal names before the rest are counted ("and 2 more").
  static let refusalFileLimit = 3

  /// Why the Worktrees sheet removed nothing: editor tabs hold unsaved edits to files inside the copy
  /// (`inside`), or on links outside it that point in (`pointingIn`: they would dangle). Names the
  /// project and up to `refusalFileLimit` files, so the tabs can be found.
  public static func copyRemovalRefusal(inside: [UnsavedFile], pointingIn: [UnsavedFile]) -> String {
    let files = inside + pointingIn
    let isOne = files.count == 1
    let reach: String =
      if pointingIn.isEmpty { isOne ? "It is inside this copy" : "They are inside this copy" }
      else if inside.isEmpty { isOne ? "It points into this copy" : "They point into this copy" }
      else { "They are inside this copy or point into it" }
    return "\(heldFiles(files)) \(reach), so nothing was removed. Save or close \(isOne ? "its tab" : "their tabs") "
      + "first."
  }

  /// The Worktrees row's note while editor tabs hold unsaved edits to files in the copy, or on links
  /// that point into it: why the row offers no Remove yet (QA pass 5 B5: it said "Ready to remove."
  /// and Remove only then refused). Names the project and up to `refusalFileLimit` files.
  public static func copyRowBlock(_ files: [UnsavedFile]) -> String {
    let isOneProject = projectCount(files) == 1
    var names = files.prefix(refusalFileLimit).map { file in
      isOneProject ? "“\(file.displayName)”" : "“\(file.displayName)” in “\(file.projectName)”"
    }
    if files.count > refusalFileLimit { names.append("\(files.count - refusalFileLimit) more") }
    let place = isOneProject ? " in “\(files.first?.projectName ?? "")”" : ""
    let tabs = files.count == 1 ? "its tab" : "their tabs"
    return "Has unsaved edits\(place): \(listedWithAnd(names)). Save or close \(tabs) to remove this copy."
  }

  /// "“a.swift” in project “p” has unsaved changes in the editor." For more files, the count and up to
  /// `refusalFileLimit` names: after the project when they share one, else each with its own, and the
  /// rest counted with the projects they are in.
  private static func heldFiles(_ files: [UnsavedFile]) -> String {
    let changes = "unsaved changes in the editor"
    if files.count == 1, let file = files.first {
      return "“\(file.displayName)” in project “\(file.projectName)” has \(changes)."
    }
    let isOneProject = projectCount(files) == 1
    var names = files.prefix(refusalFileLimit).map { file in
      isOneProject ? "“\(file.displayName)”" : "“\(file.displayName)” in “\(file.projectName)”"
    }
    let rest = Array(files.dropFirst(refusalFileLimit))
    if !rest.isEmpty {
      names.append("\(rest.count) more" + (isOneProject ? "" : " in \(listedWithAnd(projectNames(rest)))"))
    }
    let subject = isOneProject ? "\(files.count) files in project “\(files[0].projectName)”" : "\(files.count) files"
    return "\(subject) have \(changes): \(listedWithAnd(names))."
  }

  /// Each project's name once, quoted, in the order its first file comes.
  private static func projectNames(_ files: [UnsavedFile]) -> [String] {
    var seen: Set<String> = []
    return files.compactMap { file in
      seen.insert(file.projectRoot.standardizedFileURL.path).inserted ? "“\(file.projectName)”" : nil
    }
  }

  /// "a", "a and b", "a, b and c".
  private static func listedWithAnd(_ items: [String]) -> String {
    guard items.count > 1, let last = items.last else { return items.first ?? "" }
    return items.dropLast().joined(separator: ", ") + " and " + last
  }

  /// The close-tab prompt's question: the file as its tab names it.
  public static func closeTabQuestion(for url: URL) -> String {
    "Do you want to save the changes to “\(url.lastPathComponent)”?"
  }

  /// The files, one per line, up to `listedFileLimit`. Files from more than one project — quitting asks
  /// about every project's — are grouped under their project's name, and every project is named, even
  /// one whose files are all past the limit: the one answer covers them all.
  public static func details(for files: [UnsavedFile]) -> String {
    let lines = projectCount(files) > 1 ? groupedLines(files) : flatLines(files)
    return (lines + ["", changesLostNote]).joined(separator: "\n")
  }

  private static func flatLines(_ files: [UnsavedFile]) -> [String] {
    let listed = files.prefix(listedFileLimit).map { "• \($0.displayName)" }
    return listed + (files.count > listedFileLimit ? ["and \(files.count - listedFileLimit) more"] : [])
  }

  /// "alpha:" then its files; past the limit, "• and 3 more", or "beta: 4 files" for a project none of
  /// whose files fit.
  private static func groupedLines(_ files: [UnsavedFile]) -> [String] {
    var roots: [String] = []
    var groups: [String: [UnsavedFile]] = [:]
    for file in files {
      let root = file.projectRoot.standardizedFileURL.path
      if groups[root] == nil { roots.append(root) }
      groups[root, default: []].append(file)
    }
    var budget = listedFileLimit
    return roots.flatMap { root -> [String] in
      let group = groups[root] ?? []
      let name = group.first?.projectName ?? ""
      let shown = min(budget, group.count)
      budget -= shown
      guard shown > 0 else { return ["\(name): \(group.count == 1 ? "1 file" : "\(group.count) files")"] }
      let more = group.count > shown ? ["• and \(group.count - shown) more"] : []
      return ["\(name):"] + group.prefix(shown).map { "• \($0.displayName)" } + more
    }
  }

  public static func failureTitle(for action: UnsavedChangesAction) -> String {
    switch action {
    case .quit: return "Corc did not quit."
    case .removeFromRecents: return "Nothing was removed from Recents."
    }
  }

  /// One line per failed file, then what to do next. With more than one project in `projectRoots`, each
  /// file says which project it is in.
  public static func failureDetails(_ failures: [UnsavedSaveFailure], projectRoots: [URL]) -> String {
    let lines = failures.map { failure -> String in
      let name = displayName(failure, projectRoots: projectRoots)
      switch failure.reason {
      case .conflict:
        return "• \(name) changed on disk since you opened it, so it was not overwritten. Save it from the editor to reconcile."
      case .error(let message):
        return "• \(name) could not be saved: \(message)"
      case .question(.readOnly), .question(.replacingReadOnly):
        return "• \(name) is read-only, so it was not overwritten. Save it from the editor to choose."
      case .question(.missing):
        return "• \(name) is no longer in its folder. Save it from the editor to put it back or save it elsewhere."
      }
    }
    let plural = failures.count == 1 ? "This file was" : "These files were"
    return (["\(plural) not saved:"] + lines).joined(separator: "\n")
  }

  /// The file named inside the project whose tab it was, when the failure knows it; else inside the
  /// project that holds it most closely (the shortest name); its file name alone when no project holds
  /// it. With more than one project in `projectRoots`, after its project's name.
  private static func displayName(_ failure: UnsavedSaveFailure, projectRoots: [URL]) -> String {
    let isManyProjects = Set(projectRoots.map(\.standardizedFileURL.path)).count > 1
    if let root = failure.projectRoot {
      let file = UnsavedFile(url: failure.url, projectRoot: root)
      return isManyProjects ? file.nameWithProject : file.displayName
    }
    let url = failure.url
    let files = projectRoots.map { UnsavedFile(url: url, projectRoot: $0) }
    guard let file = files.filter(\.isInsideProject).min(by: { $0.displayName.count < $1.displayName.count })
    else { return url.lastPathComponent }
    return isManyProjects ? file.nameWithProject : file.displayName
  }

  private static func projectCount(_ files: [UnsavedFile]) -> Int {
    Set(files.map(\.projectRoot.standardizedFileURL.path)).count
  }

  private static func verb(_ action: UnsavedChangesAction, files: [UnsavedFile]) -> String {
    switch action {
    case .quit:
      return "quitting"
    case .removeFromRecents:
      let projects = projectCount(files)
      guard projects > 1 else { return "removing “\(files.first?.projectName ?? "")” from Recents" }
      return "removing \(projects) projects from Recents"
    }
  }
}
