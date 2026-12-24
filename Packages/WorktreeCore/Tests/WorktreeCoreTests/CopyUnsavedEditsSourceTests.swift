import Foundation
import XCTest

/// The App has no test target: pin how the Worktrees sheet uses `CopyUnsavedEdits` (review-tabs L2).
/// The unsaved-edits refusal is asked once more right before the removal, after the awaits that read
/// ownership and the playbook blocker, so an edit made meanwhile is still seen. Line comments are
/// removed first.
final class CopyUnsavedEditsSourceTests: XCTestCase {
  private static let worktrees = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // WorktreeCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // WorktreeCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Worktrees")
  private static let worktreesModel = worktrees.appendingPathComponent("WorktreesModel.swift")
  private static let worktreesSheet = worktrees.appendingPathComponent("WorktreesSheet.swift")

  func testTheRefusalIsAskedAgainRightBeforeTheRemoval() throws {
    let code = try Self.code()
    let confirm = try XCTUnwrap(code.range(of: "func confirmRemoval(")).upperBound
    let blocker = try XCTUnwrap(code.range(of: "await removalBlocker(", range: confirm..<code.endIndex))
    let remove = try XCTUnwrap(code.range(of: "remover.remove(", range: blocker.upperBound..<code.endIndex))

    XCTAssertNotNil(
      code.range(of: "refuseIfUnsavedEdits(inside: pending.preview.path)", range: confirm..<blocker.lowerBound),
      "no early refusal")
    XCTAssertNotNil(
      code.range(of: "refuseIfUnsavedEdits(inside: pending.preview.path)", range: blocker.upperBound..<remove.lowerBound),
      "no refusal between the last await and the removal")
  }

  /// `CopyUnsavedEdits.reach` matches through `PathIdentity.removal(of:reaches:)`, as `inside` does, and
  /// also tells a link outside pointing in apart: the refusal hands those to the text on their own.
  func testTheRefusalComparesPathsThroughPathIdentity() throws {
    let code = try Self.code()
    XCTAssertTrue(code.contains("CopyUnsavedEdits.reach(of: file.url.path, into: copyPath)"), "case/symlink-aware match gone")
    XCTAssertTrue(code.contains("pointingIn: held.filter { $0.reach == .pointsIn }"), "links pointing in not told apart")
  }

  /// QA pass 5 B5 (`UnsavedChangesTests.testTheWorktreesRowSaysWhichUnsavedTabsHoldTheCopy`): a row whose
  /// copy holds unsaved edits says which, the way the refusal finds them, and offers no Remove.
  func testARowWithUnsavedEditsSaysSoInsteadOfOfferingRemove() throws {
    let model = try Self.code()
    XCTAssertTrue(model.contains("unsavedEditBlocks = Self.unsavedEditBlocks(for: mine)"), "reload no longer reads them")
    XCTAssertTrue(model.contains("CopyUnsavedEdits.reach(of: $0.url.path, into: row.listing.path) != nil"))
    XCTAssertTrue(model.contains("[removalBlocks[path], unsavedEditBlocks[path]]"), "the row's block leaves them out")
    let sheet = try Self.code(Self.worktreesSheet)
    XCTAssertTrue(
      sheet.contains("isRemovable: model.savedSessionsError == nil && model.removalBlock(for: row.listing.path) == nil"),
      "Remove is offered while a tab holds the copy")
    XCTAssertTrue(sheet.contains("removalBlock: model.removalBlock(for: row.listing.path)"), "the row doesn't say why")
  }

  /// QA pass 5 B5: the sheet reopened with last time's "Removed …" line.
  func testTheSheetOpensWithoutLastTimesResult() throws {
    let model = try Self.code()
    let opened = try XCTUnwrap(model.range(of: "func sheetOpened(")).upperBound
    let reload = try XCTUnwrap(model.range(of: "await reload(playbooks: playbooks)", range: opened..<model.endIndex))
    XCTAssertNotNil(model.range(of: "notice = nil", range: opened..<reload.lowerBound))
    XCTAssertNotNil(model.range(of: "removalError = nil", range: opened..<reload.lowerBound))
    XCTAssertTrue(try Self.code(Self.worktreesSheet).contains(".task { await model.sheetOpened(playbooks: app.playbooks) }"))
  }

  private static func code(_ file: URL = worktreesModel) throws -> String {
    try String(contentsOf: file, encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }
}
