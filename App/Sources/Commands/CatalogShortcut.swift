import HelpCore
import SwiftUI

/// A menu item whose title and key equivalent come from `ShortcutCatalog`, the list Help ▸ Keyboard
/// Shortcuts prints — so the menu and Help cannot disagree.
struct CatalogMenuButton: View {
  private let id: ShortcutID
  private let action: () -> Void

  init(_ id: ShortcutID, action: @escaping () -> Void) {
    self.id = id
    self.action = action
  }

  var body: some View {
    Button(ShortcutCatalog.entry(id).title, action: action)
      .catalogShortcut(id)
  }
}

extension View {
  /// Binds the key equivalent of a `.menu` catalog entry; `index` picks one chord of a run (⌘1–⌘9).
  /// This is the app's only computed `.keyboardShortcut`; any other must be a literal the catalog
  /// documents (`ShortcutLiteralLintTests` in HelpCore fails the gate otherwise).
  func catalogShortcut(_ id: ShortcutID, index: Int = 0) -> some View {
    let entry = ShortcutCatalog.entry(id)
    assert(entry.kind == .menu, "\(id) is a documented shortcut, not one the catalog binds")
    assert(entry.chords.indices.contains(index), "\(id) has no chord \(index)")
    let chord = entry.chords.indices.contains(index) ? entry.chords[index] : entry.chords[0]
    return self.keyboardShortcut(chord.keyboardShortcut)
  }
}

extension KeyChord {
  var keyboardShortcut: KeyboardShortcut {
    KeyboardShortcut(keyEquivalent, modifiers: eventModifiers)
  }

  private var keyEquivalent: KeyEquivalent {
    switch key {
    case .character(let character): KeyEquivalent(character)
    case .return: .return
    case .escape: .escape
    case .delete: .delete
    case .tab: .tab
    case .space: .space
    case .leftArrow: .leftArrow
    case .rightArrow: .rightArrow
    case .upArrow: .upArrow
    case .downArrow: .downArrow
    }
  }

  private var eventModifiers: EventModifiers {
    var result: EventModifiers = []
    if modifiers.contains(.control) { result.insert(.control) }
    if modifiers.contains(.option) { result.insert(.option) }
    if modifiers.contains(.shift) { result.insert(.shift) }
    if modifiers.contains(.command) { result.insert(.command) }
    return result
  }
}
