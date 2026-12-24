import AppKit
import CommandOSShell
import DocumentCore
import FileWorkspaceCore
import Foundation
import SettingsCore
import ThemeCore

/// Owns everything ONE project's file workspace needs: the live-updating file tree, the set of open
/// editor tabs (`EditorTabs`) with one active, find-in-file state, quick-open state, and the
/// debounced/backgrounded syntax highlighting for the ACTIVE buffer. One per project for the app's
/// lifetime (`FileWorkspaceViewModel.workspace(for:)`): switching projects keeps every project's tabs,
/// active tab and unsaved edits (owner ruling 2026-10-01). A project that is not shown is stopped — no
/// watcher, no tree, no text view — but its tabs, unsaved edits included, stay here.
///
/// Bytes (each buffer's `snapshot.source`) are always the save source of truth;
/// `displayedAttributedText` is a DISPLAY-only projection of the active buffer that `EditorDisplay`
/// computes but never persists — `EditorBufferSaver` only ever sees an `EditorBuffer`, which has no
/// field for styled text at all.
///
/// Edits are routed through `EditorTabs.applyingEdit(from:text:)`, which keys every change to the
/// origin URL the editor tagged it with and runs it through `EditorBuffer`'s fail-closed write guard.
/// A keystroke can only ever reach the tab whose URL it carries — never the active tab by assumption,
/// never another file's buffer. This is the sacred data-loss guard, preserved across tabs.
@MainActor
@Observable
final class FileWorkspaceViewModel {
  let project: ProjectContext

  private(set) var root: FileNode?
  var selectedFileURL: URL?
  // Not private: the save flow (`FileWorkspaceViewModel+Save.swift`) sets it too, and an extension in
  // another file can't reach a private member. Edits still reach a tab only through `applyingEdit`.
  var tabs = EditorTabs() {
    didSet {
      display.tabsChanged(tabs)
      if hasOpenTabs == tabs.isEmpty { hasOpenTabs = !tabs.isEmpty }
      if tabs.urls != oldValue.urls { viewStates = viewStates.keepingOnly(tabs.urls) }
      if hasUnsavedEdits != tabs.hasDirtyTabs {
        hasUnsavedEdits = tabs.hasDirtyTabs
        Self.unsavedEditsChanged()
      }
      rememberTabList()
    }
  }
  /// Whether any file is open. Changes only when the first tab opens or the last closes, so a view
  /// that folds the editor on it is not redrawn on every keystroke (which rewrites `tabs`).
  private(set) var hasOpenTabs = false
  /// Whether any tab has unsaved edits. Changes only when that flips, so the project menu's unsaved dot
  /// (`ProjectMenuMark`) is not redrawn on every keystroke.
  private(set) var hasUnsavedEdits = false
  /// The active buffer's text as the editor shows it — only ever written by `display`.
  var displayedAttributedText: NSAttributedString? { display.attributedText }
  /// Successful saves of the active buffer. `CodeEditorView` ends typing-undo coalescing when it moves.
  var activeSaveCount = 0
  /// Moves when the active buffer's text was replaced from outside the editor (Reload From Disk,
  /// Merge, a clean tab following the disk). `CodeEditorView` then adopts the buffer's text: styling
  /// only ever recolors the text on screen, so without it the old text stayed there, and the next
  /// keystroke wrote it back over the reloaded or merged bytes.
  var contentGeneration: Int { display.contentGeneration }
  /// The text the editor must hold for `contentGeneration`.
  var expectedScreenText: String? { display.expectedScreenText }
  /// The display projection of `tabs`: displayed text, content generation, and the rules that keep
  /// the screen and the buffer agreeing. Starts light; `EditorPaneView` reports the real appearance
  /// as soon as it appears.
  private let display = EditorDisplay(
    highlights: EditorHighlightController(
      highlighter: FileWorkspaceViewModel.highlighter, style: EditorStyle(appearance: .light)))
  /// One highlighter for every project's workspace: each theme's JavaScript engine loads once for the
  /// app, not once per remembered project. Safe to share for the reason overlapping highlights are
  /// (`HighlighterSyntaxHighlighter`): a built highlighter is never changed.
  private static let highlighter = HighlighterSyntaxHighlighter()
  var conflict: Conflict?
  /// Why the last reconciliation choice changed nothing, for the conflict it was chosen on.
  var conflictFailure: (conflict: Conflict, message: String)?
  /// The error alert showing, if any (`FileWorkspaceAlert`: what failed, then why).
  var alert: FileWorkspaceAlert?
  /// Set when the Trash could not take an item: the tree offers "Delete Permanently…" as a separate,
  /// explicit second confirm. Never acted on without that confirm.
  var permanentDeleteOffer: PermanentDeleteOffer?

  struct PermanentDeleteOffer: Equatable {
    let url: URL
    let reason: String
    /// The item as it was when the Trash refused. The erase only runs on this same item.
    let identity: ItemIdentity?
  }
  /// The dirty tab the close-tab prompt is asking about (`requestClose`); nil while no prompt shows.
  private(set) var pendingCloseURL: URL? { didSet { resumeDeferredAutoSaves() } }
  /// A save question (`SaveQuestionPrompt`) or the Save As panel shows. File ▸ Save and Save As… are off
  /// meanwhile, so a second ⌘S or ⇧⌘S never stacks a second question on the first.
  var isAskingAboutSave = false { didSet { resumeDeferredAutoSaves() } }
  /// Set while the project folder is gone (deleted or moved while open). The tree says so in place of
  /// a modal error, which would otherwise come back on every file-system event.
  private(set) var missingFolderMessage: String?
  /// Open tabs whose file is not on disk (deleted, renamed or moved outside the app, or its folder
  /// gone), as of the last look: when the project is shown again and on each file-system event. Their
  /// tabs keep the text; their save asks first: Save Here Again, Save As or Cancel (`SaveQuestion`).
  private(set) var tabsNotOnDisk: Set<URL> = []
  /// The tab list last remembered for a relaunch (`EditorTabMemory`), so a keystroke writes nothing.
  @ObservationIgnored private var rememberedTabList: RememberedTabs?
  /// Where each open tab's editor was left — caret, selection, scroll position — so a text view rebuilt
  /// by a tab or project switch comes back there (QA pass 6 BUG-2). Written on every caret move and
  /// scroll, so it is not observed: nothing is redrawn for it.
  @ObservationIgnored var viewStates = EditorViewStates()

  /// The window this workspace was last shown in (set by `FileWorkspaceScope`): the close-tab prompt is
  /// a sheet on it. Weak: the window may close while the workspace lives on.
  @ObservationIgnored weak var hostWindow: NSWindow?

  /// Which sidebar panel is showing (file tree vs. find-in-project). Model-owned rather than
  /// `FileWorkspaceRootView`'s local `@State` so the menu bar's "Find in Project" command
  /// (`showProjectSearch()`) can switch to it from outside the view that renders it.
  var sidebarMode: SidebarMode = .files

  /// A pending new-file/new-folder/rename name entry, shown as an alert by `FileTreeView`. Model-owned
  /// rather than the tree view's local `@State` so the menu bar's "New File…" / "New Folder…" commands
  /// (`beginNewFileAtRoot()` / `beginNewFolderAtRoot()`) can start the same flow from outside the tree.
  var pendingNameOperation: NameOperation?
  var nameOperationInput = ""

  // Find-in-file (⌘F). `findQuery` is user-editable; `findState` is derived from it over the active
  // buffer's text. `editorSelection` is the UTF-16 range the editor should select/scroll to.
  var isFindPresented = false
  var findQuery = "" { didSet { recomputeFind(selectingFirstMatch: true) } }
  /// ⌘F's asks for the Find field to take typing (`FocusRequestField`).
  let findFieldFocus = FocusRequest()
  private(set) var findState: FindState?
  private(set) var editorSelection: Range<Int>? {
    didSet { if editorSelection != nil { jumpSerial &+= 1 } }
  }
  /// Moves with every jump asked for, so a jump to the same range as the last one is made again.
  private(set) var jumpSerial = 0
  /// The last jump a text view made. Not observed: marking it redraws nothing.
  @ObservationIgnored private var madeJumpSerial = 0

  /// The jump for the editor to make, if one is waiting. A jump is made once, by the text view on
  /// screen: a text view built later (a tab, project or theme switch) never repeats it over the caret
  /// kept for its file.
  var pendingJump: EditorJump? {
    guard let editorSelection, jumpSerial != madeJumpSerial else { return nil }
    return EditorJump(range: editorSelection, serial: jumpSerial)
  }

  /// The editor made the jump numbered `serial`.
  func jumpMade(_ serial: Int) {
    madeJumpSerial = serial
  }

  // Quick-open (⌘P). `quickOpenResults` fuzzy-ranks the tree's files against `quickOpenQuery`.
  var isQuickOpenPresented = false
  var quickOpenQuery = ""

  // Go-to-line (⌘L). `goToLineInput` is the raw text field contents; `commitGoToLine` parses it and
  // reuses `editorSelection` — the same jump-and-scroll mechanism find-in-file and find-in-project
  // already established — so `CodeEditorView` needs no separate code path for this.
  var isGoToLinePresented = false
  var goToLineInput = ""

  // Keyboard focus around Quick Open and Go to Line (`focusAfterSheet`, review MED-1): the view that had
  // it when the sheet opened, and whether the sheet then opened a file or jumped to a line.
  @ObservationIgnored private var sheetFocusOrigin = FocusOrigin()
  @ObservationIgnored private var sheetCommitted = false

  // Find-in-project (⇧⌘F). `projectSearchResults` comes back asynchronously from
  // `ProjectSearchScheduler`, debounced so typing doesn't walk the whole project on every keystroke.
  // `isProjectSearchPresented` gates the scheduler: the panel being hidden suspends further searches
  // rather than scanning disk for a query nobody can see the results of.
  var isProjectSearchPresented = false { didSet { if isProjectSearchPresented { scheduleProjectSearch() } } }
  var projectSearchQuery = "" { didSet { scheduleProjectSearch() } }
  var projectSearchCaseSensitive = false { didSet { scheduleProjectSearch() } }
  private(set) var projectSearchResults: [ProjectSearchMatch] = []

  private var ignoreRules: IgnoreRules {
    IgnoreRules(ignoredNames: IgnoreRules.default.ignoredNames.union(SettingsStore.shared.filesHiddenNames))
  }
  private let watcher: any FileSystemWatching = FSEventsWatcher()
  private var watchToken: (any FileSystemWatchToken)?
  let saver = EditorBufferSaver()
  let reconciler = EditorBufferReconciler()
  private let mutator = FileSystemMutator()
  private let projectSearchScheduler = ProjectSearchScheduler()
  @ObservationIgnored private var autoSaveTasks: [URL: Task<Void, Never>] = [:]
  @ObservationIgnored private var deferredAutoSaveURLs: Set<URL> = []
  @ObservationIgnored private var autoSaveSuspended = false
  var autoSaveNotices: [URL: String] = [:]
  var autoSaveNotice: String? { tabs.activeURL.flatMap { autoSaveNotices[$0] } }
  /// Clean tabs follow their files on disk: coalesced, off the main actor, reading only changed files.
  @ObservationIgnored private var diskFollower: DiskFollower!

  /// Build one through `workspace(for:)`, which keeps one per project.
  fileprivate init(project: ProjectContext) {
    self.project = project
    diskFollower = DiskFollower(
      candidates: { [weak self] paths in self?.tabs.followCandidates(touchedBy: paths) ?? [] },
      apply: { [weak self] reads in self?.followDisk(reads) })
    SettingsStore.shared.onChange(of: [.filesHiddenNames, .editorAutoSave]) { [weak self] change in
      guard let self else { return }
      if change.key == .filesHiddenNames {
        if self.watchToken != nil { self.loadTree() }
        self.scheduleProjectSearch()
      } else if !SettingsStore.shared.editorAutoSave {
        self.autoSaveTasks.values.forEach { $0.cancel() }
        self.autoSaveTasks.removeAll()
      }
    }
  }

  /// Shows the project: its active buffer again, the tree and the watcher, then a look at every open
  /// tab's file, which may have changed while the project was not shown. A clean tab follows its file
  /// (`diskFollower`); a tab with unsaved edits keeps them, and its save meets the conflict banner; a
  /// file that is gone is marked.
  ///
  /// The display is refreshed first: its styled text lags the buffer until the debounced highlight
  /// lands, and the editor's text view is about to be rebuilt from it. Built from the stale text, the
  /// next keystroke dropped what was typed just before the switch (review-tabs HIGH-1).
  func start() {
    refreshActiveDisplay()
    watchToken?.stop()
    loadTree()
    refreshTabsOnDisk()
    watchToken = watcher.watch(project.url) { [weak self] paths in
      Task { @MainActor in
        // An event queued before `stop()` must not rebuild a hidden project's tree.
        guard let self, self.watchToken != nil else { return }
        self.loadTree()
        self.refreshTabsOnDisk()
        self.diskFollower.changed(paths)
      }
    }
    if !tabs.isEmpty { diskFollower.changed(tabs.urls) }
  }

  /// The project is no longer shown: the watcher stops and the tree is let go. The tabs — text,
  /// unsaved edits, the active tab — stay for when it is shown again.
  func stop() {
    watchToken?.stop()
    watchToken = nil
    root = nil
  }

  func loadTree() {
    do {
      root = try FileTreeBuilder(ignoreRules: ignoreRules).build(root: project.url)
      missingFolderMessage = nil
    } catch let missing as FileTreeError where missing == .rootNotFound(project.url) {
      root = nil
      missingFolderMessage = missing.localizedDescription
    } catch {
      alert = .couldNotRead(folder: project.url, reason: error.localizedDescription)
    }
  }

  // MARK: - Active buffer accessors

  var activeBuffer: EditorBuffer? { tabs.active }

  /// Whether the active buffer can be edited safely: false when there is no active tab, or the active
  /// file is non-UTF-8 (its on-screen text is a lossy projection, so it is shown read-only).
  var isActiveBufferEditable: Bool { tabs.active?.isEditableAsUTF8 ?? false }

  // MARK: - Tabs

  func open(_ url: URL) {
    // Re-opening an already-open file just re-activates its tab, keeping any unsaved edits.
    if tabs.buffer(for: url) != nil {
      activate(url)
      return
    }
    do {
      tabs = tabs.opening(try EditorBuffer.open(url: url))
      conflict = nil
      selectedFileURL = url
      if tabsNotOnDisk.contains(url) { tabsNotOnDisk.remove(url) }
      refreshActiveDisplay()
    } catch {
      alert = .couldNotOpen(url, reason: error.localizedDescription)
    }
  }

  func activate(_ url: URL) {
    tabs = tabs.activating(url)
    conflict = nil
    selectedFileURL = tabs.active?.url
    refreshActiveDisplay()
  }

  /// Closes the tab for `url`. Callers warn the user first when the tab is dirty; this method does not
  /// itself prompt. A no-op when `url` is not open.
  func close(_ url: URL) {
    showClosed(tabs.closing(url))
  }

  /// Shows `closed`: the tabs after one of them closed. A closed active tab took its text view, and
  /// keyboard focus with it: the tab shown next gets it (review L5). With no tab left, focus stays put,
  /// never on an agent's session.
  func showClosed(_ closed: EditorTabs) {
    tabs = closed
    conflict = nil
    selectedFileURL = tabs.active?.url
    refreshActiveDisplay()
    WorkspaceKeyboardFocus.returnFocus(after: .tabClosed) { [weak self] in self?.hostWindow }
  }

  /// ⌘W and Window ▸ Close Tab are on: a tab is open, and no save question waits on one (closing it
  /// meanwhile would ask a second question about the same edits).
  var canCloseTab: Bool { hasOpenTabs && !isAskingAboutSave }

  /// ⌘W and Window ▸ Close Tab: the same dirty check as the tab's × (`requestClose`).
  func closeActiveTab() {
    guard let url = tabs.active?.url else { return }
    requestClose(url)
  }

  /// Every way of closing a tab comes here: a clean tab closes; a tab with unsaved edits asks first —
  /// Save, Don't Save or Cancel (`TabClosePrompt`). One prompt at a time: a close asked for while one
  /// shows is dropped.
  func requestClose(_ url: URL) {
    guard !isAskingAboutSave else { return }
    switch tabs.closeRequest(for: url) {
    case .close:
      close(url)
    case .confirmDiscard:
      guard pendingCloseURL == nil else { return }
      pendingCloseURL = url
      TabClosePrompt.ask(about: url, in: hostWindow) { choice in self.answerClosePrompt(choice, for: url) }
    case .notOpen:
      break
    }
  }

  /// The close-tab prompt's answer for `url` (`EditorTabs.answeringClosePrompt`). Cancel keeps the
  /// tab. Don't Save closes it and writes nothing. Save writes it through the same fail-closed save as
  /// ⌘S and closes it only when the file was written; otherwise the tab comes forward with its edits,
  /// showing the conflict banner when the file changed on disk, or the error.
  func answerClosePrompt(_ choice: TabCloseChoice, for url: URL) {
    if pendingCloseURL == url { pendingCloseURL = nil }
    let (answered, outcome) = tabs.answeringClosePrompt(for: url, choice, saver: saver)
    switch outcome {
    case .closed:
      showClosed(answered)
    case .keptOpen(let failure):
      guard let failure else { return }
      activate(url)
      switch failure.reason {
      case .conflict(let conflict): self.conflict = conflict
      case .error(let message): alert = .couldNotSave(url, reason: message)
      case .question(let question): ask(question, about: url, closingAfter: true)
      }
    }
  }

  func isDirty(_ url: URL) -> Bool { tabs.isDirty(url) }

  /// Where the tab for `url`'s editor was left, if it was shown before.
  func viewState(for url: URL) -> EditorViewState? { viewStates[url] }

  /// The editor for `url` moved its caret or scrolled. A late report for a tab since closed is dropped.
  func rememberViewState(_ state: EditorViewState, for url: URL) {
    guard tabs.buffer(for: url) != nil else { return }
    viewStates = viewStates.remembering(state, for: url)
  }

  /// `url`'s path inside the project, or its name when it is outside: each tab's tooltip, named the
  /// way the unsaved-changes alert names files.
  func pathInProject(_ url: URL) -> String {
    UnsavedFile(url: url, projectRoot: project.url).displayName
  }

  /// Whether `url`'s tab is open on a file that is not on disk.
  func isNotOnDisk(_ url: URL) -> Bool { tabsNotOnDisk.contains(url) }

  func refreshTabsOnDisk() {
    let notOnDisk = tabs.urlsNotOnDisk()
    if notOnDisk != tabsNotOnDisk { tabsNotOnDisk = notOnDisk }
  }

  // MARK: - Editing

  /// The editor reports the user's FULL current plain text on every change, tagged with the URL of the
  /// file it is bound to and the content generation it shows. The change is routed by that URL through
  /// the fail-closed guard; a refused or unroutable change is dropped and nothing changes. A change
  /// typed into content since replaced from outside (an older generation) is dropped too.
  func textDidChange(_ newText: String, from originURL: URL, screenGeneration: Int) {
    guard display.acceptsReport(newText, from: originURL, generation: screenGeneration) else { return }
    let updated = tabs.applyingEdit(from: originURL, text: newText)
    guard updated != tabs else { return }
    tabs = updated
    autoSaveNotices[originURL] = nil
    if let changed = updated.buffer(for: originURL), SettingsStore.shared.editorAutoSave {
      scheduleAutoSave(changed)
    }
    if let active = tabs.active, active.url == originURL {
      display.highlight()
      recomputeFind(selectingFirstMatch: false)
    }
  }

  private func scheduleAutoSave(_ buffer: EditorBuffer) {
    guard !autoSaveSuspended else { return }
    autoSaveTasks[buffer.url]?.cancel()
    guard buffer.isDirty, !buffer.requiresManualSaveAfterMerge else { return }
    autoSaveTasks[buffer.url] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled, let self, !self.autoSaveSuspended, SettingsStore.shared.editorAutoSave,
        self.tabs.buffer(for: buffer.url) == buffer
      else { return }
      self.autoSave(buffer)
      self.autoSaveTasks[buffer.url] = nil
    }
  }

  func deferAutoSave(_ url: URL) {
    deferredAutoSaveURLs.insert(url)
  }

  private func resumeDeferredAutoSaves() {
    guard !autoSaveSuspended, !isAskingAboutSave, pendingCloseURL == nil,
      SettingsStore.shared.editorAutoSave
    else { return }
    let pending = deferredAutoSaveURLs
    deferredAutoSaveURLs.removeAll()
    for url in pending {
      if let buffer = tabs.buffer(for: url) { scheduleAutoSave(buffer) }
    }
  }

  /// Holds pending writes while a quit or project-removal choice is on screen. A successful Don't
  /// Save leaves the hold in place until the app exits or the workspace is discarded.
  func suspendAutoSave() {
    autoSaveSuspended = true
    autoSaveTasks.values.forEach { $0.cancel() }
    autoSaveTasks.removeAll()
    deferredAutoSaveURLs.removeAll()
  }

  func resumeAutoSave() {
    autoSaveSuspended = false
    guard SettingsStore.shared.editorAutoSave else { return }
    for buffer in tabs.buffers where buffer.isDirty { scheduleAutoSave(buffer) }
  }

  // MARK: - Find-in-file

  /// ⌘F opens the Find bar, or — open already — goes back to its field with the query selected, as in
  /// a Mac app's find bar. Either way typing goes to the field (QA pass 7 BUG-A).
  func showFind() {
    if !isFindPresented {
      isFindPresented = true
      recomputeFind(selectingFirstMatch: true)
    }
    findFieldFocus.ask()
  }

  /// Esc in the Find bar or the text (`escapeInText`), or the bar's ×. Focus in the bar — its field, or
  /// one of its buttons with Full Keyboard Access — goes back to the editor's text first, while the bar
  /// is still there: the window itself never keeps it. Closing clears the find selection.
  func closeFind() {
    WorkspaceKeyboardFocus.leaveBar(findFieldFocus.bar, in: hostWindow)
    isFindPresented = false
    editorSelection = nil
  }

  /// Esc in the file's text: closes the Find bar if it is open, as in VS Code, and typing stays in the
  /// text. False when the bar is closed, so Esc does what it always did.
  func escapeInText() -> Bool {
    guard isFindPresented else { return false }
    closeFind()
    return true
  }

  func findNext() {
    findState = findStateAtCaret()?.movingToNext()
    editorSelection = findState?.currentRange
  }

  func findPrevious() {
    findState = findStateAtCaret()?.movingToPrevious()
    editorSelection = findState?.currentRange
  }

  /// `findState`, going on from the caret when the caret is not on its current match: the user clicked
  /// or typed elsewhere, or the tab was shown again.
  private func findStateAtCaret() -> FindState? {
    guard let findState, let caret = activeCaret, caret != findState.currentRange else { return findState }
    return findState.anchored(at: caret)
  }

  /// The active tab's caret, as its editor last reported it (`viewStates`).
  private var activeCaret: Range<Int>? {
    tabs.active.flatMap { viewStates[$0.url]?.selection.first }
  }

  /// Searches the active buffer for `findQuery`. `selectingFirstMatch`: the query changed or the Find
  /// bar opened, so the first match is selected. Otherwise — the text changed, or a tab or project was
  /// shown again — the matches follow the text and the caret stays (review L4): typing with the Find bar
  /// open jumped the caret onto the first match, and the next key replaced it.
  private func recomputeFind(selectingFirstMatch: Bool) {
    guard isFindPresented, let active = tabs.active else {
      findState = nil
      return
    }
    let text = String(decoding: active.snapshot.source, as: UTF8.self)
    guard selectingFirstMatch else {
      findState = FindState.find(findQuery, in: text, keepingCaret: activeCaret ?? 0..<0)
      return
    }
    findState = FindState.find(findQuery, in: text)
    editorSelection = findState?.currentRange
  }

  // MARK: - Quick-open

  var quickOpenResults: [FileNode] {
    guard let root else { return [] }
    return FuzzyFileMatcher.rank(quickOpenQuery, in: root.flattenedFiles, relativeTo: project.url)
  }

  func presentQuickOpen() {
    quickOpenQuery = ""
    beginSheetFocus()
    isQuickOpenPresented = true
  }

  /// A file that fails to open shows its alert and counts as a cancel: typing goes back where it was.
  func openFromQuickOpen(_ node: FileNode) {
    isQuickOpenPresented = false
    open(node.url)
    sheetCommitted = tabs.active?.url == node.url
  }

  /// Where typing goes when Quick Open or Go to Line closes (`WorkspaceKeyboardFocus`): the editor after
  /// it opened a file or jumped to a line, else back where it was when the sheet opened.
  var focusAfterSheet: KeyboardFocusReturn.Occasion {
    sheetCommitted ? .sheetCommitted(origin: sheetFocusOrigin) : .sheetCancelled(origin: sheetFocusOrigin)
  }

  private func beginSheetFocus() {
    sheetFocusOrigin = FocusOrigin(capturing: hostWindow)
    sheetCommitted = false
  }

  // MARK: - Go-to-line

  /// Menu-bar entry point (Go > Go to Line…, ⌘L). A no-op with no active buffer — the command is
  /// disabled in that case, but this guards direct callers too.
  func presentGoToLine() {
    guard activeBuffer != nil else { return }
    goToLineInput = ""
    beginSheetFocus()
    isGoToLinePresented = true
  }

  /// Parses `goToLineInput` and jumps the editor there via `editorSelection`, the same mechanism
  /// find-in-file uses. A non-numeric or empty input is treated as a cancel — no crash, no jump.
  /// `GoToLine.offset` itself clamps an out-of-range line number rather than landing nowhere.
  func commitGoToLine() {
    defer { isGoToLinePresented = false }
    guard let active = tabs.active, let lineNumber = Int(goToLineInput.trimmingCharacters(in: .whitespaces))
    else { return }
    let text = String(decoding: active.snapshot.source, as: UTF8.self)
    let offset = GoToLine.offset(forLine: lineNumber, in: text)
    editorSelection = offset..<offset
    sheetCommitted = true
  }

  func cancelGoToLine() {
    isGoToLinePresented = false
  }

  // MARK: - Find-in-project

  /// Opens `match`'s file — through the same `open(_:)` tab path the tree and quick-open use — then
  /// selects the matched range. Reuses `editorSelection`, the exact mechanism find-in-file already
  /// established for jumping `CodeEditorView`'s selection; `open`/`activate` clear it (see
  /// `refreshActiveDisplay`), so it is set after them.
  func openSearchResult(_ match: ProjectSearchMatch) {
    open(match.fileURL)
    editorSelection = match.documentRange
  }

  private func scheduleProjectSearch() {
    guard isProjectSearchPresented else { return }
    let query = projectSearchQuery
    guard !query.isEmpty else {
      projectSearchResults = []
      return
    }
    let caseSensitive = projectSearchCaseSensitive
    let root = project.url
    let rules = ignoreRules
    Task { [projectSearchScheduler, weak self] in
      await projectSearchScheduler.scheduleSearch(
        for: query, in: root, ignoreRules: rules, caseSensitive: caseSensitive
      ) { [weak self] results in
        // The query (or the case-sensitivity toggle) may have moved on while this was in flight — a
        // stale result for an earlier query must never land over what the user is looking at now.
        guard let self, self.projectSearchQuery == query,
          self.projectSearchCaseSensitive == caseSensitive, self.ignoreRules == rules
        else { return }
        self.projectSearchResults = results
      }
    }
  }

  // MARK: - Sidebar

  /// Menu-bar entry point (Find > Find in Project, ⇧⌘F): switches the sidebar to the search tab.
  /// Starting the search scheduler itself is `ProjectSearchView`'s own `onAppear` responsibility (see
  /// `isProjectSearchPresented`) once that tab becomes visible — unchanged by this.
  func showProjectSearch() {
    sidebarMode = .search
    projectSearchRequests &+= 1
  }

  /// Counts Find in Project requests, so a view that hosts Search elsewhere (the window's sidebar)
  /// can bring it forward even when `sidebarMode` was already `.search`.
  private(set) var projectSearchRequests = 0

  // MARK: - Tree file operations

  /// The directory a new-file/new-folder operation should target given the tree's selected node: the
  /// node itself when it is a directory, its parent when it is a file, else the project root.
  func targetDirectory(for node: FileNode?) -> URL {
    guard let node else { return project.url }
    return node.kind == .directory ? node.url : node.url.deletingLastPathComponent()
  }

  func createFile(named name: String, in directory: URL) {
    perform(.create, name) {
      let url = try mutator.createFile(named: name, in: directory)
      loadTree()
      open(url)
    }
  }

  func createFolder(named name: String, in directory: URL) {
    perform(.create, name) {
      _ = try mutator.createFolder(named: name, in: directory)
      loadTree()
    }
  }

  func rename(_ url: URL, to newName: String) {
    perform(.rename, url.lastPathComponent) {
      let newURL = try mutator.rename(url, to: newName)
      followMove(from: url, to: newURL)
      loadTree()
    }
  }

  /// Delete moves the item to the Trash (Finder's Put Back works). A tab with no unsaved edits closes;
  /// a tab with unsaved edits stays open, flagged as not on disk, so its text is never lost silently.
  /// When the Trash cannot take the item, nothing is erased: the tree offers a permanent delete.
  func trash(_ url: URL) {
    let identity = ItemIdentity(of: url)
    do {
      try mutator.trash(url)
    } catch FileMutationError.cannotTrash(let failed, let reason) {
      // On the next turn: the first dialog is still closing now, and a dialog raised in the same
      // turn may never show.
      let offer = PermanentDeleteOffer(url: failed, reason: reason, identity: identity)
      Task { @MainActor [weak self] in self?.permanentDeleteOffer = offer }
      return
    } catch {
      alert = .couldNot(.delete, url.lastPathComponent, reason: error.localizedDescription)
      return
    }
    finishRemoval(of: url)
  }

  /// The explicit second step after the Trash refused: erases for good.
  func deletePermanently(_ offer: PermanentDeleteOffer) {
    let url = offer.url
    perform(.delete, url.lastPathComponent) {
      try mutator.deletePermanently(url, ifUnchangedSince: offer.identity)
      finishRemoval(of: url)
    }
  }

  private func finishRemoval(of url: URL) {
    if tabs.buffer(for: url) != nil { showClosed(tabs.closingIfClean(url)) }
    loadTree()
    refreshTabsOnDisk()
  }

  func move(_ url: URL, into directory: URL) {
    perform(.move, url.lastPathComponent) {
      let newURL = try mutator.move(url, into: directory)
      followMove(from: url, to: newURL)
      loadTree()
    }
  }

  /// The open tabs of a renamed or moved file — or of every open file inside a renamed or moved folder
  /// — follow it with their buffers and unsaved edits intact, so the next save writes to the new path.
  private func followMove(from oldURL: URL, to newURL: URL) {
    let moved = tabs.retargeting(movedFrom: oldURL, to: newURL)
    guard moved != tabs else { return }
    // Before the tabs move: their change drops the state of every URL no longer open.
    viewStates = viewStates.retargeting(movedFrom: oldURL, to: newURL)
    tabs = moved
    selectedFileURL = tabs.active?.url
    refreshTabsOnDisk()
    refreshActiveDisplay()
  }

  /// Runs a filesystem mutation, surfacing any thrown error to the UI. Errors are never swallowed.
  private func perform(_ operation: FileWorkspaceAlert.FileOperation, _ name: String, _ body: () throws -> Void) {
    do {
      try body()
    } catch {
      alert = .couldNot(operation, name, reason: error.localizedDescription)
    }
  }

  /// A tab with no unsaved edits follows its file when another writer (an agent) changes it on disk,
  /// so it never shows stale text; `reads` holds the changed files' bytes (`diskFollower`). A tab with
  /// unsaved edits keeps them; its save meets the conflict banner. A file gone from disk leaves its tab
  /// as it is. Following the disk starts the tab's undo history afresh.
  private func followDisk(_ reads: [FollowCandidate: [UInt8]]) {
    let followed = tabs.followingDisk(reads: reads)
    guard followed != tabs else { return }
    let activeReloaded = followed.active != tabs.active
    tabs = followed
    guard activeReloaded else { return }
    // A banner from saving this clean tab over the change is moot: the tab now holds the disk bytes.
    conflict = nil
    refreshActiveDisplay()
  }

  // MARK: - Display projection

  func refreshActiveDisplay() {
    display.refresh()
    // A jump (Go to Line, a search result) was for the text view on screen when it was made. A text view
    // shown again comes back where the user left it (`EditorViewState`), not at an old jump.
    editorSelection = nil
    guard tabs.active != nil else {
      findState = nil
      return
    }
    recomputeFind(selectingFirstMatch: false)
  }

  /// The editor's look from the app theme (appearance and a named theme's colors), reported by
  /// `EditorPaneView`. On a change, the active file is re-shown as plain text at once (it reads in both
  /// appearances), then re-highlighted in the new look. Only the display projection is replaced: the
  /// buffer — edits, dirty state — is untouched, and `CodeEditorView` keeps the cursor when a new styled
  /// string lands. A highlight still in flight for the old look is dropped by `EditorHighlightController`.
  func setEditorLook(_ look: EditorLook) {
    display.setLook(look)
  }

  /// The editor font size (Settings ▸ Editor), reported by `EditorPaneView`. On a change the active file
  /// is re-shown at the new size, then re-highlighted; as with a look change, only the display projection
  /// is replaced, and a highlight still in flight for the old size is dropped.
  func setEditorFontSize(_ size: CGFloat) {
    display.setFontSize(size)
  }

  /// The editor font family (Settings ▸ Editor ▸ Font); nil is the system monospaced font. Handled like
  /// a font size change: only the display projection is replaced.
  func setEditorFontFamily(_ family: String?) {
    display.setFontFamily(family)
  }

  /// The tab width (Settings ▸ Editor ▸ Tab size): how wide a tab character draws. Handled like a font
  /// change.
  func setEditorTabSize(_ size: Int) {
    display.setTabSize(size)
  }
}

extension FileWorkspaceViewModel: ProjectTabsHolding {
  var projectID: String { project.id }
  var projectRoot: URL { project.url }
}

extension FileWorkspaceViewModel {
  /// One workspace per project, for the app's lifetime (`ProjectWorkspaces`).
  private static let workspaces = ProjectWorkspaces<FileWorkspaceViewModel>()

  /// `project`'s workspace as it was left — tabs, active tab, unsaved edits. The first time this run,
  /// a new one; the tab list remembered from the last run (`EditorTabMemory`) follows, each file read
  /// anew off the main thread.
  static func workspace(for project: ProjectContext) -> FileWorkspaceViewModel {
    workspaces.workspace(for: project.id) {
      let made = FileWorkspaceViewModel(project: project)
      made.reopen(EditorTabMemory.shared.remembered(for: project.id))
      return made
    }
  }

  /// Every project's workspace, shown or not, so quitting asks about all of them.
  static var liveWorkspaces: [FileWorkspaceViewModel] { workspaces.all }

  /// `projectID`'s workspace, if it has one this run.
  static func existing(_ projectID: String) -> FileWorkspaceViewModel? {
    workspaces.existing(projectID)
  }

  /// Whether `projectID`'s workspace has unsaved edits.
  static func hasUnsavedEdits(in projectID: String) -> Bool {
    workspaces.hasUnsavedEdits(in: projectID)
  }

  /// While any project holds unsaved edits, macOS may not end the app without asking.
  private static let terminationHold = UnsavedEditsTerminationHold.onProcess()

  /// Some project's unsaved edits appeared or all went (an edit, a save, a discard).
  fileprivate static func unsavedEditsChanged() {
    terminationHold.update(hasUnsavedEdits: !projectIDsWithUnsavedEdits.isEmpty)
  }

  /// The projects whose workspace has unsaved edits.
  static var projectIDsWithUnsavedEdits: Set<String> {
    Set(workspaces.all.filter(\.hasUnsavedEdits).map(\.project.id))
  }

  /// Drops `projectID`'s workspace and its remembered tab list: it left Recents, and the user answered
  /// for its unsaved tabs first (`ProjectRemovalGuard`).
  static func discard(_ projectID: String) {
    workspaces.discard(projectID)
    unsavedEditsChanged()
    EditorTabMemory.shared.forget(projectID)
  }

  /// Keeps the workspaces and remembered tab lists of `projectIDs` (the recents) only. A workspace with
  /// unsaved edits is never dropped here.
  static func keepOnly(_ projectIDs: Set<String>) {
    workspaces.keepOnly(projectIDs)
    EditorTabMemory.shared.keepOnly(projectIDs)
  }

  /// Reopens a remembered tab list off the main thread (`RememberedTabs.reopenedInBackground`: plain
  /// files within the size limit, gone ones skipped), so showing a project — at launch too — never waits
  /// on its files (review-tabs L3). The list joins whatever was opened meanwhile, never replacing it.
  private func reopen(_ remembered: RememberedTabs?) {
    guard let remembered, !remembered.isEmpty else { return }
    Task { [weak self] in
      let reopened = await remembered.reopenedInBackground()
      self?.addReopened(reopened)
    }
  }

  private func addReopened(_ reopened: EditorTabs) {
    let merged = tabs.addingReopened(reopened)
    guard merged != tabs else { return }
    tabs = merged
    selectedFileURL = tabs.active?.url
    refreshTabsOnDisk()
    refreshActiveDisplay()
    // Read before the watcher saw them: a file changed since then is followed like any other.
    if watchToken != nil { diskFollower.changed(reopened.urls) }
  }

  /// Remembers the tab list for a relaunch when it changed (a tab opened, closed, moved or activated —
  /// never on a keystroke). Only for the project's own workspace: one dropped from Recents stays forgotten.
  fileprivate func rememberTabList() {
    let list = RememberedTabs(tabs)
    guard list != rememberedTabList, Self.workspaces.existing(project.id) === self else { return }
    rememberedTabList = list
    EditorTabMemory.shared.remember(list, for: project.id)
  }

  /// Which sidebar panel `FileWorkspaceRootView` shows.
  enum SidebarMode: String, CaseIterable {
    case files = "Files"
    case search = "Search"
  }
}
