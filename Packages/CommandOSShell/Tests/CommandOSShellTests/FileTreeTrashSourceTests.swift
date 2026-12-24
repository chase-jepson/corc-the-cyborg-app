import Foundation
import XCTest

/// "Delete moves to Trash" (Chase, 2026-11-01). The App has no test target: pin how the tree reaches the
/// Trash. The menu item and the confirm must call `trash`, never an erase, and a permanent delete must
/// wait for its own confirm. Line comments are removed first.
final class FileTreeTrashSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func code(_ path: String) throws -> String {
    try String(contentsOf: Self.appSources.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  func testTheTreeConfirmSendsTheItemToTheTrash() throws {
    let tree = try code("Files/FileTreeView.swift")
    XCTAssertTrue(tree.contains("if response == .alertSecondButtonReturn { model.trash(node.url) }"))
    XCTAssertTrue(tree.contains("Button(TrashWords.menuItem, role: .destructive) { confirmTrash(node) }"))
    XCTAssertFalse(tree.contains("model.deletePermanently(target"), "the first confirm never erases")
    XCTAssertFalse(tree.contains("Button(\"Delete\""), "no plain Delete button is left")
  }

  func testAPermanentDeleteWaitsForItsOwnConfirm() throws {
    let tree = try code("Files/FileTreeView.swift")
    XCTAssertTrue(tree.contains("Button(TrashWords.permanentButton, role: .destructive)"))
    XCTAssertTrue(tree.contains("model.deletePermanently(offer)"))
    let model = try code("Files/FileWorkspaceViewModel.swift")
    let trash = try XCTUnwrap(model.range(of: "func trash(_ url: URL) {"))
    let permanent = try XCTUnwrap(model.range(of: "func deletePermanently(_ offer: PermanentDeleteOffer) {"))
    let body = String(model[trash.lowerBound..<permanent.lowerBound])
    XCTAssertTrue(body.contains("PermanentDeleteOffer(url: failed"))
    XCTAssertFalse(body.contains("deletePermanently"), "a refused Trash never erases by itself")
    XCTAssertTrue(body.contains("Task { @MainActor"), "the second dialog is raised on the next turn")
    XCTAssertFalse(body.contains("\n      permanentDeleteOffer = "), "never set in the same turn")
  }

  func testTheEraseOnlyRunsOnTheItemTheTrashRefused() throws {
    let model = try code("Files/FileWorkspaceViewModel.swift")
    let trash = try XCTUnwrap(model.range(of: "func trash(_ url: URL) {"))
    let attempt = try XCTUnwrap(model.range(of: "try mutator.trash(url)"))
    let identity = try XCTUnwrap(model.range(of: "let identity = ItemIdentity(of: url)"))
    XCTAssertTrue(trash.lowerBound < identity.lowerBound && identity.lowerBound < attempt.lowerBound,
      "the item is identified before the Trash attempt")
    XCTAssertTrue(model.contains("identity: identity)"), "the offer carries the identity")
    XCTAssertTrue(model.contains("try mutator.deletePermanently(url, ifUnchangedSince: offer.identity)"))
  }

  func testCancelIsTheSecondDialogsDefaultAndTheActionCapturesTheOffer() throws {
    let tree = try code("Files/FileTreeView.swift")
    XCTAssertTrue(tree.contains("presenting: permanentOffer"), "the action gets its own copy of the offer")
    let cancel = try XCTUnwrap(tree.range(of: "Button(\"Cancel\", role: .cancel) { model.permanentDeleteOffer = nil }\n        .keyboardShortcut(.defaultAction)"))
    let erase = try XCTUnwrap(tree.range(of: "Button(TrashWords.permanentButton"))
    XCTAssertGreaterThan(cancel.lowerBound, erase.lowerBound)
    let eraseBlock = String(tree[erase.lowerBound..<cancel.lowerBound])
    XCTAssertFalse(eraseBlock.contains("defaultAction"), "Delete Permanently is never the default")
    XCTAssertTrue(eraseBlock.contains("model.deletePermanently(offer)"))
  }

  func testCancelIsAlsoTheFirstDialogsDefault() throws {
    let tree = try code("Files/FileTreeView.swift")
    let confirm = try XCTUnwrap(tree.range(of: "private func confirmTrash(_ node: FileNode)"))
    let dialog = String(tree[confirm.lowerBound...])
    let cancel = try XCTUnwrap(dialog.range(of: "let cancel = alert.addButton(withTitle: \"Cancel\")"))
    let trash = try XCTUnwrap(dialog.range(of: "alert.addButton(withTitle: TrashWords.confirmButton).hasDestructiveAction = true"))
    XCTAssertLessThan(cancel.lowerBound, trash.lowerBound)
    XCTAssertTrue(dialog.contains("event.window === alert.window, event.keyCode == 36"))
    XCTAssertTrue(dialog.contains("cancel.performClick(nil)"))
    XCTAssertTrue(dialog.contains("NSEvent.removeMonitor(monitor)"))
    XCTAssertTrue(dialog.contains("guard let window = model.hostWindow"), "the sheet stays on this project's window")
    XCTAssertTrue(dialog.contains("if response == .alertSecondButtonReturn { model.trash(node.url) }"))
  }

  func testBothDialogsReadLinkNessFromLstatNotTheRowKind() throws {
    let tree = try code("Files/FileTreeView.swift")
    XCTAssertTrue(tree.contains("TrashWords.isLink(at: node.url)"), "the first dialog asks lstat")
    XCTAssertTrue(tree.contains("TrashWords.isLink(at: url)"), "the second dialog asks lstat")
    XCTAssertFalse(tree.contains("guard case .link = node?.kind"), "a link to a file is listed as a file")
  }

  func testATrashedFilesDirtyTabStaysOpen() throws {
    let model = try code("Files/FileWorkspaceViewModel.swift")
    XCTAssertTrue(model.contains("tabs.closingIfClean(url)"))
  }
}
