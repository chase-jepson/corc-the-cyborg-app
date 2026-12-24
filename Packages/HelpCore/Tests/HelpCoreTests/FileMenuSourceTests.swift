import Foundation
import XCTest

/// File ▸ Save goes AFTER the system's save group, never in place of it: a window-less menu probe
/// showed that `CommandGroup(replacing: .saveItem)` deletes File ▸ Close (⌘W) and Close All (⌥⌘W) too
/// (polish wave 2, A1). With no tab open, ⌘W then no longer closes the window, and it no longer closes
/// the Help window. The app has no test target, so pin it in the source.
final class FileMenuSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HelpCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // HelpCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  func testNoCommandGroupReplacesTheSystemSaveItems() throws {
    let files = try Self.swiftFiles()
    XCTAssertGreaterThan(files.count, 50, "the scan did not reach App/Sources")

    // Also the spelled-out `replacing: CommandGroupPlacement.saveItem`.
    let replacing = try NSRegularExpression(pattern: #"replacing:\s*(CommandGroupPlacement)?\.saveItem"#)
    var offenders: [String] = []
    for file in files {
      let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
      for (index, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        let range = NSRange(line.startIndex..., in: line)
        if replacing.firstMatch(in: line, range: range) != nil {
          offenders.append("\(file.lastPathComponent):\(index + 1)")
        }
      }
    }
    XCTAssertEqual(offenders, [], "replacing: .saveItem removes File ▸ Close and Close All; use after: .saveItem")
  }

  func testFileSaveIsAddedAfterTheSystemSaveItems() throws {
    let commands = try String(
      contentsOf: Self.appSources.appendingPathComponent("Commands/FileWorkspaceCommands.swift"), encoding: .utf8)

    XCTAssertTrue(commands.contains("CommandGroup(after: .saveItem)"), "File ▸ Save moved; re-pin this test")
    XCTAssertTrue(commands.contains("CatalogMenuButton(.save)"), "File ▸ Save must bind its key from the catalog")
  }

  /// File ▸ Save As… (⇧⌘S, owner ruling R24, 2026-10-02) sits right under Save, takes its title and key
  /// from the catalog (`ShortcutCatalogTests`), goes through the editor's one Save As
  /// (`saveActiveTabAs`), and is off by its own rule (`canSaveAs`, pinned in FileWorkspaceCore's
  /// `EditorAppWiringSourceTests`) and while the window has any sheet up, as New Session… and Open
  /// Project… are (`MainWindowSheets`, review-saveas LOW-3).
  func testFileSaveAsSitsUnderSaveWithItsKeyFromTheCatalog() throws {
    let commands = try String(
      contentsOf: Self.appSources.appendingPathComponent("Commands/FileWorkspaceCommands.swift"), encoding: .utf8)
    let app = try String(contentsOf: Self.appSources.appendingPathComponent("CommandOSApp.swift"), encoding: .utf8)

    let save = try XCTUnwrap(
      commands.range(
        of: "CatalogMenuButton(.save) { workspace?.save() }\n        .disabled(workspace?.canSave != true)"),
      "File ▸ Save moved; re-pin this test")
    let saveAs = try XCTUnwrap(
      commands.range(
        of: "CatalogMenuButton(.saveAs) { workspace?.saveActiveTabAs() }\n"
          + "        .disabled(workspace?.canSaveAs != true || sheets.isSheetUp)"),
      "File ▸ Save As… must bind its key from the catalog, call the shared Save As and keep its enable rule")
    let group = try XCTUnwrap(commands.range(of: "CommandGroup(after: .saveItem) {"))
    XCTAssertLessThan(group.upperBound, save.lowerBound)
    XCTAssertLessThan(save.upperBound, saveAs.lowerBound, "Save As… goes right under Save")
    XCTAssertNil(
      commands[save.upperBound..<saveAs.lowerBound].range(of: "}"), "Save As… is in Save's group, right under it")
    XCTAssertTrue(commands.contains("  let sheets: MainWindowSheets\n"))
    XCTAssertTrue(app.contains("FileWorkspaceCommands(sheets: model.mainWindowSheets)"), "not the window's sheets")
  }

  private static func swiftFiles() throws -> [URL] {
    guard let enumerator = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
  }
}
