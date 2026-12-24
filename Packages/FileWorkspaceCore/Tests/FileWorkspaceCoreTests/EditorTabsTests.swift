import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// The multi-tab open-buffer model. `EditorTabs` is an immutable value: every mutation returns a new
/// value, never touching the old one. The load-bearing guard here is edit ROUTING — an edit reported
/// by the editor bound to file A must land in tab A's buffer and NEVER in another tab, even when a
/// different tab is active. This is the tabs-era continuation of the fail-closed write guard on main.
final class EditorTabsTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorTabsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func writeFile(_ name: String, _ contents: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(contents.utf8).write(to: url)
    return url
  }

  // MARK: - Opening / activating

  func testOpeningAppendsATabAndMakesItActive() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B"))

    let tabs = EditorTabs().opening(a).opening(b)

    XCTAssertEqual(tabs.urls, [a.url, b.url])
    XCTAssertEqual(tabs.active?.url, b.url)
  }

  func testOpeningAnAlreadyOpenURLActivatesItWithoutReplacingItsUnsavedEdits() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A original"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B"))

    // A gets an unsaved edit while open.
    guard case .success(let editedA) = a.replacingFullText(from: a.url, with: "A edited") else {
      return XCTFail("edit A should succeed")
    }
    var tabs = EditorTabs().opening(editedA).opening(b)
    XCTAssertEqual(tabs.active?.url, b.url)

    // Re-open A from the tree: it must re-activate the SAME tab, keeping the unsaved edit — not reset
    // it to the freshly-read-from-disk buffer the caller passes in.
    let freshlyReadA = try EditorBuffer.open(url: a.url)
    tabs = tabs.opening(freshlyReadA)

    XCTAssertEqual(tabs.urls, [a.url, b.url], "no duplicate tab")
    XCTAssertEqual(tabs.active?.url, a.url)
    XCTAssertEqual(String(decoding: tabs.active!.snapshot.source, as: UTF8.self), "A edited")
    XCTAssertTrue(tabs.active!.isDirty)
  }

  func testActivatingAnUnopenedURLIsANoOp() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A"))
    let tabs = EditorTabs().opening(a)
    let unknown = tempDir.appendingPathComponent("nope.txt")

    let after = tabs.activating(unknown)

    XCTAssertEqual(after.active?.url, a.url)
  }

  // MARK: - Edit routing (the sacred guard, tabs era)

  func testAnEditIsRoutedToTheTabMatchingItsOriginURLNotTheActiveTab() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A original"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B original"))
    // A and B open; B is active.
    let tabs = EditorTabs().opening(a).opening(b)
    XCTAssertEqual(tabs.active?.url, b.url)

    // A change tagged with A's URL arrives (A's editor is still alive off-screen).
    let after = tabs.applyingEdit(from: a.url, text: "A got the keystroke")

    // It lands in A, and B is byte-for-byte untouched.
    XCTAssertEqual(
      String(decoding: after.buffer(for: a.url)!.snapshot.source, as: UTF8.self),
      "A got the keystroke")
    XCTAssertEqual(after.buffer(for: b.url)!.snapshot.source, Array("B original".utf8))
    // Active tab selection is unchanged by a background edit.
    XCTAssertEqual(after.active?.url, b.url)
  }

  func testAnEditWhoseOriginURLMatchesNoOpenTabIsDroppedAndNoTabChanges() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A original"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B original"))
    let tabs = EditorTabs().opening(a).opening(b)

    let ghost = tempDir.appendingPathComponent("closed.txt")
    let after = tabs.applyingEdit(from: ghost, text: "text from a closed editor")

    XCTAssertEqual(after, tabs, "an edit for no open tab must change nothing at all")
  }

  func testANonUTF8TabRefusesTheEditAndKeepsItsExactBytes() throws {
    let rawBytes: [UInt8] = [0x63, 0x61, 0x66, 0xE9]  // "caf" + Latin-1 0xE9, invalid UTF-8
    let url = tempDir.appendingPathComponent("latin1.txt")
    try Data(rawBytes).write(to: url)
    let latin1 = try EditorBuffer.open(url: url)
    let tabs = EditorTabs().opening(latin1)

    let after = tabs.applyingEdit(from: url, text: String(decoding: rawBytes, as: UTF8.self) + "x")

    XCTAssertEqual(after.buffer(for: url)!.snapshot.source, rawBytes)
  }

  // MARK: - Closing

  func testClosingTheActiveTabActivatesItsRightNeighbor() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B"))
    let c = try EditorBuffer.open(url: try writeFile("c.txt", "C"))
    let tabs = EditorTabs().opening(a).opening(b).opening(c).activating(b.url)

    let after = tabs.closing(b.url)

    XCTAssertEqual(after.urls, [a.url, c.url])
    XCTAssertEqual(after.active?.url, c.url, "closing the middle active tab picks the right neighbor")
  }

  func testClosingTheLastActiveTabActivatesItsLeftNeighbor() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B"))
    let tabs = EditorTabs().opening(a).opening(b)  // b active (last opened)

    let after = tabs.closing(b.url)

    XCTAssertEqual(after.urls, [a.url])
    XCTAssertEqual(after.active?.url, a.url)
  }

  func testClosingANonActiveTabLeavesTheActiveSelectionAlone() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B"))
    let c = try EditorBuffer.open(url: try writeFile("c.txt", "C"))
    let tabs = EditorTabs().opening(a).opening(b).opening(c).activating(c.url)

    let after = tabs.closing(a.url)

    XCTAssertEqual(after.urls, [b.url, c.url])
    XCTAssertEqual(after.active?.url, c.url)
  }

  func testClosingIfCleanClosesACleanTabButKeepsADirtyOne() throws {
    let clean = try EditorBuffer.open(url: try writeFile("clean.txt", "C"))
    let dirty = try EditorBuffer.open(url: try writeFile("dirty.txt", "D"))
    guard case .success(let edited) = dirty.replacingFullText(from: dirty.url, with: "D edited") else {
      return XCTFail("edit should succeed")
    }
    let tabs = EditorTabs().opening(clean).opening(edited)

    XCTAssertEqual(tabs.closingIfClean(clean.url).urls, [edited.url])
    let kept = tabs.closingIfClean(edited.url)
    XCTAssertEqual(kept, tabs, "a tab with unsaved edits stays open")
    XCTAssertEqual(String(decoding: kept.buffer(for: edited.url)!.snapshot.source, as: UTF8.self), "D edited")
  }

  func testClosingTheOnlyTabLeavesNothingActive() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A"))
    let tabs = EditorTabs().opening(a)

    let after = tabs.closing(a.url)

    XCTAssertTrue(after.isEmpty)
    XCTAssertNil(after.active)
  }

  // MARK: - Replacing (after save / reconcile) and dirty query

  func testReplacingUpdatesOnlyTheMatchingTab() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A original"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B original"))
    let tabs = EditorTabs().opening(a).opening(b)

    guard case .success(let editedA) = a.replacingFullText(from: a.url, with: "A saved") else {
      return XCTFail("edit should succeed")
    }
    let after = tabs.replacing(editedA)

    XCTAssertEqual(
      String(decoding: after.buffer(for: a.url)!.snapshot.source, as: UTF8.self), "A saved")
    XCTAssertEqual(after.buffer(for: b.url)!.snapshot.source, Array("B original".utf8))
  }

  func testHasDirtyTabsReflectsAnyUnsavedTab() throws {
    let a = try EditorBuffer.open(url: try writeFile("a.txt", "A"))
    let b = try EditorBuffer.open(url: try writeFile("b.txt", "B"))
    var tabs = EditorTabs().opening(a).opening(b)
    XCTAssertFalse(tabs.hasDirtyTabs)

    tabs = tabs.applyingEdit(from: a.url, text: "A dirty")

    XCTAssertTrue(tabs.hasDirtyTabs)
    XCTAssertTrue(tabs.isDirty(a.url))
    XCTAssertFalse(tabs.isDirty(b.url))
  }
}
