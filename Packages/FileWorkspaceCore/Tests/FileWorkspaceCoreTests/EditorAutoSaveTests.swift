import Foundation
import XCTest

@testable import FileWorkspaceCore

final class EditorAutoSaveTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("auto-save-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  func testDelayedSaveUsesTheConflictSafeSaverAndKeepsBothVersions() throws {
    let url = folder.appendingPathComponent("draft.txt")
    try "base".write(to: url, atomically: true, encoding: .utf8)
    let original = try EditorBuffer.open(url: url)
    let tabs = EditorTabs().opening(original).applyingEdit(from: url, text: "my edit")
    let edited = try XCTUnwrap(tabs.buffer(for: url))
    try "external edit".write(to: url, atomically: true, encoding: .utf8)

    guard case .conflict = tabs.autoSaving(edited, with: EditorBufferSaver()) else {
      return XCTFail("An external edit must refuse auto save")
    }
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "external edit")
    XCTAssertEqual(tabs.buffer(for: url), edited)
  }

  func testMissingFileIsHeldForManualSaveWithoutRecreatingIt() throws {
    let url = folder.appendingPathComponent("draft.txt")
    try "base".write(to: url, atomically: true, encoding: .utf8)
    let original = try EditorBuffer.open(url: url)
    let tabs = EditorTabs().opening(original).applyingEdit(from: url, text: "my edit")
    let edited = try XCTUnwrap(tabs.buffer(for: url))
    try FileManager.default.removeItem(at: url)

    guard case .needsManualSave = tabs.autoSaving(edited, with: EditorBufferSaver()) else {
      return XCTFail("A missing file must wait for a manual choice")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    XCTAssertTrue(tabs.isDirty(url))
  }

  func testOlderDelayedEditCannotSaveOverNewerText() throws {
    let url = folder.appendingPathComponent("draft.txt")
    try "base".write(to: url, atomically: true, encoding: .utf8)
    let initial = EditorTabs().opening(try EditorBuffer.open(url: url))
    let first = initial.applyingEdit(from: url, text: "first")
    let firstBuffer = try XCTUnwrap(first.buffer(for: url))
    let newer = first.applyingEdit(from: url, text: "newer")

    XCTAssertEqual(newer.autoSaving(firstBuffer, with: EditorBufferSaver()), .stale)
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "base")
    XCTAssertTrue(newer.isDirty(url))
  }

  func testMergeWaitsForExplicitSaveAcrossTimerResumptionEditsAndFileMove() throws {
    let url = folder.appendingPathComponent("draft.txt")
    try "base".write(to: url, atomically: true, encoding: .utf8)
    let saver = EditorBufferSaver()
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: url)).applyingEdit(from: url, text: "mine")
    let edited = try XCTUnwrap(tabs.buffer(for: url))
    try "external".write(to: url, atomically: true, encoding: .utf8)
    guard case .conflict(let conflict) = tabs.autoSaving(edited, with: saver),
      case .merged(let draft, let report) = EditorBufferReconciler().resolve(conflict, choosing: .merge, for: edited)
    else { return XCTFail("Expected a refused auto save followed by Merge") }
    XCTAssertTrue(report.hasConflicts)
    tabs = tabs.replacing(draft)
    XCTAssertEqual(tabs.autoSaving(draft, with: saver), .needsManualSave)
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "external")

    let moved = folder.appendingPathComponent("renamed.txt")
    try FileManager.default.moveItem(at: url, to: moved)
    tabs = tabs.retargeting(movedFrom: url, to: moved).applyingEdit(from: moved, text: "reviewed")
    let reviewed = try XCTUnwrap(tabs.buffer(for: moved))
    XCTAssertEqual(tabs.autoSaving(reviewed, with: saver), .needsManualSave)
    XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "external")

    let other = folder.appendingPathComponent("other.txt")
    try "other".write(to: other, atomically: true, encoding: .utf8)
    tabs = tabs.opening(try EditorBuffer.open(url: other)).applyingEdit(from: other, text: "new")
    guard case .saved(let savedOther) = tabs.autoSaving(try XCTUnwrap(tabs.buffer(for: other)), with: saver)
    else { return XCTFail("Another file should still auto save") }
    XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "new")
    XCTAssertEqual(savedOther.autoSaving(reviewed, with: saver), .needsManualSave)

    try "changed again".write(to: moved, atomically: true, encoding: .utf8)
    guard case .conflict(let secondConflict) = try saver.save(reviewed),
      case .readyToOverwrite(let confirmed) = EditorBufferReconciler().resolve(
        secondConflict, choosing: .keepLocal, for: reviewed)
    else { return XCTFail("Another disk change should require confirmation again") }
    XCTAssertEqual(savedOther.replacing(confirmed).autoSaving(confirmed, with: saver), .needsManualSave)
    XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "changed again")

    guard case .saved(let saved) = try saver.save(confirmed)
    else { return XCTFail("Explicit Save should accept the reviewed file") }
    XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "reviewed")
    let next = savedOther.replacing(saved).applyingEdit(from: moved, text: "later edit")
    guard case .saved = next.autoSaving(try XCTUnwrap(next.buffer(for: moved)), with: saver)
    else { return XCTFail("A successful manual save releases this file for auto save") }
    XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "later edit")
  }
}
