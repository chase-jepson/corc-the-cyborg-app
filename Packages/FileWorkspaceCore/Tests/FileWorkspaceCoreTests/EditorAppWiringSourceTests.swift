import Foundation
import XCTest

/// The App has no test target, so the editor's data-safety wiring is pinned in its source (review-tabs
/// HIGH-1 and L4, 2026-10-01). Each pin names the behavior test the wiring makes real. Line comments
/// are removed first, so a comment can neither trip a pin nor satisfy one.
final class EditorAppWiringSourceTests: XCTestCase {
  private static let filesSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // FileWorkspaceCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // FileWorkspaceCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Files")

  /// `EditorTextViewIdentityTests`: the text view is keyed by workspace AND file, so the same file open
  /// in two projects never shares one (it would show and type into the other project's tab).
  func testTheEditorIsKeyedByWorkspaceAndFile() throws {
    let pane = try Self.code("EditorPaneView.swift")

    XCTAssertTrue(pane.contains(".id(EditorTextViewIdentity(workspace: model, url: buffer.url))"))
    XCTAssertFalse(pane.contains(".id(buffer.url)"), "keyed by the file alone")
  }

  /// `UnsavedChangesTests.testAFailedFileIsNamedInTheProjectWhoseTabItWas`: Save All's failures carry
  /// the project whose tab each was (QA pass 5 B4).
  func testSaveAllFailuresCarryTheirProject() throws {
    let alert = try Self.code("UnsavedChangesAlert.swift")

    XCTAssertTrue(
      alert.contains("workspace.saveAllDirty().map { $0.inProject(workspace.project.url) }"),
      "Save All's failures no longer say whose tab they were")
  }

  /// `EditorRebuildSeedTests` (the model half): a project shown again shows its buffer again before its
  /// text view is rebuilt.
  func testShowingAProjectShowsItsBufferAgain() throws {
    let start = try Self.body(of: "func start()", in: Self.code("FileWorkspaceViewModel.swift"))

    XCTAssertTrue(start.contains("refreshActiveDisplay()"), "start() no longer refreshes the display")
  }

  /// `EditorRebuildSeedTests` (the seed half): a new text view starts through `EditorTextSync.seed`,
  /// never from the display's styled string as is.
  func testANewTextViewStartsThroughTheCheckedSeed() throws {
    let make = try Self.body(of: "func makeNSView(", in: Self.code("CodeEditorView.swift"))

    XCTAssertTrue(make.contains("context.coordinator.sync.seed("), "makeNSView no longer seeds through sync.seed")
    XCTAssertFalse(make.contains("setAttributedString("), "makeNSView sets the text view's text itself")
    XCTAssertFalse(make.contains(".attach("), "makeNSView attaches without seeding")
  }

  /// `EditorIndentationTests` and `EditorIndentKeysTests` (#70, CT-267): Tab, Shift-Tab and Return reach
  /// the editor's text through `EditorIndentKeys` with the file's own style, which the coordinator
  /// decides when the editor opens and when Settings ▸ Editor changes — and the settings reach it.
  func testTheIndentKeysAreWiredToTheSettings() throws {
    let editor = try Self.code("CodeEditorView.swift")
    let commands = try Self.body(of: "func textView(_ textView: NSTextView, doCommandBy", in: editor)
    XCTAssertTrue(commands.contains("EditorIndentKeys.handle(commandSelector, in: textView, style: indentStyle)"))
    XCTAssertTrue(try Self.body(of: "func makeNSView(", in: editor).contains("setIndentation(indentSettings, text: textView.string)"))
    XCTAssertTrue(try Self.body(of: "func updateNSView(", in: editor).contains("setIndentation(indentSettings, text: textView.string)"))
    let decide = try Self.body(of: "func setIndentation(", in: editor)
    XCTAssertTrue(decide.contains("EditorIndentation.style(for: text, settings: settings)"))
    XCTAssertFalse(
      try Self.body(of: "func textDidChange(", in: editor).contains("setIndentation"), "typing re-detects the style")
    let pane = try Self.code("EditorPaneView.swift")
    XCTAssertTrue(pane.contains("indentSettings: indentSettings,"))
    for line in [
      "tabSize: settings.editorTabSize, insertsSpaces: settings.editorInsertSpaces,",
      "detectsIndentation: settings.editorDetectIndentation)",
    ] {
      XCTAssertTrue(pane.contains(line), "the pane no longer passes \(line)")
    }
  }

  /// `EditorFontFamilyTests` (#70, CT-262): the font family reaches the text view, the highlighted text
  /// and the plain text the editor is seeded with.
  func testTheFontFamilyIsWiredToTheEditor() throws {
    let editor = try Self.code("CodeEditorView.swift")
    let make = try Self.body(of: "func makeNSView(", in: editor)
    XCTAssertTrue(make.contains("EditorStyle.font(ofSize: options.fontSize, family: options.fontFamily)"))
    XCTAssertTrue(make.contains("fontFamily: options.fontFamily,"))
    let pane = try Self.code("EditorPaneView.swift")
    XCTAssertTrue(pane.contains("showsLineNumbers: settings.editorShowsLineNumbers, fontFamily: family,"))
    XCTAssertTrue(pane.contains("tabSize: settings.editorTabSize)"))
    XCTAssertTrue(pane.contains(".onChange(of: editorOptions.fontFamily, initial: true)"))
    XCTAssertTrue(pane.contains(".onChange(of: editorOptions.tabSize, initial: true)"))
    XCTAssertTrue(make.contains("tabSize: options.tabSize,"), "the seed no longer carries the tab width")
    XCTAssertTrue(
      try Self.body(of: "func setEditorFontFamily(", in: Self.code("FileWorkspaceViewModel.swift"))
        .contains("display.setFontFamily(family)"))
  }

  /// `UnsavedEditsTerminationHoldTests`: the hold follows every project's unsaved edits — updated when
  /// a workspace's flips, and when a workspace is dropped.
  func testTheTerminationHoldFollowsEveryProjectsUnsavedEdits() throws {
    let model = try Self.code("FileWorkspaceViewModel.swift")
    let changed = try Self.body(of: "static func unsavedEditsChanged()", in: model)

    XCTAssertTrue(model.contains("UnsavedEditsTerminationHold.onProcess()"))
    XCTAssertTrue(changed.contains("terminationHold.update(hasUnsavedEdits: !projectIDsWithUnsavedEdits.isEmpty)"))
    XCTAssertTrue(try Self.body(of: "static func discard(", in: model).contains("unsavedEditsChanged()"))
    XCTAssertTrue(try Self.body(of: "var tabs = EditorTabs()", in: model).contains("unsavedEditsChanged()"))
  }

  /// `RememberedTabsTests` (review-tabs L3): a relaunch's tab list is read off the main thread, plain
  /// files within the size limit only, and joins whatever was opened meanwhile.
  func testARememberedTabListIsReopenedInTheBackground() throws {
    let reopen = try Self.body(of: "private func reopen(", in: Self.code("FileWorkspaceViewModel.swift"))

    XCTAssertTrue(reopen.contains("await remembered.reopenedInBackground()"), "reopened on the main thread")
    XCTAssertFalse(reopen.contains("reopened(with:"), "reopened on the main thread")
    let add = try Self.body(of: "private func addReopened(", in: Self.code("FileWorkspaceViewModel.swift"))
    XCTAssertTrue(add.contains("tabs.addingReopened(reopened)"), "a late list may replace tabs opened meanwhile")
  }

  /// `EditorViewStateTests` (QA pass 6 BUG-2): a new text view gets its file's kept caret, selection and
  /// scroll position back once its text is in, and the keeper stops with the view.
  func testANewTextViewGetsItsFilesViewStateBack() throws {
    let editor = try Self.code("CodeEditorView.swift")
    let make = try Self.body(of: "func makeNSView(", in: editor)
    let seed = try XCTUnwrap(make.range(of: "context.coordinator.sync.seed("))
    let restore = try XCTUnwrap(
      make.range(of: "context.coordinator.viewStateKeeper.restore(viewState, in: textView)"),
      "makeNSView no longer puts the kept state back")
    XCTAssertLessThan(seed.lowerBound, restore.lowerBound, "the state goes back before the text is in")
    XCTAssertTrue(
      try Self.body(of: "static func dismantleNSView(", in: editor).contains("coordinator.viewStateKeeper.finish()"),
      "a torn-down editor keeps reporting")
    XCTAssertTrue(editor.contains("viewStateKeeper = EditorViewStateKeeper(report: onViewStateChange)"))

    let pane = try Self.code("EditorPaneView.swift")
    XCTAssertTrue(pane.contains("viewState: model.viewState(for: buffer.url),"))
    XCTAssertTrue(pane.contains("onViewStateChange: { model.rememberViewState($0, for: buffer.url) },"))
  }

  /// The model keeps each open tab's state, drops a closed tab's, carries a renamed file's along, and
  /// never lets an old jump (Go to Line, a search result) override a rebuilt view's kept caret.
  func testTheModelKeepsEachOpenTabsViewState() throws {
    let model = try Self.code("FileWorkspaceViewModel.swift")
    XCTAssertTrue(
      try Self.body(of: "var tabs = EditorTabs()", in: model)
        .contains("if tabs.urls != oldValue.urls { viewStates = viewStates.keepingOnly(tabs.urls) }"),
      "a closed tab's state is kept")
    let remember = try Self.body(of: "func rememberViewState(", in: model)
    XCTAssertTrue(remember.contains("guard tabs.buffer(for: url) != nil else { return }"), "a closed tab's late report is kept")
    XCTAssertTrue(remember.contains("viewStates = viewStates.remembering(state, for: url)"))
    let move = try Self.body(of: "private func followMove(", in: model)
    let retarget = try XCTUnwrap(move.range(of: "viewStates = viewStates.retargeting(movedFrom: oldURL, to: newURL)"))
    let tabsMoved = try XCTUnwrap(move.range(of: "tabs = moved"))
    XCTAssertLessThan(retarget.lowerBound, tabsMoved.lowerBound, "the tabs' change drops the state before it moves")
    let refresh = try Self.body(of: "func refreshActiveDisplay()", in: model)
    XCTAssertTrue(refresh.contains("editorSelection = nil"), "an old jump overrides the kept caret")
  }

  /// `EditorSaveAskFirstTests`, `EditorSaveAgainTests` (R7, R9, 2026-10-02): ⌘S and the close prompt's
  /// Save ask the save questions, File ▸ Save is off while one waits — and while the close-tab prompt
  /// shows (review-saveas LOW-4: a question would queue behind it) — and each answer saves through the
  /// safe save — Overwrite with the user's consent, Save Here Again through `saveAgain` — while Cancel
  /// writes nothing.
  func testSaveQuestionsAreAskedAndAnsweredThroughTheSafeSave() throws {
    let model = try Self.code("FileWorkspaceViewModel.swift")
    let saving = try Self.code("FileWorkspaceViewModel+Save.swift")
    let save = try Self.body(of: "func save()", in: saving)
    XCTAssertTrue(save.contains("guard let buffer = tabs.active, !isAskingAboutSave, pendingCloseURL == nil else { return }"))
    XCTAssertTrue(save.contains("try saver.save(buffer)"))
    XCTAssertTrue(
      saving.contains(
        "var canSave: Bool { hasOpenTabs && conflict == nil && !isAskingAboutSave && pendingCloseURL == nil }"))
    let result = try Self.body(of: "private func showSaveResult(", in: saving)
    XCTAssertTrue(result.contains("case .mustAsk(let question):\n        ask(question, about: url, closingAfter: closingAfter)"))
    XCTAssertTrue(
      result.contains("case .mustSaveElsewhere(let reason):\n        saveAs(url, closingAfter: closingAfter, because: reason)"))
    XCTAssertTrue(
      try Self.body(of: "func answerClosePrompt(", in: model)
        .contains("case .question(let question): ask(question, about: url, closingAfter: true)"))
    let answer = try Self.body(of: "private func answer(", in: saving)
    XCTAssertTrue(answer.contains("case .cancel: return"))
    XCTAssertTrue(answer.contains("try saver.save(buffer, overwritingReadOnly: true)"))
    XCTAssertTrue(answer.contains("try saver.saveAgain(buffer, within: project.url)"), "Save Here Again not kept to the project")
  }

  /// review-saveux INFO: no tab closes while a save question waits on it. ⌘W, Window ▸ Close Tab and the
  /// tab's × all stop.
  func testNoTabClosesWhileASaveQuestionWaits() throws {
    let model = try Self.code("FileWorkspaceViewModel.swift")
    XCTAssertTrue(model.contains("var canCloseTab: Bool { hasOpenTabs && !isAskingAboutSave }"))
    XCTAssertTrue(try Self.body(of: "func requestClose(", in: model).contains("guard !isAskingAboutSave else { return }"))
    XCTAssertTrue(try Self.code("EditorPaneView.swift").contains(".disabled(!model.canCloseTab)"))
  }

  /// `EditorSaveAgainTests.testSaveAsWritesANewFileAndTheTabFollowsItInPlace`: after Save As the tab
  /// keeps its caret and scroll position. The states move first: the tabs' change drops the state of
  /// every URL no longer open.
  func testSaveAsKeepsTheTabsViewState() throws {
    let write = try Self.body(of: "private func writeSaveAs(", in: Self.code("FileWorkspaceViewModel+Save.swift"))
    XCTAssertTrue(
      write.contains(
        "try tabs.savingAs(\n        url, to: chosen, within: project.url, with: saver, overwritingReadOnly: overwritingReadOnly)"))
    let retarget = try XCTUnwrap(write.range(of: "viewStates = viewStates.retargeting(movedFrom: url, to: chosen)"))
    let tabsMoved = try XCTUnwrap(write.range(of: "tabs = saved"))
    XCTAssertLessThan(retarget.lowerBound, tabsMoved.lowerBound, "the tabs' change drops the state before it moves")
  }

  /// `SaveQuestionTests.testTheSaveAsPanelSaysWhySaveHereAgainCouldNot` (R9; review mutant R9 lived):
  /// the reason's message reaches the Save As panel, so the panel says why it opened.
  func testTheSaveAsPanelShowsWhyItOpened() throws {
    let saveAs = try Self.body(of: "private func saveAs(", in: Self.code("FileWorkspaceViewModel+Save.swift"))
    XCTAssertTrue(saveAs.contains("let message = reason?.panelMessage(for: url)"))
    XCTAssertTrue(saveAs.contains("SaveAsPanel.ask(for: url, startingIn: folder, message: message, in: hostWindow)"))
    let panel = try Self.body(of: "enum SaveAsPanel", in: Self.code("SaveQuestionPrompt.swift"))
    XCTAssertTrue(panel.contains("if let message { panel.message = message }"), "the panel no longer shows the reason")
  }

  /// `EditorSaveAsCommandTests` (R24, 2026-10-02): File ▸ Save As… (⇧⌘S) goes through R9's one Save As —
  /// the panel in the file's folder, the link rules, the refusal of a file open in another tab — for the
  /// active tab, clean or not. It is off with no file open, and while a save question, the Save As panel
  /// or the close-tab prompt shows. The conflict banner leaves it on: Save As never writes the file that
  /// changed on disk. The menu item, off too while any other sheet is up (review-saveas LOW-3), is pinned
  /// in HelpCore's `FileMenuSourceTests`.
  func testFileSaveAsGoesThroughTheSharedSaveAs() throws {
    let saving = try Self.code("FileWorkspaceViewModel+Save.swift")
    XCTAssertTrue(saving.contains("var canSaveAs: Bool { hasOpenTabs && !isAskingAboutSave && pendingCloseURL == nil }"))
    let command = try Self.body(of: "func saveActiveTabAs()", in: saving)
    XCTAssertTrue(command.contains("guard canSaveAs, let url = tabs.active?.url else { return }"))
    XCTAssertTrue(command.contains("saveAs(url, closingAfter: false)"), "File ▸ Save As… left the shared Save As")
    XCTAssertEqual(saving.components(separatedBy: "SaveAsPanel.ask(").count - 1, 1, "a second Save As panel")
  }

  /// `EditorSaveAsCommandTests`, "The tab's own file" (`SaveAsChoice`): the tab's own file chosen in the
  /// Save As panel is saved as ⌘S saves it — the read-only question and the conflict banner — never
  /// replaced without them. review-saveas MED-1: the write is the `else` of that check and the panel's
  /// last step, so no edit can let the own file fall through to Save As (a deleted `return` did, and
  /// overwrote an agent's change under the conflict banner); `writeSaveAs` is called nowhere else.
  func testSaveAsOntoTheTabsOwnFileIsTheUsualSave() throws {
    let saving = try Self.code("FileWorkspaceViewModel+Save.swift")
    let saveAs = try Self.body(of: "private func saveAs(", in: saving)
    let choice = [
      "      if SaveAsChoice.isOwnFile(chosen, ofTabAt: url) {",
      "        guard let buffer = self.tabs.buffer(for: url) else { return }",
      "        self.showSaveResult(for: url, closingAfter: closingAfter) { try self.saver.save(buffer) }",
      "      } else {",
      "        self.writeSaveAs(url, to: chosen, closingAfter: closingAfter, overwritingReadOnly: false)",
      "      }",
      "    }",
      "  }",
    ].joined(separator: "\n")
    XCTAssertTrue(saveAs.hasSuffix(choice), "the own-file check and the write are no longer one if/else, last")
    XCTAssertEqual(saving.components(separatedBy: "writeSaveAs(").count - 1, 3, "writeSaveAs: the panel, Overwrite")
    XCTAssertEqual(saving.components(separatedBy: "tabs.savingAs(").count - 1, 1, "a second Save As write")
  }

  /// `EditorSaveAsCommandTests`, "Another file that is read-only" (review-saveas LOW-2, R7): Save As over
  /// another file that is read-only asks R7's question about THAT file first. Only Overwrite writes it,
  /// with the user's consent; Cancel writes nothing; Save, Save As and Close Tab are off meanwhile.
  func testSaveAsOverAReadOnlyFileAsksFirst() throws {
    let write = try Self.body(of: "private func writeSaveAs(", in: Self.code("FileWorkspaceViewModel+Save.swift"))
    let ask = [
      "      case .mustAsk(let question):",
      "        isAskingAboutSave = true",
      "        SaveQuestionPrompt.ask(question, about: chosen, in: hostWindow) { answer in",
      "          self.isAskingAboutSave = false",
      "          guard answer == .overwrite else { return }",
      "          self.writeSaveAs(url, to: chosen, closingAfter: closingAfter, overwritingReadOnly: true)",
      "        }",
    ].joined(separator: "\n")
    XCTAssertTrue(write.contains(ask), "Save As over a read-only file no longer asks first")
  }

  /// review-saveux round 2: moving the save flow to its own file took `private` off the setters of
  /// `tabs`, `conflict` and `isAskingAboutSave`. Only the view model's own files (FileWorkspaceViewModel*.swift)
  /// may still set them; every other App file goes through its methods.
  func testOnlyTheViewModelsOwnFilesSetItsTabsConflictOrQuestionState() throws {
    let member = try NSRegularExpression(pattern: #"\.(tabs|conflict|isAskingAboutSave)\s*=(?!=)"#)
    let bare = try NSRegularExpression(pattern: #"^\s*(self\.)?(tabs|conflict|isAskingAboutSave)\s*=(?!=)"#, options: .anchorsMatchLines)
    var offenders: [String] = []
    for file in try Self.appSwiftFiles() where !file.lastPathComponent.hasPrefix("FileWorkspaceViewModel") {
      let code = try Self.stripped(String(contentsOf: file, encoding: .utf8))
      let range = NSRange(code.startIndex..., in: code)
      let extendsModel = code.contains("extension FileWorkspaceViewModel")
      if member.firstMatch(in: code, range: range) != nil || (extendsModel && bare.firstMatch(in: code, range: range) != nil) {
        offenders.append(file.lastPathComponent)
      }
    }
    XCTAssertEqual(offenders, [], "sets the view model's tabs, conflict or isAskingAboutSave outside its own files")
  }

  /// `EmptyLastLineClickTests` (QA pass 6 BUG-1): the editor's text view corrects a click on the empty
  /// last line after AppKit has handled it, from where the click was.
  func testAClickOnTheEmptyLastLineIsCorrectedAfterAppKit() throws {
    let down = try Self.body(of: "override func mouseDown(with event: NSEvent)", in: Self.code("CodeEditorView.swift"))
    let point = try XCTUnwrap(down.range(of: "let point = convert(event.locationInWindow, from: nil)"))
    let appKit = try XCTUnwrap(down.range(of: "super.mouseDown(with: event)"), "AppKit no longer handles the click")
    let correct = try XCTUnwrap(
      down.range(of: "EmptyLastLineClick.caret(\n      afterClickAt: point, in: self, clickCount: event.clickCount, modifiers: event.modifierFlags)"),
      "the click is no longer corrected")
    XCTAssertLessThan(point.lowerBound, appKit.lowerBound)
    XCTAssertLessThan(appKit.lowerBound, correct.lowerBound, "corrected before AppKit placed the caret")
    XCTAssertTrue(down.contains("setSelectedRange(NSRange(location: end, length: 0))"))
  }

  /// `EditorViewStateTests` (review L3): every jump goes through the keeper, which scrolls it into view
  /// once the new view has a size and makes it once; the model then marks it made, so a text view built
  /// later never repeats it.
  func testJumpsAreMadeOnceThroughTheKeeper() throws {
    let editor = try Self.code("CodeEditorView.swift")
    let update = try Self.body(of: "func updateNSView(", in: editor)
    XCTAssertTrue(update.contains("if context.coordinator.viewStateKeeper.make(jump), let jump {"))
    XCTAssertTrue(update.contains("onJumpMade(jump.serial)"))
    XCTAssertFalse(editor.contains("scrollRangeToVisible"), "a jump scrolls while its view has no size")
    let pane = try Self.code("EditorPaneView.swift")
    XCTAssertTrue(pane.contains("jump: model.pendingJump,"))
    XCTAssertTrue(pane.contains("onJumpMade: { model.jumpMade($0) },"))
    let model = try Self.code("FileWorkspaceViewModel.swift")
    XCTAssertTrue(
      try Self.body(of: "var pendingJump: EditorJump?", in: model)
        .contains("guard let editorSelection, jumpSerial != madeJumpSerial else { return nil }"),
      "a made jump is handed to the next text view again")
    XCTAssertTrue(try Self.body(of: "func jumpMade(", in: model).contains("madeJumpSerial = serial"))
    XCTAssertTrue(model.contains("didSet { if editorSelection != nil { jumpSerial &+= 1 } }"))
  }

  /// `TextFindTests` (review L4): only the user's own search (a new query, opening the Find bar) selects
  /// the first match. Typing and showing a tab again recompute the matches but keep the caret, and Next
  /// and Previous go on from the caret.
  func testOnlyAUsersSearchMovesTheCaret() throws {
    let model = try Self.code("FileWorkspaceViewModel.swift")
    XCTAssertTrue(model.contains("var findQuery = \"\" { didSet { recomputeFind(selectingFirstMatch: true) } }"))
    XCTAssertTrue(try Self.body(of: "func showFind()", in: model).contains("recomputeFind(selectingFirstMatch: true)"))
    XCTAssertTrue(
      try Self.body(of: "func textDidChange(", in: model).contains("recomputeFind(selectingFirstMatch: false)"),
      "typing with the Find bar open moves the caret onto a match")
    XCTAssertTrue(
      try Self.body(of: "func refreshActiveDisplay()", in: model).contains("recomputeFind(selectingFirstMatch: false)"),
      "showing a tab again moves the caret onto the first match")
    let recompute = try Self.body(of: "private func recomputeFind(selectingFirstMatch: Bool)", in: model)
    XCTAssertTrue(recompute.contains("FindState.find(findQuery, in: text, keepingCaret: activeCaret ?? 0..<0)"))
    XCTAssertEqual(model.components(separatedBy: "recomputeFind(").count - 1, 5, "a new caller of recomputeFind")
    XCTAssertTrue(try Self.body(of: "func findNext()", in: model).contains("findStateAtCaret()?.movingToNext()"))
    XCTAssertTrue(try Self.body(of: "func findPrevious()", in: model).contains("findStateAtCaret()?.movingToPrevious()"))
    XCTAssertTrue(try Self.body(of: "private var activeCaret", in: model).contains("viewStates[$0.url]?.selection.first"))
  }

  /// `EditorEscapeKeyTests` (corc ruling 2026-10-02): Esc in the text closes an open Find bar, from the
  /// text view's delegate (never a window-wide key), and does nothing more when the bar is closed.
  func testEscInTheTextClosesTheFindBarThroughTheDelegate() throws {
    let editor = try Self.code("CodeEditorView.swift")
    XCTAssertTrue(
      try Self.body(of: "func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool", in: editor)
        .contains("EditorEscapeKey.handle(commandSelector, in: textView, closeFindBar: onEscape)"))
    XCTAssertTrue(
      try Self.body(of: "func updateNSView(", in: editor).contains("context.coordinator.onEscape = onEscape"),
      "a rebuilt pane's Esc closure never reaches the coordinator")
    XCTAssertTrue(try Self.code("EditorPaneView.swift").contains("onEscape: { model.escapeInText() }"))
    let escape = try Self.body(of: "func escapeInText() -> Bool", in: Self.code("FileWorkspaceViewModel.swift"))
    XCTAssertTrue(escape.contains("guard isFindPresented else { return false }"))
    XCTAssertTrue(escape.contains("closeFind()"))
  }

  private struct PinError: Error {
    let message: String
  }

  private static func code(_ file: String) throws -> String {
    stripped(try String(contentsOf: filesSources.appendingPathComponent(file), encoding: .utf8))
  }

  /// `source` without its line comments.
  private static func stripped(_ source: String) -> String {
    source.components(separatedBy: "\n").map { line in
      guard let comment = line.range(of: "//") else { return line }
      return String(line[..<comment.lowerBound])
    }.joined(separator: "\n")
  }

  /// Every Swift file under App/Sources.
  private static func appSwiftFiles() throws -> [URL] {
    let sources = filesSources.deletingLastPathComponent()
    guard let walk = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
      throw PinError(message: "App/Sources not found; re-pin this test")
    }
    let files = walk.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    guard files.count > 20 else { throw PinError(message: "too few App sources found; re-pin this test") }
    return files
  }

  /// The braces-balanced body of the first declaration starting with `signature`.
  private static func body(of signature: String, in code: String) throws -> String {
    guard let start = code.range(of: signature), let open = code[start.upperBound...].firstIndex(of: "{") else {
      throw PinError(message: "\(signature) not found; re-pin this test")
    }
    var depth = 0
    var index = open
    while index < code.endIndex {
      switch code[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(code[open...index]) }
      default: break
      }
      index = code.index(after: index)
    }
    return String(code[open...])
  }
}
