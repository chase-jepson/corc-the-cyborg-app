import Foundation
import XCTest

/// `.commandsRemoved()` on any scene drops the whole window list from the Window menu, including
/// Window ▸ Corc the Cyborg — the only way back to the workspace window after ⌘W while Help is open
/// (headed, 2026-09-30; a window-less menu probe showed both items vanish). The app has no test
/// target, so pin it in the source.
final class WindowMenuSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HelpCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // HelpCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  func testNoSceneRemovesItsWindowMenuCommands() throws {
    let app = try String(
      contentsOf: Self.appSources.appendingPathComponent("CommandOSApp.swift"), encoding: .utf8)

    XCTAssertTrue(app.contains("Window(\"Corc the Cyborg Help\""), "the Help scene moved; re-pin this test")
    XCTAssertFalse(app.contains(".commandsRemoved()"), "it removes Window ▸ Corc the Cyborg along with the Help item")
  }

  /// ⟲ Corc's panel is left out of the Window menu and out of ⌘` window cycling (step 6 U1, plan §4.7). The panel
  /// is the package's `CorcPanelWindow`; its settings are read off a real instance in CorcAvatarCore's tests, and
  /// this pin keeps the source lines. It is no SwiftUI scene, so it has no menu item of its own.
  func testCorcPanelIsOutOfTheWindowMenuAndCommandBacktick() throws {
    let root = Self.appSources.deletingLastPathComponent().deletingLastPathComponent()
    let window = try String(
      contentsOf: root.appendingPathComponent("Packages/CorcAvatarCore/Sources/CorcAvatarHost/Panel/CorcPanelWindow.swift"),
      encoding: .utf8)
    XCTAssertTrue(window.contains("isExcludedFromWindowsMenu = true"), "the panel would list in the Window menu")
    XCTAssertFalse(window.contains("isExcludedFromWindowsMenu = false"))
    let code = window.split(separator: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.hasPrefix("//") }.joined(separator: "\n")
    XCTAssertTrue(code.contains("case .hidden, .docked:\nlevel = .normal\ncollectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]"),
      "hidden and docked panels stay out of ⌘` cycling")
    XCTAssertTrue(code.contains("case .floating(let onTop):\nlevel = onTop ? .floating : .normal\ncollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]"),
      "both floating levels stay out of ⌘` cycling")
    XCTAssertTrue(code.contains("helper.collectionBehavior = [.ignoresCycle, .transient]"),
      "the temporary key-transfer helper stays out of ⌘` cycling")
    let app = try String(
      contentsOf: Self.appSources.appendingPathComponent("CommandOSApp.swift"), encoding: .utf8)
    XCTAssertFalse(app.contains("CorcPanelWindow"), "the panel is no scene")
    XCTAssertFalse(app.contains("Window(\"Corc\""), "a Corc window scene would add a Window menu item")
  }

  /// ⟲ The window titles are the Window menu's item names, and the title with no project is the same name.
  func testWindowTitlesCarryTheAppName() throws {
    let app = try String(
      contentsOf: Self.appSources.appendingPathComponent("CommandOSApp.swift"), encoding: .utf8)
    let content = try String(
      contentsOf: Self.appSources.appendingPathComponent("ContentView.swift"), encoding: .utf8)

    XCTAssertTrue(app.contains("Window(\"Corc the Cyborg\", id: Self.workspaceWindowID)"), "the workspace title")
    XCTAssertTrue(app.contains("Window(\"Corc the Cyborg Help\", id: HelpView.windowID)"), "the Help title")
    XCTAssertTrue(content.contains("?? \"Corc the Cyborg\""), "the title with no project")
    XCTAssertFalse(app.contains("Window(\"CommandOS"), "an old window title is back")
  }

  /// ⟲ Help names the Window menu item by the window's title: every "Window ▸" line says the new name, and
  /// the catalog's Close Window line too.
  func testHelpNamesTheWindowMenuItemByItsTitle() throws {
    let helpCore = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // HelpCoreTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // HelpCore
      .appendingPathComponent("Sources/HelpCore")
    let files = [
      "Topics/troubleshooting.md", "Topics/sessions.md", "Topics/files-and-editor.md",
      "Shortcuts/ShortcutCatalog.swift",
    ]
    for file in files {
      let text = try String(contentsOf: helpCore.appendingPathComponent(file), encoding: .utf8)
      XCTAssertTrue(text.contains("Window ▸ Corc the Cyborg"), "\(file) lost the Window menu item name")
      XCTAssertFalse(text.contains("Window ▸ CommandOS"), "\(file) still says Window ▸ CommandOS")
    }
  }

  /// ⟲ Help names the Help item by the Help window's title, and the snapshot's Help window carries the same
  /// title as the app's (review-rn1a LOW-1).
  func testHelpNamesTheHelpItemByItsTitle() throws {
    let helpCore = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // HelpCoreTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // HelpCore
      .appendingPathComponent("Sources/HelpCore")
    for file in ["Topics/getting-started.md", "Topics/keyboard-shortcuts.md"] {
      let text = try String(contentsOf: helpCore.appendingPathComponent(file), encoding: .utf8)
      XCTAssertTrue(text.contains("Corc the Cyborg Help"), "\(file) lost the Help item name")
      XCTAssertFalse(text.contains("CommandOS Help"), "\(file) still says CommandOS Help")
    }
    let snapshot = try String(
      contentsOf: Self.appSources.appendingPathComponent("Snapshot/SnapshotSurfaces.swift"), encoding: .utf8)
    XCTAssertTrue(snapshot.contains("window.title = \"Corc the Cyborg Help\""), "the snapshot's Help title")
  }
}
