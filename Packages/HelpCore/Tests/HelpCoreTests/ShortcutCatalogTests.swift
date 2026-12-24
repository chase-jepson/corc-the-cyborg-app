import HelpCore
import XCTest

/// `ShortcutCatalog` is the one list of CommandOS keyboard shortcuts: the menus bind their keys from
/// it and Help ▸ Keyboard Shortcuts prints it (A14).
final class ShortcutCatalogTests: XCTestCase {
  func testDisplayUsesApplesModifierOrder() {
    XCTAssertEqual(KeyChord("f", [.command, .shift]).display, "⇧⌘F")
    XCTAssertEqual(KeyChord("k", [.command, .shift, .option, .control]).display, "⌃⌥⇧⌘K")
    XCTAssertEqual(KeyChord(.return, [.shift, .command]).display, "⇧⌘↩")
    XCTAssertEqual(ShortcutCatalog.entry(.findInProject).display, "⇧⌘F")
  }

  func testKeysWithoutModifiersShowTheirName() {
    XCTAssertEqual(KeyChord(.return).display, "Return")
    XCTAssertEqual(KeyChord(.escape).display, "Esc")
    XCTAssertEqual(KeyChord(.leftArrow, [.option]).display, "⌥←")
  }

  func testFocusSessionIsOneEntryExpandingToNineChords() {
    let entry = ShortcutCatalog.entry(.focusSession)

    XCTAssertEqual(entry.chords.map(\.display), (1...9).map { "⌘\($0)" })
    XCTAssertEqual(entry.display, "⌘1–⌘9")
    XCTAssertEqual(entry.kind, .menu)
  }

  func testMenuShortcutsAreUniqueWithinEachScope() {
    XCTAssertEqual(ShortcutCatalog.menuConflicts(in: ShortcutCatalog.entries), [])
  }

  func testTheConflictCheckFindsTwoMenuItemsOnOneKeyButIgnoresDocumentedOnes() {
    let quickOpen = ShortcutCatalog.entry(.quickOpen)
    let clash = ShortcutEntry(
      id: .goToLine, title: "Clash", detail: "", chords: quickOpen.chords, scope: .appMenu, kind: .menu)
    let otherScope = ShortcutEntry(
      id: .save, title: "Elsewhere", detail: "", chords: quickOpen.chords, scope: .editorFocus, kind: .menu)
    let documented = ShortcutEntry(
      id: .closeTab, title: "Doc", detail: "", chords: quickOpen.chords, scope: .appMenu,
      kind: .documented(.framework("test")))

    XCTAssertEqual(
      ShortcutCatalog.menuConflicts(in: [quickOpen, clash, otherScope, documented]),
      [ShortcutConflict(scope: .appMenu, chord: "⌘P", ids: [.quickOpen, .goToLine])])
  }

  func testDialogsMayShareReturnAndEscBecauseTheyAreDocumentedNotBound() {
    let returnEntries = ShortcutCatalog.entries.filter { $0.chords == [KeyChord(.return)] }

    XCTAssertGreaterThan(returnEntries.count, 1)
    XCTAssertTrue(returnEntries.allSatisfy { $0.kind != .menu })
  }

  func testTheMenuBarShortcutsMatchTheMenus() {
    let menu = ShortcutCatalog.entries.filter { $0.kind == .menu }

    XCTAssertEqual(
      menu.map { "\($0.display) \($0.title)" },
      [
        "⌘O Open Project…",
        "⌘S Save",
        "⇧⌘S Save As…",
        "⌘P Quick Open",
        "⌘L Go to Line…",
        "⌘F Find",
        "⌘G Find Next",
        "⇧⌘G Find Previous",
        "⇧⌘F Find in Project",
        "⌃⌘1–⌃⌘9 Switch to Project 1–9",
        "⌘T New Session…",
        "⌘1–⌘9 Focus Session 1–9",
        "⇧⌘↩ Maximize or Restore Session",
        "⌘? Corc the Cyborg Help",
      ])
    XCTAssertTrue(menu.allSatisfy { $0.scope == .appMenu })
  }

  /// The close-tab prompt is an alert whose keys the app sets itself; Help lists all three (A8).
  func testTheCloseTabPromptDocumentsReturnCommandDAndEsc() {
    let prompt = [ShortcutID.closeTabSave, .closeTabDontSave, .closeTabCancel].map(ShortcutCatalog.entry)

    XCTAssertEqual(prompt.map { "\($0.display) \($0.title)" }, ["Return Save", "⌘D Don’t Save", "Esc Cancel"])
    XCTAssertTrue(prompt.allSatisfy { $0.scope == .sheet })
    XCTAssertTrue(
      prompt.allSatisfy { $0.kind == .documented(.appCode("App/Sources/Files/EditorTabBarView.swift")) })
  }

  func testEveryEntryHasATitleADetailAndAtLeastOneChord() {
    for entry in ShortcutCatalog.entries {
      XCTAssertFalse(entry.title.isEmpty, "\(entry.id)")
      XCTAssertFalse(entry.detail.isEmpty, "\(entry.id)")
      XCTAssertFalse(entry.chords.isEmpty, "\(entry.id)")
    }
  }

  func testEntriesAreListedScopeByScope() {
    let scopes = ShortcutCatalog.entries.map(\.scope)

    XCTAssertEqual(scopes, scopes.sorted { $0.order < $1.order })
  }
}
