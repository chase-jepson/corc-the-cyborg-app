import DocumentCore
import FileWorkspaceCore
import Foundation

// Saving: File ▸ Save (⌘S), the questions a save asks first (R7, R9), Save As (File ▸ Save As…, R24, and
// a gone file's, R9), Save All for quit, and the conflict banner's choices. Moved from
// FileWorkspaceViewModel.swift as it was, so that file stays under 800 lines; the members it shares with
// that file are internal for it.
extension FileWorkspaceViewModel {
  /// File ▸ Save (⌘S) is on: a file is open, no save conflict shows (the banner's choices save), and no
  /// save question or close-tab prompt is waiting (a question would queue behind the prompt,
  /// review-saveas LOW-4). Reads only values that change when a tab opens, a conflict shows or a
  /// question is asked, not on every keystroke.
  var canSave: Bool { hasOpenTabs && conflict == nil && !isAskingAboutSave && pendingCloseURL == nil }

  func save() {
    guard let buffer = tabs.active, !isAskingAboutSave, pendingCloseURL == nil else { return }
    autoSaveNotices[buffer.url] = nil
    showSaveResult(for: buffer.url, closingAfter: false) { try saver.save(buffer) }
  }

  /// An automatic save never asks a question or opens Save As. The existing saver checks disk
  /// revisions, permissions and missing paths; every refusal leaves the edited buffer intact.
  func autoSave(_ buffer: EditorBuffer) {
    guard tabs.buffer(for: buffer.url) == buffer else { return }
    if isAskingAboutSave || pendingCloseURL != nil {
      deferAutoSave(buffer.url)
      return
    }
    switch tabs.autoSaving(buffer, with: saver) {
    case .saved(let saved):
      tabs = saved
      autoSaveNotices[buffer.url] = nil
      if tabs.active?.url == buffer.url { activeSaveCount += 1 }
      refreshTabsOnDisk()
    case .conflict(let found):
      autoSaveNotices[buffer.url] = nil
      if tabs.active?.url == buffer.url { conflict = found }
    case .needsManualSave:
      autoSaveNotices[buffer.url] = "Auto save needs your choice. Press ⌘S to review this file."
    case .failed:
      autoSaveNotices[buffer.url] = "Auto save could not write this file. Press ⌘S to review it."
    case .stale: break
    }
  }

  /// File ▸ Save As… (⇧⌘S, owner ruling R24) is on: a file is open, and no save question, Save As panel
  /// or close-tab prompt shows (a second panel would queue behind it, for a tab that may be gone by
  /// then). The menu item is also off while the window has any other sheet up (`MainWindowSheets`). The
  /// conflict banner leaves it on: Save As never writes the file that changed on disk, so it keeps both
  /// versions.
  var canSaveAs: Bool { hasOpenTabs && !isAskingAboutSave && pendingCloseURL == nil }

  /// File ▸ Save As… (⇧⌘S, R24): the active tab, clean or not, through the one Save As a gone file's
  /// question uses (R9). The tab follows the new file; the old one stays as it was last saved.
  func saveActiveTabAs() {
    guard canSaveAs, let url = tabs.active?.url else { return }
    saveAs(url, closingAfter: false)
  }

  /// What one save of the tab at `url` came to: saved (then closed, when the close-tab prompt's Save
  /// asked for it), the conflict banner, a question first (R7, R9), the Save As panel, or the error.
  /// Whatever fails writes nothing, and the tab keeps its edits.
  private func showSaveResult(for url: URL, closingAfter: Bool, _ save: () throws -> EditorSaveResult) {
    do {
      switch try save() {
      case .saved(let saved):
        tabs = tabs.replacing(saved)
        conflict = nil
        if tabs.active?.url == url { activeSaveCount += 1 }
        refreshTabsOnDisk()
        if closingAfter { showClosed(tabs.closing(url)) }
      case .conflict(let conflict):
        self.conflict = conflict
      case .mustAsk(let question):
        ask(question, about: url, closingAfter: closingAfter)
      case .mustSaveElsewhere(let reason):
        saveAs(url, closingAfter: closingAfter, because: reason)
      }
    } catch {
      alert = .couldNotSave(url, reason: error.localizedDescription)
    }
  }

  /// Asks `question` about the tab at `url`, brought forward so the user sees which file it is.
  func ask(_ question: SaveQuestion, about url: URL, closingAfter: Bool) {
    if tabs.active?.url != url { activate(url) }
    isAskingAboutSave = true
    SaveQuestionPrompt.ask(question, about: url, in: hostWindow) { answer in
      self.isAskingAboutSave = false
      self.answer(answer, for: url, closingAfter: closingAfter)
    }
  }

  /// The answer to a save question about the tab at `url`, applied to its text as it is now. Cancel
  /// writes nothing; the edits stay, unsaved. Overwrite and Save Here Again save through the usual
  /// safe save (`EditorBufferSaver`), so they too meet the conflict banner.
  private func answer(_ answer: SaveAnswer, for url: URL, closingAfter: Bool) {
    guard let buffer = tabs.buffer(for: url) else { return }
    switch answer {
    case .cancel: return
    case .overwrite: showSaveResult(for: url, closingAfter: closingAfter) { try saver.save(buffer, overwritingReadOnly: true) }
    case .saveHereAgain:
      showSaveResult(for: url, closingAfter: closingAfter) { try saver.saveAgain(buffer, within: project.url) }
    case .saveAs: saveAs(url, closingAfter: closingAfter)
    }
  }

  /// Save As for the tab at `url` (R9, and File ▸ Save As…, R24): the save panel — saying why it opened,
  /// when Save Here Again could not put the file back (`reason`) — then `writeSaveAs`. Cancel writes
  /// nothing. The tab's own file, chosen again, is saved as ⌘S saves it (`SaveAsChoice`): the write is
  /// that check's `else`, so the own file can never reach Save As's replace (review-saveas MED-1).
  private func saveAs(_ url: URL, closingAfter: Bool, because reason: SaveElsewhereReason? = nil) {
    isAskingAboutSave = true
    let folder = SaveAsFolder.start(for: url, projectRoot: project.url)
    let message = reason?.panelMessage(for: url)
    SaveAsPanel.ask(for: url, startingIn: folder, message: message, in: hostWindow) { chosen in
      self.isAskingAboutSave = false
      guard let chosen else { return }
      if SaveAsChoice.isOwnFile(chosen, ofTabAt: url) {
        guard let buffer = self.tabs.buffer(for: url) else { return }
        self.showSaveResult(for: url, closingAfter: closingAfter) { try self.saver.save(buffer) }
      } else {
        self.writeSaveAs(url, to: chosen, closingAfter: closingAfter, overwritingReadOnly: false)
      }
    }
  }

  /// Writes the tab at `url` to `chosen`, another file than its own (`EditorTabs.savingAs`); the tab then
  /// holds the new file, in the same place, with its caret and scroll kept. A read-only file there is
  /// asked about first, as ⌘S asks (R7, review-saveas LOW-2): Overwrite writes it, and it keeps its mode;
  /// Cancel writes nothing. A failed write shows why, and the tab keeps its text.
  private func writeSaveAs(_ url: URL, to chosen: URL, closingAfter: Bool, overwritingReadOnly: Bool) {
    do {
      let result = try tabs.savingAs(
        url, to: chosen, within: project.url, with: saver, overwritingReadOnly: overwritingReadOnly)
      switch result {
      case .saved(let saved):
        // Before the tabs move: their change drops the state of every URL no longer open.
        viewStates = viewStates.retargeting(movedFrom: url, to: chosen)
        tabs = saved
        conflict = nil
        selectedFileURL = tabs.active?.url
        refreshTabsOnDisk()
        refreshActiveDisplay()
        if closingAfter {
          showClosed(tabs.closing(chosen))
        } else {
          // The tab's text view is rebuilt for its new file, taking keyboard focus with it, as a closed
          // tab's does: lost focus goes to the new one.
          WorkspaceKeyboardFocus.returnFocus(after: .tabClosed) { [weak self] in self?.hostWindow }
        }
      case .mustAsk(let question):
        isAskingAboutSave = true
        SaveQuestionPrompt.ask(question, about: chosen, in: hostWindow) { answer in
          self.isAskingAboutSave = false
          guard answer == .overwrite else { return }
          self.writeSaveAs(url, to: chosen, closingAfter: closingAfter, overwritingReadOnly: true)
        }
      }
    } catch {
      alert = .couldNotSave(url, reason: error.localizedDescription)
    }
  }

  // MARK: - Quit / Remove from Recents

  /// Saves every dirty tab through the same fail-closed save as ⌘S (Save All in the unsaved-changes
  /// alert). If a file could not be saved, its tab is brought forward — with the conflict banner when
  /// it changed on disk — and the failures are returned so the quit or removal is called off.
  func saveAllDirty() -> [UnsavedSaveFailure] {
    let activeURL = tabs.active.flatMap { tabs.isDirty($0.url) ? $0.url : nil }
    let (saved, failures) = tabs.savingAllDirty(with: saver)
    tabs = saved
    if let activeURL, !failures.contains(where: { $0.url == activeURL }) { activeSaveCount += 1 }
    if let first = failures.first {
      activate(first.url)
      if case .conflict(let conflict) = first.reason { self.conflict = conflict }
    }
    return failures
  }

  /// Shown in the conflict banner while it is the conflict the last choice failed on.
  var conflictNote: String? {
    guard let conflictFailure, conflictFailure.conflict == conflict else { return nil }
    return conflictFailure.message
  }

  func resolveConflict(choosing choice: ReconciliationChoice) {
    guard let buffer = tabs.active, let conflict else { return }
    switch reconciler.resolve(conflict, choosing: choice, for: buffer) {
    case .reloadedExternal(let reloaded):
      self.conflict = nil
      conflictFailure = nil
      tabs = tabs.replacing(reloaded)
      refreshActiveDisplay()
    case .readyToOverwrite(let ready):
      self.conflict = nil
      conflictFailure = nil
      tabs = tabs.replacing(ready)
      save()
    case .merged(let merged, let report):
      self.conflict = nil
      conflictFailure = nil
      tabs = tabs.replacing(merged)
      refreshActiveDisplay()
      if report.hasConflicts {
        alert = .mergedWithConflicts
      }
    case .diskUnreadable:
      // Nothing reloaded: the edits stay, and so does the choice.
      conflictFailure = (conflict, EditorConflictResolution.unreadableMessage(for: buffer.url))
    case .mergeRefusedInvalidUTF8:
      conflictFailure = (conflict, EditorConflictResolution.invalidUTF8MergeMessage(for: buffer.url))
    }
  }
}
