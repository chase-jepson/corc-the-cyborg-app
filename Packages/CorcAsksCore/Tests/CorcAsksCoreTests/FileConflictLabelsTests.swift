import Foundation
import FileWorkspaceCore
import XCTest
@testable import CorcAsksCore

final class FileConflictLabelsTests: XCTestCase {
  private func conflict(_ root: String, _ file: String, displayName: String? = nil, sample: Bool = false) -> AskFileConflict {
    AskFileConflict(
      tab: AskFileTab(projectID: root, fileURL: URL(fileURLWithPath: file)),
      displayName: displayName, isSample: sample)
  }

  private func sources(_ conflicts: [AskFileConflict]) -> AskSources {
    AskSources(now: Ask.t0, fileConflicts: conflicts)
  }

  private func rows(_ conflicts: [AskFileConflict]) -> [CorcAsk] {
    CorcAskFeed.asks(from: sources(conflicts))
  }

  private func words(_ name: String) -> String {
    "\"\(name)\" changed on disk while you had edits. Show it?"
  }

  func testSingleUniqueNameKeepsExactCopyAndProjectURLRoute() throws {
    let file = conflict("/private/tmp/left", "/private/tmp/left/Sources/notes.md", displayName: "Sources/notes.md")
    let row = try XCTUnwrap(rows([file]).first)
    XCTAssertEqual(row.words, words("notes.md"))
    XCTAssertEqual(row.id, .fileConflict(file.tab))
    XCTAssertEqual(row.buttons, [Ask.button(.yes, "Show", .showFile(file.tab)), Ask.button(.no, "Later", .later)])
  }

  func testTwoProjectsWithSameFileNameHaveDistinctWordsAndUnchangedDestinations() {
    let left = conflict("/private/tmp/left", "/private/tmp/left/notes.md")
    let right = conflict("/private/tmp/right", "/private/tmp/right/notes.md")
    let live = sources([left, right])
    let shown = CorcAskFeed.asks(from: live)
    XCTAssertEqual(shown.map(\.words), [words("left — notes.md"), words("right — notes.md")])
    XCTAssertEqual(shown.map(\.id), [.fileConflict(left.tab), .fileConflict(right.tab)])
    XCTAssertEqual(shown.map(\.yes?.route), [.showFile(left.tab), .showFile(right.tab)])

    let later = AskAnswer.perform(.bubble(.fileConflict(left.tab), .later), live: live, book: CorcAskBook())
    XCTAssertEqual(later.outcome, .hidden)
    XCTAssertEqual(later.book.visible(shown).map(\.id), [.fileConflict(right.tab)])
    XCTAssertEqual(
      AskAnswer.perform(.bubble(.fileConflict(left.tab), .showFile(left.tab)), live: sources([right]), book: .init()).outcome,
      .changed)
  }

  func testRepeatedProjectFolderNamesUseOnlyDistinguishingRootSuffix() {
    let a = conflict("/private/tmp/client/repo", "/private/tmp/client/repo/notes.md")
    let b = conflict("/private/tmp/server/repo", "/private/tmp/server/repo/notes.md")
    XCTAssertEqual(rows([a, b]).map(\.words), [words("client/repo — notes.md"), words("server/repo — notes.md")])

    let c = conflict("/private/tmp/client/deep/repo", "/private/tmp/client/deep/repo/notes.md")
    let d = conflict("/private/tmp/server/deep/repo", "/private/tmp/server/deep/repo/notes.md")
    XCTAssertEqual(rows([c, d]).map(\.words), [words("client/deep/repo — notes.md"), words("server/deep/repo — notes.md")])
  }

  func testNestedAndOutsideFilesUseWorkspaceDisplayNamesWithoutPrivatePaths() {
    let nested = conflict("/fixture/projects/left", "/fixture/projects/left/Sources/notes.md", displayName: "Sources/notes.md")
    let outside = conflict("/fixture/projects/right", "/fixture/external/notes.md", displayName: "notes.md")
    let shown = rows([nested, outside])
    XCTAssertEqual(shown.map(\.words), [words("left — Sources/notes.md"), words("right — notes.md")])
    XCTAssertFalse(shown.map(\.words).joined().contains("/fixture"))
    XCTAssertFalse(shown.map(\.words).joined().contains("external"))
    XCTAssertEqual(shown.map(\.yes?.route), [.showFile(nested.tab), .showFile(outside.tab)])
  }

  func testCanonicallyEquivalentNamesCollideAndDuplicateTabDoesNotAddACollision() {
    let composed = conflict("/private/tmp/left", "/private/tmp/left/café.md")
    let decomposed = conflict("/private/tmp/right", "/private/tmp/right/cafe\u{301}.md")
    XCTAssertEqual(rows([composed, decomposed]).map(\.words), [words("left — café.md"), words("right — cafe\u{301}.md")])
    XCTAssertEqual(rows([composed, composed]).map(\.words), [words("café.md")])
  }

  func testFilesystemRootHasAVisibleProjectLabel() {
    let file = UnsavedFile(url: URL(fileURLWithPath: "/fixture/a/notes.md"), projectRoot: URL(fileURLWithPath: "/"))
    let root = conflict("/", file.url.path, displayName: file.displayName)
    let repo = conflict("/repo", "/repo/notes.md")
    XCTAssertTrue(file.isInsideProject)
    XCTAssertEqual(rows([root, repo]).map(\.words), [words("/ — fixture/a/notes.md"), words("repo — notes.md")])
  }

  func testSampleFileDoesNotChangeARealFileName() {
    let real = conflict("/private/tmp/left", "/private/tmp/left/main.swift")
    let sample = conflict("/private/tmp/sample", "/private/tmp/sample/main.swift", sample: true)
    XCTAssertEqual(rows([real, sample]).map(\.words), [words("main.swift"), words("main.swift")])
  }

  /// Two real dirty buffers encounter external writes. Feed, fold, Show planning and stale clicks use
  /// the same project/URL handles that the App reader supplies; neither save may change the writer's bytes.
  func testTwoRealBuffersKeepDistinctBubbleRoutesAndDiskBytes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CorcConflictLabels-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let projects = ["left", "right"].map { root.appendingPathComponent($0, isDirectory: true) }
    let urls = projects.map { $0.appendingPathComponent("notes.md") }
    var conflicts: [AskFileConflict] = []
    var dirtyBuffers: [EditorBuffer] = []
    var saveResults: [EditorSaveResult] = []
    for (index, project) in projects.enumerated() {
      try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
      try Data("Original \(index)".utf8).write(to: urls[index])
      let dirty = try EditorBuffer.open(url: urls[index])
        .replacingFullText(from: urls[index], with: "Local \(index)").get()
      XCTAssertTrue(dirty.isDirty)
      try Data("Outside \(index)".utf8).write(to: urls[index])
      guard case .conflict(let saveConflict) = try EditorBufferSaver().save(dirty) else {
        return XCTFail("the external edit should refuse the save")
      }
      dirtyBuffers.append(dirty)
      saveResults.append(.conflict(saveConflict))
      conflicts.append(AskFileConflict(
        tab: AskFileTab(projectID: project.path, fileURL: urls[index]),
        displayName: UnsavedFile(url: urls[index], projectRoot: project).displayName))
    }

    let live = sources(conflicts)
    let fold = CorcAskFold.fold(live, book: .init(), cuedRotations: [], showsAsks: true)
    XCTAssertEqual(fold.visible.map(\.words), [words("left — notes.md"), words("right — notes.md")])
    XCTAssertEqual(fold.visible.map(\.id), conflicts.map { .fileConflict($0.tab) })
    for conflict in conflicts {
      let click = AskClick.bubble(.fileConflict(conflict.tab), .showFile(conflict.tab))
      let plan = AskDispatch.plan(
        click, from: .bubble, live: live, book: fold.book, isWorkspaceSheetUp: false, isConfirmUp: false) { _, _ in nil }
      XCTAssertEqual(plan.steps, [.resignKey, .showWorkspace, .open(.fileTab, .showFile(conflict.tab))])
      let blocked = AskDispatch.plan(
        click, from: .bubble, live: live, book: fold.book, isWorkspaceSheetUp: true, isConfirmUp: false) { _, _ in nil }
      XCTAssertEqual(blocked.steps, [.resignKey, .showWorkspace])
      XCTAssertNotNil(blocked.note)
    }

    guard case .conflict(let leftConflict) = saveResults[0],
      case .reloadedExternal = EditorBufferReconciler().resolve(
        leftConflict, choosing: .reload, for: dirtyBuffers[0]) else {
      return XCTFail("left conflict should resolve by reload")
    }
    let after = sources([conflicts[1]])
    XCTAssertEqual(CorcAskFold.fold(after, book: fold.book, cuedRotations: [], showsAsks: true).visible.map(\.id),
      [.fileConflict(conflicts[1].tab)])
    XCTAssertEqual(AskAnswer.perform(
      .bubble(.fileConflict(conflicts[0].tab), .showFile(conflicts[0].tab)), live: after, book: fold.book).outcome, .changed)
    for (index, url) in urls.enumerated() {
      XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Outside \(index)")
    }
  }
}
