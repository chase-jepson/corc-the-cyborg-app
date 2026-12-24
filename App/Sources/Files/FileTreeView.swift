import AppKit
import CommandOSShell
import FileWorkspaceCore
import SwiftUI

/// The project's file-tree sidebar, built from `FileWorkspaceViewModel.root` — which `start()` keeps
/// live-updated via the FSEvents watcher. It lists the root's children directly (the project folder
/// itself has no row: its name is the window title). Selecting a FILE opens it, and every click on one
/// gives it typing; selecting a directory only selects it (its arrow expands it). A right-click context
/// menu drives the tree file operations (new file/folder, rename, delete, move), each of which runs
/// through `FileSystemMutator` on the model.
struct FileTreeView: View {
  var model: FileWorkspaceViewModel

  /// The Trash refused this item: it waits for an explicit "Delete Permanently" confirm.
  private var permanentOffer: FileWorkspaceViewModel.PermanentDeleteOffer? { model.permanentDeleteOffer }
  /// Clicks on the rows: each one on a file hands typing to it (owner ruling R31).
  @State private var rowClicks = TreeRowClicks()

  var body: some View {
    Group {
      if let root = model.root {
        VStack(spacing: 0) {
          treeHeader(rootURL: root.url)
          List(root.displayChildren ?? [], children: \.displayChildren, selection: selectionBinding) { node in
            // A link to a folder and a folder that can't be read are listed, dimmed, and never opened
            // (`FileNode.note` says why).
            Label(node.name, systemImage: Self.symbolName(for: node.kind))
              .lineLimit(1)
              .foregroundStyle(node.note == nil ? .primary : .secondary)
              .help(node.note ?? "")
              .treeRowMark(node.kind == .file ? node.url : nil, clicks: rowClicks)
              .contextMenu { contextMenu(for: node) }
          }
          // Plain rows on the pane's own background: sidebar material belongs to the window's sidebar.
          .listStyle(.plain)
          .scrollContentBackground(.hidden)
          // A project switch swaps the model the clicks read.
          .onAppear { watchRowClicks() }
          .onChange(of: ObjectIdentifier(model)) { watchRowClicks() }
          .onDisappear { rowClicks.stop() }
          // Empty-area right-click: root-level create without needing a row selected.
          .contextMenu {
            Button("New File…") { model.beginNameOperation(.newFile(in: root.url)) }
            Button("New Folder…") { model.beginNameOperation(.newFolder(in: root.url)) }
          }
        }
      } else if let missing = model.missingFolderMessage {
        ContentUnavailableView {
          Label("Folder Not Found", systemImage: "folder.badge.questionmark")
        } description: {
          Text(missing)
        } actions: {
          MissingFolderActions(project: model.project)
        }
      } else {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .alert(nameAlertTitle, isPresented: nameAlertPresented) {
      TextField("Name", text: nameInputBinding)
      Button(nameAlertConfirmTitle) { model.commitNameOperation() }
      Button("Cancel", role: .cancel) { model.cancelNameOperation() }
    }
    .confirmationDialog(
      TrashWords.permanentTitle(name: permanentOffer?.url.lastPathComponent ?? ""),
      isPresented: permanentOfferPresented,
      titleVisibility: .visible,
      presenting: permanentOffer
    ) { offer in
      Button(TrashWords.permanentButton, role: .destructive) {
        model.permanentDeleteOffer = nil
        model.deletePermanently(offer)
      }
      // Cancel is the default action: Return, or a key held down after the Trash refused, never erases.
      Button("Cancel", role: .cancel) { model.permanentDeleteOffer = nil }
        .keyboardShortcut(.defaultAction)
    } message: { offer in
      Text(TrashWords.permanentMessage(reason: offer.reason, isLink: Self.isLink(url: offer.url)))
    }
  }

  private var permanentOfferPresented: Binding<Bool> {
    Binding(
      get: { model.permanentDeleteOffer != nil },
      set: { presented in if !presented { model.permanentDeleteOffer = nil } })
  }

  private static func isLink(url: URL) -> Bool {
    TrashWords.isLink(at: url)
  }

  private static func symbolName(for kind: FileNode.Kind) -> String {
    switch kind {
    case .file: "doc"
    case .directory: "folder"
    case .link: "link"
    case .unreadable: "folder.badge.minus"
    }
  }

  /// Always-available actions, right-aligned. The quick-open button gives ⌘P a discoverable
  /// affordance (the bare shortcut had no visual cue), and the new-file/new-folder buttons create at
  /// the project root without needing a row selected.
  @ViewBuilder
  private func treeHeader(rootURL: URL) -> some View {
    HStack(spacing: 6) {
      Spacer()
      Button { model.presentQuickOpen() } label: { Image(systemName: "magnifyingglass") }
        .help("Quick Open (⌘P)")
      Button { model.beginNameOperation(.newFile(in: rootURL)) } label: { Image(systemName: "doc.badge.plus") }
        .help("New File")
      Button { model.beginNameOperation(.newFolder(in: rootURL)) } label: { Image(systemName: "folder.badge.plus") }
        .help("New Folder")
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
  }

  @ViewBuilder
  private func contextMenu(for node: FileNode) -> some View {
    Button("New File…") { model.beginNameOperation(.newFile(in: model.targetDirectory(for: node))) }
    Button("New Folder…") { model.beginNameOperation(.newFolder(in: model.targetDirectory(for: node))) }
    Divider()
    Button("Rename…") { model.beginNameOperation(.rename(node.url)) }
    Button("Move to…") { chooseMoveDestination(for: node) }
    Divider()
    Button(TrashWords.menuItem, role: .destructive) { confirmTrash(node) }
  }

  // MARK: - Selection / open

  /// Opens only what the tree lists as a file: never a folder, a link to one, or a dangling link. A
  /// click on the row hands typing to the file; an arrow key leaves it in the tree (`TreeRowClicks`).
  private var selectionBinding: Binding<URL?> {
    Binding(
      get: { model.selectedFileURL },
      set: { newValue in
        guard let url = newValue, model.root?.node(at: url)?.kind == .file else { return }
        open(url, typingFollows: rowClicks.clickOpened(url))
      })
  }

  /// Shows the file, then, after a click on its row, gives its text typing. A file that failed to open
  /// shows its alert, and typing stays where it is.
  private func open(_ url: URL, typingFollows: Bool) {
    model.open(url)
    guard typingFollows, model.activeBuffer?.url == url else { return }
    Self.handTypingToFile(in: model)
  }

  /// A click on the row of the file already shown changes no selection, so the watch hands typing on
  /// itself (corc2 ruling: the second click of a double-click too).
  private func watchRowClicks() {
    rowClicks.start(
      shown: { [model] in model.activeBuffer?.url }, handOff: { [model] in Self.handTypingToFile(in: model) })
  }

  /// Gives the shown file's text typing once the editor is rebuilt, as Quick Open and a tab click do
  /// (owner ruling R31): the click left typing on the window, or on a toolbar button, so keys were
  /// dropped.
  private static func handTypingToFile(in model: FileWorkspaceViewModel) {
    WorkspaceKeyboardFocus.returnFocus(after: .treeFileClicked) { model.hostWindow }
  }

  // MARK: - Name-entry operations
  //
  // The pending operation and its text-field buffer live on the model (`pendingNameOperation` /
  // `nameOperationInput`), not local `@State`, so the menu bar's "New File…" / "New Folder…" commands
  // can start the same flow from outside this view — see `FileWorkspaceViewModel.beginNewFileAtRoot()`.

  private var nameInputBinding: Binding<String> {
    Binding(
      get: { model.nameOperationInput },
      set: { model.nameOperationInput = $0 })
  }

  private var nameAlertPresented: Binding<Bool> {
    Binding(
      get: { model.pendingNameOperation != nil },
      set: { presented in if !presented { model.cancelNameOperation() } })
  }

  private var nameAlertTitle: String {
    switch model.pendingNameOperation {
    case .newFile: return "New File"
    case .newFolder: return "New Folder"
    case .rename: return "Rename"
    case nil: return ""
    }
  }

  private var nameAlertConfirmTitle: String {
    if case .rename = model.pendingNameOperation { return "Rename" }
    return "Create"
  }

  // MARK: - Move

  /// Move needs a destination directory. A native open panel restricted to directories is the
  /// simplest correct chooser; the actual relocation is fail-closed in `FileSystemMutator`.
  private func chooseMoveDestination(for node: FileNode) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = model.project.url
    panel.prompt = "Move Here"
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    model.move(node.url, into: destination)
  }

  // MARK: - Trash confirmation

  private func confirmTrash(_ node: FileNode) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = TrashWords.confirmTitle(name: node.name)
    alert.informativeText = TrashWords.confirmMessage(isLink: TrashWords.isLink(at: node.url))
    // AppKit gives Cancel Escape. On this Mac it does not give a first-position Cancel Return,
    // so route only Return in this alert to the same safe button.
    let cancel = alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: TrashWords.confirmButton).hasDestructiveAction = true
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.window === alert.window, event.keyCode == 36,
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
      cancel.performClick(nil)
      return nil
    }
    let finish: (NSApplication.ModalResponse) -> Void = { response in
      if let monitor { NSEvent.removeMonitor(monitor) }
      if response == .alertSecondButtonReturn { model.trash(node.url) }
    }
    guard let window = model.hostWindow else { return finish(alert.runModal()) }
    alert.beginSheetModal(for: window, completionHandler: finish)
  }
}
