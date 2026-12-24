import XCTest

import DocumentCore

@testable import FileWorkspaceCore

/// Quitting (or removing a project from Recents) with unsaved tabs: which tabs are dirty, Save All
/// through the normal fail-closed save, and whether the quit may go ahead. Real files in a temp folder.
final class UnsavedChangesTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("UnsavedChangesTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  // MARK: - Dirty tabs

  func testDirtyURLsListsOnlyTabsWithUnsavedEditsInTabOrder() throws {
    let tabs = try EditorTabs()
      .opening(edited("a.txt", "A", to: "A edited"))
      .opening(EditorBuffer.open(url: writeFile("b.txt", "B")))
      .opening(edited("c.txt", "C", to: "C edited"))

    XCTAssertEqual(tabs.dirtyURLs.map(\.lastPathComponent), ["a.txt", "c.txt"])
  }

  // MARK: - Closing one tab

  /// ⌘W and Window ▸ Close Tab closed a dirty tab with no question; every path now asks this first.
  func testClosingADirtyTabAsksFirstAndACleanOneClosesAtOnce() throws {
    let dirty = try edited("a.txt", "A", to: "A edited")
    let clean = try EditorBuffer.open(url: writeFile("b.txt", "B"))
    let tabs = EditorTabs().opening(dirty).opening(clean)

    XCTAssertEqual(tabs.closeRequest(for: dirty.url), .confirmDiscard)
    XCTAssertEqual(tabs.closeRequest(for: clean.url), .close)
    XCTAssertEqual(tabs.closeRequest(for: tempDir.appendingPathComponent("c.txt")), .notOpen)
  }

  // MARK: - Save and close one tab (the close-tab prompt's Save)

  func testSavingAndClosingWritesTheFileThenClosesTheTab() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    let b = try EditorBuffer.open(url: writeFile("b.txt", "B"))
    let tabs = EditorTabs().opening(b).opening(a)

    let (closed, failure) = tabs.savingAndClosing(a.url, with: EditorBufferSaver())

    XCTAssertNil(failure)
    XCTAssertEqual(try contents("a.txt"), "A edited")
    XCTAssertEqual(closed.urls, [b.url])
    XCTAssertEqual(closed.activeURL, b.url)
  }

  func testSavingAndClosingWorksOnATabThatIsNotTheActiveOne() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    let b = try EditorBuffer.open(url: writeFile("b.txt", "B"))
    let tabs = EditorTabs().opening(a).opening(b)

    let (closed, failure) = tabs.savingAndClosing(a.url, with: EditorBufferSaver())

    XCTAssertNil(failure)
    XCTAssertEqual(try contents("a.txt"), "A edited")
    XCTAssertEqual(closed.urls, [b.url])
    XCTAssertEqual(closed.activeURL, b.url, "closing a background tab keeps the active one")
  }

  func testSavingAndClosingKeepsATabWhoseFileChangedOnDisk() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    try Data("A changed elsewhere".utf8).write(to: a.url)
    let tabs = EditorTabs().opening(a)

    let (kept, failure) = tabs.savingAndClosing(a.url, with: EditorBufferSaver())

    guard case .conflict = failure?.reason else { return XCTFail("a conflict, got \(String(describing: failure))") }
    XCTAssertEqual(failure?.url, a.url)
    XCTAssertEqual(kept, tabs, "the tab stays open with its edits")
    XCTAssertTrue(kept.isDirty(a.url))
    XCTAssertEqual(try contents("a.txt"), "A changed elsewhere", "nothing was written over the other writer")
  }

  func testSavingAndClosingKeepsTheTabWhenTheSaveThrows() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    try replaceWithFolder(a.url)
    let tabs = EditorTabs().opening(a)

    let (kept, failure) = tabs.savingAndClosing(a.url, with: EditorBufferSaver())

    guard case .error(let message) = failure?.reason else { return XCTFail("an error, got \(String(describing: failure))") }
    XCTAssertFalse(message.isEmpty)
    XCTAssertEqual(kept, tabs, "the tab stays open with its edits")
    XCTAssertTrue(kept.isDirty(a.url))
  }

  /// R7 and R9 (2026-10-02): the prompt's Save on a read-only or gone file asks first; until the answer,
  /// the tab stays open with its edits and nothing is written.
  func testSavingAndClosingAReadOnlyOrGoneFileKeepsTheTabAndAsks() throws {
    let readOnly = try edited("a.txt", "A", to: "A edited")
    XCTAssertEqual(chmod(readOnly.url.path, 0o444), 0)
    let gone = try edited("b.txt", "B", to: "B edited")
    try FileManager.default.removeItem(at: gone.url)
    let tabs = EditorTabs().opening(readOnly).opening(gone)

    let (keptReadOnly, readOnlyFailure) = tabs.savingAndClosing(readOnly.url, with: EditorBufferSaver())
    let (keptGone, goneFailure) = tabs.savingAndClosing(gone.url, with: EditorBufferSaver())

    XCTAssertEqual(readOnlyFailure?.reason, .question(.readOnly))
    XCTAssertEqual(goneFailure?.reason, .question(.missing(isFolderThere: true)))
    XCTAssertEqual(keptReadOnly, tabs)
    XCTAssertEqual(keptGone, tabs)
    XCTAssertEqual(try contents("a.txt"), "A")
    XCTAssertFalse(FileManager.default.fileExists(atPath: gone.url.path))
  }

  /// Nothing to save (e.g. ⌘S ran while the prompt was up): the tab closes and the disk is left alone.
  func testSavingAndClosingATabWithNoUnsavedEditsClosesItWithoutWriting() throws {
    let a = try EditorBuffer.open(url: writeFile("a.txt", "A"))
    try Data("A changed elsewhere".utf8).write(to: a.url)

    let (closed, failure) = EditorTabs().opening(a).savingAndClosing(a.url, with: EditorBufferSaver())

    XCTAssertNil(failure)
    XCTAssertTrue(closed.isEmpty)
    XCTAssertEqual(try contents("a.txt"), "A changed elsewhere")
  }

  // MARK: - The close-tab prompt: Save, Don't Save, Cancel

  func testCancelNeverClosesTheTabAndWritesNothing() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    let tabs = EditorTabs().opening(a)

    let (after, outcome) = tabs.answeringClosePrompt(for: a.url, .cancel, saver: EditorBufferSaver())

    XCTAssertEqual(outcome, .keptOpen(failure: nil))
    XCTAssertEqual(after, tabs)
    XCTAssertTrue(after.isDirty(a.url))
    XCTAssertEqual(try contents("a.txt"), "A")
  }

  func testDontSaveClosesTheTabAndWritesNothing() throws {
    let a = try edited("a.txt", "A", to: "A edited")

    let (after, outcome) = EditorTabs().opening(a).answeringClosePrompt(
      for: a.url, .dontSave, saver: EditorBufferSaver())

    XCTAssertEqual(outcome, .closed)
    XCTAssertTrue(after.isEmpty)
    XCTAssertEqual(try contents("a.txt"), "A")
  }

  func testSaveClosesTheTabOnlyWhenTheFileWasWritten() throws {
    let saved = try edited("a.txt", "A", to: "A edited")
    let refused = try edited("b.txt", "B", to: "B edited")
    try Data("B changed elsewhere".utf8).write(to: refused.url)
    let tabs = EditorTabs().opening(saved).opening(refused)

    let (afterSave, savedOutcome) = tabs.answeringClosePrompt(for: saved.url, .save, saver: EditorBufferSaver())
    let (afterRefusal, refusedOutcome) = tabs.answeringClosePrompt(
      for: refused.url, .save, saver: EditorBufferSaver())

    XCTAssertEqual(savedOutcome, .closed)
    XCTAssertEqual(afterSave.urls, [refused.url])
    XCTAssertEqual(try contents("a.txt"), "A edited")
    guard case .keptOpen(let failure?) = refusedOutcome, case .conflict = failure.reason else {
      return XCTFail("kept open with a conflict, got \(refusedOutcome)")
    }
    XCTAssertEqual(afterRefusal, tabs)
    XCTAssertEqual(try contents("b.txt"), "B changed elsewhere")
  }

  /// Review 2026-10-01 (E1): the alert answers with a button's position, so the order is the answer.
  /// Reordered, Cancel (or Esc) would silently mean Don't Save and drop the tab's edits.
  func testTheClosePromptButtonsAreSaveThenDontSaveThenCancel() {
    let buttons = TabCloseChoice.promptButtons

    XCTAssertEqual(buttons.map(\.title), ["Save", "Don’t Save", "Cancel"])
    XCTAssertEqual(buttons.map(\.key), [.returnKey, .commandD, .escape])
    XCTAssertEqual(buttons.map(\.choice), [.save, .dontSave, .cancel])
  }

  func testEachButtonPositionGivesItsAnswerAndAnyOtherIsCancel() {
    XCTAssertEqual(TabCloseChoice.forButton(at: 0), .save)
    XCTAssertEqual(TabCloseChoice.forButton(at: 1), .dontSave)
    XCTAssertEqual(TabCloseChoice.forButton(at: 2), .cancel)
    XCTAssertEqual(TabCloseChoice.forButton(at: 3), .cancel)
    XCTAssertEqual(TabCloseChoice.forButton(at: -1), .cancel)
  }

  func testTheClosePromptNamesTheFile() {
    XCTAssertEqual(
      UnsavedChangesText.closeTabQuestion(for: URL(fileURLWithPath: "/p/Sources/a.swift")),
      "Do you want to save the changes to “a.swift”?")
    XCTAssertEqual(UnsavedChangesText.changesLostNote, "If you don’t save, your changes will be lost.")
  }

  // MARK: - Save All

  func testSaveAllWritesEveryDirtyTabAndMarksItClean() throws {
    let tabs = try EditorTabs()
      .opening(edited("a.txt", "A", to: "A edited"))
      .opening(edited("b.txt", "B", to: "B edited"))

    let (saved, failures) = tabs.savingAllDirty(with: EditorBufferSaver())

    XCTAssertEqual(failures, [])
    XCTAssertEqual(try contents("a.txt"), "A edited")
    XCTAssertEqual(try contents("b.txt"), "B edited")
    XCTAssertEqual(saved.dirtyURLs, [])
  }

  func testSaveAllRefusesAFileChangedOnDiskAndStillSavesTheOthers() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    let b = try edited("b.txt", "B", to: "B edited")
    try Data("A changed elsewhere".utf8).write(to: a.url)
    let tabs = EditorTabs().opening(a).opening(b)

    let (saved, failures) = tabs.savingAllDirty(with: EditorBufferSaver())

    XCTAssertEqual(failures.map(\.url), [a.url])
    guard case .conflict = failures.first?.reason else { return XCTFail("a conflict, got \(failures)") }
    XCTAssertEqual(try contents("a.txt"), "A changed elsewhere", "the other writer's bytes are kept")
    XCTAssertEqual(try contents("b.txt"), "B edited")
    XCTAssertEqual(saved.dirtyURLs, [a.url], "the refused edit is still in its tab")
  }

  func testSaveAllReportsASaveThatThrows() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    try replaceWithFolder(a.url)

    let (saved, failures) = EditorTabs().opening(a).savingAllDirty(with: EditorBufferSaver())

    XCTAssertEqual(failures.map(\.url), [a.url])
    guard case .error(let message) = failures.first?.reason else { return XCTFail("an error, got \(failures)") }
    XCTAssertFalse(message.isEmpty)
    XCTAssertEqual(saved.dirtyURLs, [a.url])
  }

  /// Save All never answers a save question for the user: the file is reported, and its edits stay.
  func testSaveAllReportsAGoneFileAsAQuestionAndKeepsItsEdits() throws {
    let a = try edited("a.txt", "A", to: "A edited")
    try FileManager.default.removeItem(at: a.url)

    let (saved, failures) = EditorTabs().opening(a).savingAllDirty(with: EditorBufferSaver())

    XCTAssertEqual(failures.map(\.reason), [.question(.missing(isFolderThere: true))])
    XCTAssertEqual(saved.dirtyURLs, [a.url])
    XCTAssertFalse(FileManager.default.fileExists(atPath: a.url.path), "not put back without asking")
  }

  // MARK: - Resolution

  func testCancelStaysOpenWithoutSaving() {
    var saveAllRan = false
    let resolution = UnsavedChangesResolution.resolve(.cancel) { saveAllRan = true; return [] }
    XCTAssertEqual(resolution, .stayOpen(failures: []))
    XCTAssertFalse(saveAllRan)
  }

  func testDontSaveProceedsWithoutSaving() {
    var saveAllRan = false
    let resolution = UnsavedChangesResolution.resolve(.dontSave) { saveAllRan = true; return [] }
    XCTAssertEqual(resolution, .proceed)
    XCTAssertFalse(saveAllRan)
  }

  func testSaveAllProceedsOnlyWhenEverySaveSucceeded() {
    let failure = UnsavedSaveFailure(url: URL(fileURLWithPath: "/p/a.txt"), reason: .error("read-only"))
    XCTAssertEqual(UnsavedChangesResolution.resolve(.saveAll) { [] }, .proceed)
    XCTAssertEqual(UnsavedChangesResolution.resolve(.saveAll) { [failure] }, .stayOpen(failures: [failure]))
  }

  // MARK: - Text

  func testQuestionAndDetailsNameTheFilesByTheirPathInTheProject() {
    let root = URL(fileURLWithPath: "/p", isDirectory: true)
    let one = [UnsavedFile(url: URL(fileURLWithPath: "/p/Sources/a.swift"), projectRoot: root)]
    let two = one + [UnsavedFile(url: URL(fileURLWithPath: "/elsewhere/b.md"), projectRoot: root)]

    XCTAssertEqual(
      UnsavedChangesText.question(for: one, action: .quit),
      "Do you want to save the changes to “a.swift” before quitting?")
    XCTAssertEqual(
      UnsavedChangesText.question(for: two, action: .quit),
      "Do you want to save the changes to 2 files before quitting?")
    XCTAssertEqual(UnsavedChangesText.failureTitle(for: .quit), "Corc did not quit.")
    XCTAssertEqual(
      UnsavedChangesText.details(for: two),
      "• Sources/a.swift\n• b.md\n\nIf you don’t save, your changes will be lost.")
  }

  /// Remove from Recents (and Clear Recent Projects) drops the project's remembered tabs, so it asks
  /// first, naming the project — or how many.
  func testRemovingFromRecentsNamesTheProjectOrCountsThem() {
    let p = URL(fileURLWithPath: "/w/p", isDirectory: true)
    let q = URL(fileURLWithPath: "/w/q", isDirectory: true)
    let inP = [
      UnsavedFile(url: URL(fileURLWithPath: "/w/p/a.swift"), projectRoot: p),
      UnsavedFile(url: URL(fileURLWithPath: "/w/p/b.swift"), projectRoot: p),
    ]
    let inPAndQ = inP + [UnsavedFile(url: URL(fileURLWithPath: "/w/q/c.swift"), projectRoot: q)]

    XCTAssertEqual(
      UnsavedChangesText.question(for: inP, action: .removeFromRecents),
      "Do you want to save the changes to 2 files before removing “p” from Recents?")
    XCTAssertEqual(
      UnsavedChangesText.question(for: inPAndQ, action: .removeFromRecents),
      "Do you want to save the changes to 3 files before removing 2 projects from Recents?")
    XCTAssertEqual(UnsavedChangesText.failureTitle(for: .removeFromRecents), "Nothing was removed from Recents.")
  }

  /// Quit asks about every project's tabs: a file list that spans projects says which project each is in.
  func testFilesFromMoreThanOneProjectAreNamedWithTheirProject() {
    let p = URL(fileURLWithPath: "/w/p", isDirectory: true)
    let q = URL(fileURLWithPath: "/w/q", isDirectory: true)
    let files = [
      UnsavedFile(url: URL(fileURLWithPath: "/w/p/Sources/a.swift"), projectRoot: p),
      UnsavedFile(url: URL(fileURLWithPath: "/w/q/README.md"), projectRoot: q),
    ]
    let failures = [
      UnsavedSaveFailure(url: URL(fileURLWithPath: "/w/q/README.md"), reason: .error("The folder is gone."))
    ]

    XCTAssertEqual(
      UnsavedChangesText.details(for: files),
      "p:\n• Sources/a.swift\nq:\n• README.md\n\nIf you don’t save, your changes will be lost.")
    XCTAssertEqual(
      UnsavedChangesText.failureDetails(failures, projectRoots: [p, q]),
      "This file was not saved:\n• q — README.md could not be saved: The folder is gone.")
  }

  /// ⟲ QA pass 5 B4: the same file open in two nested projects (qa5 and qa5/repo), with the unsaved tab
  /// in qa5. Quit's "did not quit" alert said "repo — notes.txt", naming the closer project, so the
  /// tab was looked for in the wrong one. It names the project whose tab it was.
  func testAFailedFileIsNamedInTheProjectWhoseTabItWas() {
    let outer = URL(fileURLWithPath: "/w/qa5", isDirectory: true)
    let inner = URL(fileURLWithPath: "/w/qa5/repo", isDirectory: true)
    let notes = URL(fileURLWithPath: "/w/qa5/repo/notes.txt")
    let failed = UnsavedSaveFailure(url: notes, reason: .error("The folder is gone."))

    XCTAssertEqual(
      UnsavedChangesText.failureDetails([failed.inProject(outer)], projectRoots: [outer, inner]),
      "This file was not saved:\n• qa5 — repo/notes.txt could not be saved: The folder is gone.")
    XCTAssertEqual(
      UnsavedChangesText.failureDetails([failed.inProject(outer), failed.inProject(inner)], projectRoots: [outer, inner]),
      "These files were not saved:\n• qa5 — repo/notes.txt could not be saved: The folder is gone.\n"
        + "• repo — notes.txt could not be saved: The folder is gone.")
    XCTAssertEqual(
      UnsavedChangesText.failureDetails([failed.inProject(outer)], projectRoots: [outer]),
      "This file was not saved:\n• repo/notes.txt could not be saved: The folder is gone.",
      "one project: no project name")
  }

  /// QA pass 5 B4 (T11): the Worktrees refusal names the project whose tab holds the edits, nested
  /// projects included.
  func testTheWorktreesRefusalNamesTheProjectWhoseTabItIs() {
    let outer = URL(fileURLWithPath: "/w/qa5", isDirectory: true)
    let held = UnsavedFile(url: URL(fileURLWithPath: "/w/qa5/repo/notes.txt"), projectRoot: outer)

    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: [held], pointingIn: []),
      "“repo/notes.txt” in project “qa5” has unsaved changes in the editor. It is inside this copy, so nothing "
        + "was removed. Save or close its tab first.")
  }

  /// ⟲ QA pass 5 B5: the Worktrees row said "Ready to remove." while a tab's unsaved edits blocked the
  /// removal. The row says which project and file hold it, before Remove is pressed.
  func testTheWorktreesRowSaysWhichUnsavedTabsHoldTheCopy() {
    let p = URL(fileURLWithPath: "/w/qa5", isDirectory: true)
    let q = URL(fileURLWithPath: "/w/repo", isDirectory: true)
    func file(_ name: String, in root: URL) -> UnsavedFile {
      UnsavedFile(url: root.appendingPathComponent(name), projectRoot: root)
    }

    XCTAssertEqual(
      UnsavedChangesText.copyRowBlock([file("link-readme.md", in: p)]),
      "Has unsaved edits in “qa5”: “link-readme.md”. Save or close its tab to remove this copy.")
    XCTAssertEqual(
      UnsavedChangesText.copyRowBlock(["a.swift", "b.md", "c.md", "d.md"].map { file($0, in: p) }),
      "Has unsaved edits in “qa5”: “a.swift”, “b.md”, “c.md” and 1 more. Save or close their tabs to remove this copy.")
    XCTAssertEqual(
      UnsavedChangesText.copyRowBlock([file("a.swift", in: p), file("notes.txt", in: q)]),
      "Has unsaved edits: “a.swift” in “qa5” and “notes.txt” in “repo”. Save or close their tabs to remove this copy.")
  }

  /// ⟲ The Worktrees refusal names the project and the file, so the tab can be found.
  func testTheWorktreesRefusalNamesTheProjectAndTheFile() {
    let root = URL(fileURLWithPath: "/w/copy", isDirectory: true)
    let one = [UnsavedFile(url: URL(fileURLWithPath: "/w/copy/Sources/a.swift"), projectRoot: root)]
    let two = one + [UnsavedFile(url: URL(fileURLWithPath: "/w/copy/b.md"), projectRoot: root)]

    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: one, pointingIn: []),
      "“Sources/a.swift” in project “copy” has unsaved changes in the editor. It is inside this copy, so "
        + "nothing was removed. Save or close its tab first.")
    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: two, pointingIn: []),
      "2 files in project “copy” have unsaved changes in the editor: “Sources/a.swift” and “b.md”. They are "
        + "inside this copy, so nothing was removed. Save or close their tabs first.")
  }

  /// ⟲ Past 3 files the rest are counted; across projects each file says its project, and the count
  /// names the projects of the files it does not list.
  func testTheWorktreesRefusalListsThreeFilesWithTheirProjects() {
    let p = URL(fileURLWithPath: "/w/p", isDirectory: true)
    let q = URL(fileURLWithPath: "/w/q", isDirectory: true)
    let r = URL(fileURLWithPath: "/w/r", isDirectory: true)
    func file(_ name: String, in root: URL) -> UnsavedFile {
      UnsavedFile(url: root.appendingPathComponent(name), projectRoot: root)
    }
    let onlyP = ["a.swift", "b.swift", "c.swift", "d.swift", "e.swift"].map { file($0, in: p) }
    let spread = [file("a.swift", in: p), file("b.md", in: p), file("c.md", in: q), file("d.md", in: q),
      file("e.md", in: r)]

    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: onlyP, pointingIn: []),
      "5 files in project “p” have unsaved changes in the editor: “a.swift”, “b.swift”, “c.swift” and 2 more. "
        + "They are inside this copy, so nothing was removed. Save or close their tabs first.")
    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: spread, pointingIn: []),
      "5 files have unsaved changes in the editor: “a.swift” in “p”, “b.md” in “p”, “c.md” in “q” and 2 more "
        + "in “q” and “r”. They are inside this copy, so nothing was removed. Save or close their tabs first.")
    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: Array(spread.prefix(3)), pointingIn: []),
      "3 files have unsaved changes in the editor: “a.swift” in “p”, “b.md” in “p” and “c.md” in “q”. They are "
        + "inside this copy, so nothing was removed. Save or close their tabs first.")
  }

  /// ⟲ A link outside the copy that points in is never called inside it.
  func testTheWorktreesRefusalSaysALinkOutsidePointsIn() {
    let p = URL(fileURLWithPath: "/w/p", isDirectory: true)
    let link = UnsavedFile(url: URL(fileURLWithPath: "/w/p/shared.swift"), projectRoot: p)
    let inner = UnsavedFile(url: URL(fileURLWithPath: "/w/p/a.swift"), projectRoot: p)

    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: [], pointingIn: [link]),
      "“shared.swift” in project “p” has unsaved changes in the editor. It points into this copy, so nothing "
        + "was removed. Save or close its tab first.")
    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: [], pointingIn: [link, inner]),
      "2 files in project “p” have unsaved changes in the editor: “shared.swift” and “a.swift”. They point "
        + "into this copy, so nothing was removed. Save or close their tabs first.")
    XCTAssertEqual(
      UnsavedChangesText.copyRemovalRefusal(inside: [inner], pointingIn: [link]),
      "2 files in project “p” have unsaved changes in the editor: “a.swift” and “shared.swift”. They are "
        + "inside this copy or point into it, so nothing was removed. Save or close their tabs first.")
  }

  /// review-tabs L6: past the 8 listed files, every project is still named, with what is not listed.
  func testPastTheListLimitEveryProjectIsStillNamed() {
    let roots = ["p", "q", "r"].map { URL(fileURLWithPath: "/w/\($0)", isDirectory: true) }
    func files(_ count: Int, in root: URL) -> [UnsavedFile] {
      (1...count).map { UnsavedFile(url: root.appendingPathComponent("f\($0).txt"), projectRoot: root) }
    }
    let all = files(6, in: roots[0]) + files(4, in: roots[1]) + files(2, in: roots[2])

    XCTAssertEqual(
      UnsavedChangesText.details(for: all),
      """
      p:
      • f1.txt
      • f2.txt
      • f3.txt
      • f4.txt
      • f5.txt
      • f6.txt
      q:
      • f1.txt
      • f2.txt
      • and 2 more
      r: 2 files

      If you don’t save, your changes will be lost.
      """)
  }

  // MARK: - The quit prompt's buttons

  /// The alert answers with a button's position, so the order is the answer: reordered, Cancel (or
  /// Esc) at quit would mean Don't Save and drop every project's unsaved edits.
  func testTheQuitPromptButtonsAreSaveAllThenDontSaveThenCancel() {
    let buttons = UnsavedChangesChoice.promptButtons

    XCTAssertEqual(buttons.map(\.title), ["Save All", "Don’t Save", "Cancel"])
    XCTAssertEqual(buttons.map(\.key), [.returnKey, .commandD, .escape])
    XCTAssertEqual(buttons.map(\.choice), [.saveAll, .dontSave, .cancel])
  }

  func testEachQuitButtonPositionGivesItsAnswerAndAnyOtherIsCancel() {
    XCTAssertEqual(UnsavedChangesChoice.forButton(at: 0), .saveAll)
    XCTAssertEqual(UnsavedChangesChoice.forButton(at: 1), .dontSave)
    XCTAssertEqual(UnsavedChangesChoice.forButton(at: 2), .cancel)
    XCTAssertEqual(UnsavedChangesChoice.forButton(at: 3), .cancel)
    XCTAssertEqual(UnsavedChangesChoice.forButton(at: -1), .cancel)
  }

  func testFailureDetailsSayWhyEachFileWasNotSaved() throws {
    let root = URL(fileURLWithPath: "/p", isDirectory: true)
    let changedElsewhere = try edited("a.txt", "A", to: "A edited")
    try Data("A changed elsewhere".utf8).write(to: changedElsewhere.url)
    guard case .conflict(let conflict) = try EditorBufferSaver().save(changedElsewhere) else {
      return XCTFail("expected a conflict")
    }
    let failures = [
      UnsavedSaveFailure(url: URL(fileURLWithPath: "/p/a.txt"), reason: .conflict(conflict)),
      UnsavedSaveFailure(url: URL(fileURLWithPath: "/p/b.txt"), reason: .error("The folder is gone.")),
      UnsavedSaveFailure(url: URL(fileURLWithPath: "/p/c.txt"), reason: .question(.readOnly)),
      UnsavedSaveFailure(url: URL(fileURLWithPath: "/p/d.txt"), reason: .question(.missing(isFolderThere: false))),
    ]

    XCTAssertEqual(
      UnsavedChangesText.failureDetails(failures, projectRoots: [root]),
      """
      These files were not saved:
      • a.txt changed on disk since you opened it, so it was not overwritten. Save it from the editor to reconcile.
      • b.txt could not be saved: The folder is gone.
      • c.txt is read-only, so it was not overwritten. Save it from the editor to choose.
      • d.txt is no longer in its folder. Save it from the editor to put it back or save it elsewhere.
      """)
  }

  // MARK: - Fixture

  private func writeFile(_ name: String, _ text: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func edited(_ name: String, _ original: String, to text: String) throws -> EditorBuffer {
    let buffer = try EditorBuffer.open(url: writeFile(name, original))
    return try buffer.replacingFullText(from: buffer.url, with: text).get()
  }

  /// A folder where the file was: its save reads a folder, and throws.
  private func replaceWithFolder(_ url: URL) throws {
    try FileManager.default.removeItem(at: url)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  private func contents(_ name: String) throws -> String {
    String(decoding: try Data(contentsOf: tempDir.appendingPathComponent(name)), as: UTF8.self)
  }
}
