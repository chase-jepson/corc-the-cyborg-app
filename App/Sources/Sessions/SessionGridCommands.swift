import HelpCore
import SessionPaneCore
import SwiftUI

/// Exposes the visible project's Sessions grid to the menu bar (same `@FocusedValue` pattern as
/// `FileWorkspaceCommands`), so ⌘1…⌘9 and ⇧⌘↩ fire even while a terminal has keyboard focus — a
/// hidden per-view `.keyboardShortcut` button does not.
struct SessionGridFocusedValueKey: FocusedValueKey {
  typealias Value = SessionGridModel
}

/// Whether the visible project's New Session popover is open (toolbar + button, ⌘T).
struct NewSessionPopoverFocusedValueKey: FocusedValueKey {
  typealias Value = Binding<Bool>
}

/// Whether the visible project's Worktrees sheet is open.
struct WorktreesSheetFocusedValueKey: FocusedValueKey {
  typealias Value = Binding<Bool>
}

/// Whether the workspace's Agents… sheet is open — so the menu bar can open it, like the toolbar
/// button (every toolbar command also lives in the menu bar).
struct AgentsSheetFocusedValueKey: FocusedValueKey {
  typealias Value = Binding<Bool>
}

extension FocusedValues {
  var sessionGrid: SessionGridModel? {
    get { self[SessionGridFocusedValueKey.self] }
    set { self[SessionGridFocusedValueKey.self] = newValue }
  }

  var agentsSheet: Binding<Bool>? {
    get { self[AgentsSheetFocusedValueKey.self] }
    set { self[AgentsSheetFocusedValueKey.self] = newValue }
  }

  var newSessionPopover: Binding<Bool>? {
    get { self[NewSessionPopoverFocusedValueKey.self] }
    set { self[NewSessionPopoverFocusedValueKey.self] = newValue }
  }

  var worktreesSheet: Binding<Bool>? {
    get { self[WorktreesSheetFocusedValueKey.self] }
    set { self[WorktreesSheetFocusedValueKey.self] = newValue }
  }
}

/// The "Sessions" menu: New Session…, the grid layout, focus cell 1…9, maximize/restore the focused
/// cell, Worktrees… and the Agents… sheet — every Sessions toolbar command. New Session…, Worktrees…
/// and Agents… are off while the workspace window has a sheet up (`MainWindowSheets`).
struct SessionGridCommands: Commands {
  let sheets: MainWindowSheets
  @FocusedValue(\.sessionGrid) private var grid
  @FocusedValue(\.agentsSheet) private var agentsSheet
  @FocusedValue(\.newSessionPopover) private var newSessionPopover
  @FocusedValue(\.worktreesSheet) private var worktreesSheet

  var body: some Commands {
    CommandMenu("Sessions") {
      CatalogMenuButton(.newSession) {
        if let newSessionPopover { presentPopover(newSessionPopover) }
      }
        .disabled(newSessionPopover == nil || sheets.isSheetUp)
      Divider()
      // Checked items, like the toolbar's Grid / Single switch.
      Toggle("Show as Grid", isOn: layoutBinding(.grid))
        .disabled(grid == nil)
      Toggle("Show Focused Session Only", isOn: layoutBinding(.single))
        .disabled(grid == nil)
      Divider()
      // Keys come from `ShortcutCatalog`: one ⌘1–⌘9 entry, one chord per item.
      ForEach(1...9, id: \.self) { number in
        Button("Focus Session \(number)") { grid?.focus(index: number - 1) }
          .catalogShortcut(.focusSession, index: number - 1)
          .disabled(grid == nil)
      }
      Divider()
      CatalogMenuButton(.maximizeSession) { grid?.toggleMaximize() }
        .disabled(grid == nil)
      Divider()
      Button("Worktrees…") { worktreesSheet?.wrappedValue = true }
        .disabled(worktreesSheet == nil || sheets.isSheetUp)
      Button("Agents…") { agentsSheet?.wrappedValue = true }
        .disabled(agentsSheet == nil || sheets.isSheetUp)
    }
  }

  private func layoutBinding(_ mode: SessionGridLayout.Mode) -> Binding<Bool> {
    Binding(get: { grid?.mode == mode }, set: { isOn in if isOn { grid?.mode = mode } })
  }
}

/// Shows a popover whose flag may already be set — a popover that could not present because its
/// button sat in the toolbar's overflow menu. The flag is then cleared and set again on the next
/// run-loop turn, so the next click or ⌘T tries again instead of doing nothing.
@MainActor
func presentPopover(_ flag: Binding<Bool>) {
  guard flag.wrappedValue else {
    flag.wrappedValue = true
    return
  }
  flag.wrappedValue = false
  DispatchQueue.main.async { flag.wrappedValue = true }
}
