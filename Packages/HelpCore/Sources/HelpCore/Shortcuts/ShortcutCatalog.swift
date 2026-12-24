/// Where a shortcut works.
public enum ShortcutScope: String, CaseIterable, Hashable, Sendable {
  /// A menu-bar item: works wherever focus is in the main window.
  case appMenu
  /// Acts on the editor: its active tab, or the text in it.
  case editorFocus
  /// Works in the focused session's terminal.
  case terminal
  /// Works while a sheet, popover or alert is open.
  case sheet
  /// Provided by macOS or SwiftUI.
  case system

  /// The order the Keyboard Shortcuts page lists the scopes in.
  public var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }

  public var title: String {
    switch self {
    case .appMenu: "Menu Bar"
    case .editorFocus: "Editor"
    case .terminal: "Terminal Panes"
    case .sheet: "Dialogs and Sheets"
    case .system: "Standard macOS Keys"
    }
  }

  /// One or two plain sentences under the scope's heading.
  public var intro: String {
    switch self {
    case .appMenu:
      "These work wherever focus is in the main window, even in a terminal. Save, Save As, Quick Open, Find,"
        + " Go to Line and the Sessions keys are unavailable while the Help or Settings window is in front."
    case .editorFocus:
      "These act on the file open in the editor."
    case .terminal:
      "These work in the focused session's terminal."
    case .sheet:
      "These work while the named dialog is open."
    case .system:
      "macOS provides these."
    }
  }
}

/// Where a documented (not catalog-bound) shortcut is bound.
public enum ShortcutSource: Hashable, Sendable {
  /// A `.keyboardShortcut(` literal in `App/Sources/<path>`. These are the gate lint's allow-list.
  case viewLiteral(String)
  /// App code that binds the key another way (an alert's key equivalent, a text field's submit).
  case appCode(String)
  /// macOS, SwiftUI or SwiftTerm, with no app code behind it.
  case framework(String)
}

/// How a shortcut is bound.
public enum ShortcutKind: Hashable, Sendable {
  /// A menu item whose key equivalent the app reads from this catalog.
  case menu
  /// Bound elsewhere; the catalog documents it.
  case documented(ShortcutSource)
}

/// Every shortcut Help documents. `ShortcutCatalog.entry(_:)` is exhaustive over this list.
public enum ShortcutID: String, CaseIterable, Hashable, Sendable {
  // Menu bar
  case openProject, save, saveAs, quickOpen, goToLine, find, findNext, findPrevious, findInProject
  case switchProject, newSession, focusSession, maximizeSession, help
  // Editor
  case closeTab, undo, redo, findFieldNext, closeFindBar
  // Terminal
  case toggleOptionKey, wordBack, wordForward, deleteWordBack, optionReturn
  // Dialogs and sheets
  case quickOpenOpen, quickOpenClose, goToLineGo, goToLineCancel, newSessionLaunch, launchAgent, providerAskFix
  case relaunchAskRelaunch
  case agentsSheetClose, worktreesDone, worktreesCancelRemoval, newBranchCreate, addStartersAdd, addStartersCancel
  case rotationSheetDone
  case permanentDeleteCancel
  case closeTabSave, closeTabDontSave, closeTabCancel
  case unsavedSaveAll, unsavedDontSave, unsavedCancel
  // macOS
  case settings, closeWindow, quit, hide, minimize, copy, paste
}

/// One shortcut: what it does, its keys, where it works and how it is bound.
public struct ShortcutEntry: Identifiable, Hashable, Sendable {
  public let id: ShortcutID
  /// The action, as the menu or button names it.
  public let title: String
  /// One or two plain sentences: where it lives and any condition.
  public let detail: String
  /// Usually one chord; ⌘1–⌘9 is one entry with nine.
  public let chords: [KeyChord]
  public let scope: ShortcutScope
  public let kind: ShortcutKind

  public init(
    id: ShortcutID, title: String, detail: String, chords: [KeyChord], scope: ShortcutScope,
    kind: ShortcutKind
  ) {
    self.id = id
    self.title = title
    self.detail = detail
    self.chords = chords
    self.scope = scope
    self.kind = kind
  }

  /// `⇧⌘F`, or `⌘1–⌘9` for a run of chords.
  public var display: String {
    guard let first = chords.first, let last = chords.last, chords.count > 1 else {
      return chords.first?.display ?? ""
    }
    return "\(first.display)–\(last.display)"
  }
}

/// Two menu items in one scope that share a chord.
public struct ShortcutConflict: Equatable, Sendable {
  public let scope: ShortcutScope
  public let chord: String
  public let ids: [ShortcutID]

  public init(scope: ShortcutScope, chord: String, ids: [ShortcutID]) {
    self.scope = scope
    self.chord = chord
    self.ids = ids
  }
}

/// The single source of truth for Corc keyboard shortcuts (plan A14). Menu items bind their
/// key equivalents from here (`kind == .menu`); Help ▸ Keyboard Shortcuts prints every entry; the
/// gate lint allows a `.keyboardShortcut(` literal in app code only when a `.viewLiteral` entry
/// documents it.
public enum ShortcutCatalog {
  /// Every entry, scope by scope, in `ShortcutID` order within a scope.
  public static let entries: [ShortcutEntry] = ShortcutID.allCases.map(entry)
    .enumerated()
    .sorted { ($0.element.scope.order, $0.offset) < ($1.element.scope.order, $1.offset) }
    .map(\.element)

  /// Menu items that share a chord within one scope. Documented entries may repeat (Return is
  /// Done in one sheet and Go in another); only bound menu keys must be unique.
  public static func menuConflicts(in entries: [ShortcutEntry]) -> [ShortcutConflict] {
    var owners: [ShortcutScope: [KeyChord: [ShortcutID]]] = [:]
    var order: [(ShortcutScope, KeyChord)] = []
    for entry in entries where entry.kind == .menu {
      for chord in entry.chords {
        if owners[entry.scope]?[chord] == nil { order.append((entry.scope, chord)) }
        owners[entry.scope, default: [:]][chord, default: []].append(entry.id)
      }
    }
    return order.compactMap { scope, chord in
      guard let ids = owners[scope]?[chord], ids.count > 1 else { return nil }
      return ShortcutConflict(scope: scope, chord: chord.display, ids: ids)
    }
  }

  public static func entry(_ id: ShortcutID) -> ShortcutEntry {
    switch id {
    // MARK: Menu bar (bound from here)
    case .openProject:
      menu(id, "Open Project…", "File menu. Opens a folder and adds it to Projects.", "o", .command)
    case .save:
      menu(
        id, "Save", "File menu. Saves the active editor tab, even while a terminal has focus. Unavailable while a save"
          + " conflict shows.", "s", .command)
    case .saveAs:
      menu(
        id, "Save As…", "File menu. Saves the active editor tab as a new file, and the tab then shows that file."
          + " The old file stays as it was last saved.", "s", [.shift, .command])
    case .quickOpen:
      menu(id, "Quick Open", "Go menu. Finds a file in the project by name.", "p", .command)
    case .goToLine:
      menu(id, "Go to Line…", "Go menu. Needs an open file.", "l", .command)
    case .find:
      menu(
        id, "Find", "Find menu. Opens the find bar for the open file, or goes back to its search field."
          + " It does not search terminal output.", "f", .command)
    case .findNext:
      menu(id, "Find Next", "Find menu. The next match in the open file.", "g", .command)
    case .findPrevious:
      menu(id, "Find Previous", "Find menu. The previous match in the open file.", "g", [.shift, .command])
    case .findInProject:
      menu(id, "Find in Project", "Find menu. Switches the sidebar to Search.", "f", [.shift, .command])
    case .switchProject:
      ShortcutEntry(
        id: id, title: "Switch to Project 1–9",
        detail: "Project menu. Opens that recent project, in the order the project dropdown lists them.",
        chords: (1...9).map { KeyChord(Character("\($0)"), [.control, .command]) }, scope: .appMenu, kind: .menu)
    case .newSession:
      menu(
        id, "New Session…", "Sessions menu. Opens the New Session popover under the toolbar's New Session button.",
        "t", .command)
    case .focusSession:
      ShortcutEntry(
        id: id, title: "Focus Session 1–9",
        detail: "Sessions menu. Focuses that session's terminal and clears its waiting notification.",
        chords: (1...9).map { KeyChord(Character("\($0)"), .command) }, scope: .appMenu, kind: .menu)
    case .maximizeSession:
      ShortcutEntry(
        id: id, title: "Maximize or Restore Session", detail: "Sessions menu. Acts on the focused session.",
        chords: [KeyChord(.return, [.shift, .command])], scope: .appMenu, kind: .menu)
    case .help:
      menu(
        id, "Corc the Cyborg Help",
        "Help menu. ⌘? opens the Help menu with its search field; choose Corc the Cyborg Help there.",
        "?", .command)

    // MARK: Editor
    case .closeTab:
      documented(
        id, "Close Tab", "Closes the active editor tab, even while a terminal has focus. Asks first if it has unsaved"
          + " changes.", KeyChord("w", .command), .editorFocus,
        .viewLiteral("Files/EditorPaneView.swift"))
    case .undo:
      documented(
        id, "Undo", "Undoes the last edit.", KeyChord("z", .command), .editorFocus, .framework("NSTextView"))
    case .redo:
      documented(
        id, "Redo", "Redoes the edit you undid.", KeyChord("z", [.shift, .command]), .editorFocus,
        .framework("NSTextView"))
    case .findFieldNext:
      documented(
        id, "Next Match", "In the find bar's field.", KeyChord(.return), .editorFocus,
        .appCode("Packages/CommandOSShell/Sources/CommandOSShell/FocusRequestField.swift"))
    case .closeFindBar:
      documented(
        id, "Close Find", "In the find bar or the file's text. Closes the find bar, and typing goes back to the"
          + " file.", KeyChord(.escape), .editorFocus,
        .appCode("Packages/FileWorkspaceCore/Sources/FileWorkspaceCore/Editor/EditorEscapeKey.swift"))

    // MARK: Terminal
    case .toggleOptionKey:
      documented(
        id, "Switch Option Key Mode",
        "Switches this pane between Option as Meta (the default) and Option for typing accented"
          + " characters. The pane's header shows ⌥ Compose while Option types them.",
        KeyChord("o", [.option, .command]), .terminal, .framework("SwiftTerm"))
    case .wordBack:
      documented(
        id, "Word Back", "Moves the cursor one word back, in either Option mode.",
        KeyChord(.leftArrow, .option), .terminal, terminalKeys)
    case .wordForward:
      documented(
        id, "Word Forward", "Moves the cursor one word forward, in either Option mode.",
        KeyChord(.rightArrow, .option), .terminal, terminalKeys)
    case .deleteWordBack:
      documented(
        id, "Delete Word Back", "Deletes the word before the cursor, in either Option mode.",
        KeyChord(.delete, .option), .terminal, terminalKeys)
    case .optionReturn:
      documented(
        id, "Esc, then Return", "Claude Code reads this as a new line in its prompt.",
        KeyChord(.return, .option), .terminal, terminalKeys)

    // MARK: Dialogs and sheets
    case .quickOpenOpen:
      documented(
        id, "Open File", "Quick Open. Opens the selected result, or the top one.", KeyChord(.return), .sheet,
        .appCode("App/Sources/Files/QuickOpenView.swift"))
    case .quickOpenClose:
      documented(
        id, "Close Quick Open", "Quick Open.", KeyChord(.escape), .sheet, .framework("SwiftUI sheet"))
    case .goToLineGo:
      documented(
        id, "Go", "Go to Line. Needs a whole number.", KeyChord(.return), .sheet,
        .viewLiteral("Files/GoToLineView.swift"))
    case .goToLineCancel:
      documented(
        id, "Cancel", "Go to Line.", KeyChord(.escape), .sheet, .viewLiteral("Files/GoToLineView.swift"))
    case .newSessionLaunch:
      documented(
        id, "Launch", "New Session popover. Starts the shell or agent it shows. Not while it asks about a provider.",
        KeyChord(.return), .sheet, .viewLiteral("Sessions/NewSessionForm.swift"))
    case .launchAgent:
      documented(
        id, "Launch Agent",
        "Agents… sheet, Launch tab, before an agent starts there. Not while it asks about a provider.",
        KeyChord(.return), .sheet, .viewLiteral("Orchestration/AgentLaunchView.swift"))
    case .providerAskFix:
      documented(
        id, "Sign In, Install or Set Up",
        "New Session popover, Agents… sheet and a Relaunch's popover, while they ask about a provider that is not"
          + " ready: the question's first button.",
        KeyChord(.return), .sheet, .viewLiteral("Orchestration/ProviderAskView.swift"))
    case .relaunchAskRelaunch:
      documented(
        id, "Relaunch",
        "A Relaunch's popover, once it says the agent's account is ready now, or that Corc can't tell.",
        KeyChord(.return), .sheet, .viewLiteral("Orchestration/RelaunchAskView.swift"))
    case .agentsSheetClose:
      documented(id, "Close", "Agents… sheet.", KeyChord(.escape), .sheet, .framework("SwiftUI sheet"))
    case .worktreesDone:
      documented(
        id, "Done", "Worktrees sheet.", KeyChord(.return), .sheet, .viewLiteral("Worktrees/WorktreesSheet.swift"))
    case .worktreesCancelRemoval:
      documented(
        id, "Cancel", "Worktrees sheet, in the “Remove this copy?” confirmation.", KeyChord(.escape), .sheet,
        .viewLiteral("Worktrees/WorktreesSheet.swift"))
    case .rotationSheetDone:
      documented(
        id, "Done", "An agent's History, Show Handoff and Rotate To sheets (its pane menu).", KeyChord(.return),
        .sheet, .viewLiteral("Orchestration/Rotation/RotationSheets.swift"))
    case .permanentDeleteCancel:
      documented(
        id, "Cancel", "The Delete Permanently question in the file tree, shown when the Trash can't take an item."
          + " Return keeps the item, so a key held down never erases it.", KeyChord(.return), .sheet,
        .viewLiteral("Files/FileTreeView.swift"))
    case .newBranchCreate:
      documented(
        id, "Create", "Git panel, New Branch.", KeyChord(.return), .sheet,
        .appCode("App/Sources/Git/GitBranchMenu.swift"))
    case .addStartersAdd:
      documented(
        id, "Add Playbooks", "Playbooks window, Add Starter Playbooks sheet. Adds the checked playbooks.",
        KeyChord(.return), .sheet, .viewLiteral("Playbooks/Views/AddStarterPlaybooksSheet.swift"))
    case .addStartersCancel:
      documented(
        id, "Cancel", "The same Add Starter Playbooks sheet. Adds nothing.", KeyChord(.escape), .sheet,
        .viewLiteral("Playbooks/Views/AddStarterPlaybooksSheet.swift"))
    case .closeTabSave:
      documented(
        id, "Save",
        "The prompt when you close a tab with unsaved changes. Saves the file, then closes the tab. If the save"
          + " fails, the tab stays open.",
        KeyChord(.return), .sheet, closeTabPrompt)
    case .closeTabDontSave:
      documented(
        id, "Don’t Save", "The same close-tab prompt. Closes the tab and drops its changes.", KeyChord("d", .command),
        .sheet, closeTabPrompt)
    case .closeTabCancel:
      documented(
        id, "Cancel", "The same close-tab prompt. Keeps the tab open.", KeyChord(.escape), .sheet, closeTabPrompt)
    case .unsavedSaveAll:
      documented(
        id, "Save All", "The unsaved-changes prompt when you quit or remove a project from Recents.",
        KeyChord(.return), .sheet, unsavedAlert)
    case .unsavedDontSave:
      documented(id, "Don’t Save", "The same unsaved-changes prompt.", KeyChord("d", .command), .sheet, unsavedAlert)
    case .unsavedCancel:
      documented(id, "Cancel", "The same unsaved-changes prompt.", KeyChord(.escape), .sheet, unsavedAlert)

    // MARK: macOS
    case .settings:
      documented(
        id, "Settings…", "Corc the Cyborg menu.", KeyChord(",", .command), .system,
        .framework("SwiftUI Settings scene"))
    case .closeWindow:
      documented(
        id, "Close Window",
        "When no editor tab is open. Every project keeps its tabs and unsaved changes. Sessions keep running, and"
          + " Window ▸ Corc the Cyborg brings the window back.",
        KeyChord("w", .command), .system, .framework("SwiftUI File ▸ Close"))
    case .quit:
      documented(
        id, "Quit Corc the Cyborg", "Asks about unsaved files in every project, then ends every session.",
        KeyChord("q", .command), .system, .framework("AppKit app menu"))
    case .hide:
      documented(
        id, "Hide Corc the Cyborg", "Corc the Cyborg menu.", KeyChord("h", .command), .system, .framework("AppKit"))
    case .minimize:
      documented(id, "Minimize", "Window menu.", KeyChord("m", .command), .system, .framework("AppKit"))
    case .copy:
      documented(
        id, "Copy", "In the editor or a terminal.", KeyChord("c", .command), .system, .framework("AppKit, SwiftTerm"))
    case .paste:
      documented(
        id, "Paste", "In the editor or a terminal.", KeyChord("v", .command), .system, .framework("AppKit, SwiftTerm"))
    }
  }

  private static let terminalKeys = ShortcutSource.appCode(
    "Packages/SessionPaneCore/Sources/SessionPaneCore/TerminalOptionKey.swift")
  private static let unsavedAlert = ShortcutSource.appCode("App/Sources/Files/UnsavedChangesAlert.swift")
  private static let closeTabPrompt = ShortcutSource.appCode("App/Sources/Files/EditorTabBarView.swift")

  private static func menu(
    _ id: ShortcutID, _ title: String, _ detail: String, _ key: Character, _ modifiers: ShortcutModifiers
  ) -> ShortcutEntry {
    ShortcutEntry(
      id: id, title: title, detail: detail, chords: [KeyChord(key, modifiers)], scope: .appMenu, kind: .menu)
  }

  private static func documented(
    _ id: ShortcutID, _ title: String, _ detail: String, _ chord: KeyChord, _ scope: ShortcutScope,
    _ source: ShortcutSource
  ) -> ShortcutEntry {
    ShortcutEntry(id: id, title: title, detail: detail, chords: [chord], scope: scope, kind: .documented(source))
  }
}
