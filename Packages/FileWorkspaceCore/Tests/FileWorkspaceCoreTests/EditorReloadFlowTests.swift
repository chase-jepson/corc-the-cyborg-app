import AppKit
import DocumentCore
import XCTest

@testable import FileWorkspaceCore

/// Stands in for `FileWorkspaceViewModel` + `CodeEditorView`. The display side is the real
/// `EditorDisplay` the model owns (with highlights held until a test delivers them); the text view is
/// real and fed through `EditorTextSync`, as `CodeEditorView` does. What is mirrored is only the
/// model's short glue — each method names the model method it copies — so the App wiring itself still
/// needs a headed check.
@MainActor
private final class EditorFlowHarness: NSObject, NSTextViewDelegate {
  let url: URL
  let window: NSWindow
  let textView: CompositionTrackingTextView
  let highlights: ManualHighlightScheduler
  let display: EditorDisplay
  private(set) var tabs = EditorTabs() {
    didSet { display.tabsChanged(tabs) }
  }
  private(set) var conflict: Conflict?
  private var sync: EditorTextSync!

  /// `onHighlightRequest` runs as each highlight request reaches the (held) scheduler.
  init(opening url: URL, onHighlightRequest: @escaping @Sendable () -> Void = {}) throws {
    self.url = url
    highlights = ManualHighlightScheduler(onRequest: onHighlightRequest)
    display = EditorDisplay(
      highlights: EditorHighlightController(
        scheduler: highlights, style: EditorStyle(appearance: .light)))
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 500, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    textView = CompositionTrackingTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    super.init()
    sync = EditorTextSync { [unowned self] text, generation in
      textDidChange(text, generation: generation)
    }
    // FileWorkspaceViewModel.open (`didSet` doesn't run inside init, so call it here).
    tabs = tabs.opening(try EditorBuffer.open(url: url))
    display.tabsChanged(tabs)
    display.refresh()
    // CodeEditorView.makeNSView
    textView.isRichText = false
    textView.allowsUndo = true
    textView.font = EditorStyle.font(ofSize: EditorStyle.defaultFontSize)
    textView.textColor = .textColor
    textView.delegate = self
    textView.textStorage?.setAttributedString(display.attributedText ?? NSAttributedString())
    sync.attach(to: textView, contentGeneration: display.contentGeneration)
    window.contentView?.addSubview(textView)
    window.makeFirstResponder(textView)
  }

  var activeText: String? {
    tabs.active.map { String(decoding: $0.snapshot.source, as: UTF8.self) }
  }

  var undoManager: UndoManager { sync.undoManager }

  /// FileWorkspaceViewModel.textDidChange
  private func textDidChange(_ text: String, generation: Int) {
    guard display.acceptsReport(text, from: url, generation: generation) else { return }
    let updated = tabs.applyingEdit(from: url, text: text)
    guard updated != tabs else { return }
    tabs = updated
    display.highlight()
  }

  /// CodeEditorView.updateNSView, as SwiftUI calls it after the model changed.
  func render() {
    sync.update(
      display.attributedText ?? NSAttributedString(), contentGeneration: display.contentGeneration,
      expectedText: display.expectedScreenText, in: textView)
  }

  /// Keystrokes at `offset`, one key event at a time, each followed by a render.
  func type(_ text: String, at offset: Int, rendering: Bool = true) {
    textView.setSelectedRange(NSRange(location: offset, length: 0))
    for character in text {
      textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
      RunLoop.current.run(mode: .default, before: .distantPast)
      if rendering { render() }
    }
  }

  /// FileWorkspaceViewModel.save
  func save() throws -> EditorSaveResult {
    let result = try EditorBufferSaver().save(try XCTUnwrap(tabs.active))
    switch result {
    case .saved(let saved): tabs = tabs.replacing(saved)
    case .conflict(let refused): conflict = refused
    case .mustAsk, .mustSaveElsewhere: break
    }
    return result
  }

  /// FileWorkspaceViewModel.resolveConflict. Leaves the render to the caller, as SwiftUI renders
  /// later.
  func resolveConflict(choosing choice: ReconciliationChoice) throws {
    let conflict = try XCTUnwrap(self.conflict)
    switch EditorBufferReconciler().resolve(conflict, choosing: choice, for: try XCTUnwrap(tabs.active)) {
    case .reloadedExternal(let buffer), .merged(let buffer, _):
      self.conflict = nil
      tabs = tabs.replacing(buffer)
      display.refresh()
    case .readyToOverwrite(let buffer):
      self.conflict = nil
      tabs = tabs.replacing(buffer)
      _ = try save()
    case .diskUnreadable, .mergeRefusedInvalidUTF8:
      break
    }
  }

  /// FileWorkspaceViewModel.followDisk, with the reads `DiskFollower` would hand it.
  func followDisk(changed paths: [URL]) {
    let picked = tabs.followCandidates(touchedBy: paths)
    let bytes = DiskReader.read(picked.map(\.url), known: [:]).bytes
    var reads: [FollowCandidate: [UInt8]] = [:]
    for candidate in picked { reads[candidate] = bytes[candidate.url] }
    let followed = tabs.followingDisk(reads: reads)
    guard followed != tabs else { return }
    let activeReloaded = followed.active != tabs.active
    tabs = followed
    if activeReloaded { display.refresh() }
  }

  /// Settings ▸ Editor ▸ Font size: FileWorkspaceViewModel.setEditorFontSize, then CodeEditorView's
  /// options update (`EditorViewOptions` sets the text view's font).
  func setFontSize(_ size: CGFloat) {
    display.setFontSize(size)
    textView.font = EditorStyle.font(ofSize: size)
  }

  func close() {
    window.close()
  }

  func textDidChange(_ notification: Notification) {
    sync.textDidChange(in: textView)
  }

  func undoManager(for view: NSTextView) -> UndoManager? {
    sync.undoManager
  }
}

@MainActor
final class EditorReloadFlowTests: XCTestCase {
  private var tempDir: URL!
  private var harness: EditorFlowHarness?

  override func setUp() async throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorReloadFlowTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    harness?.close()
    harness = nil
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func open(
    _ text: String, onHighlightRequest: @escaping @Sendable () -> Void = {}
  ) throws -> EditorFlowHarness {
    let url = tempDir.appendingPathComponent("README.md")
    try Data(text.utf8).write(to: url)
    let opened = try EditorFlowHarness(opening: url, onHighlightRequest: onHighlightRequest)
    harness = opened
    return opened
  }

  private func disk(_ harness: EditorFlowHarness) throws -> String {
    String(decoding: try Data(contentsOf: harness.url), as: UTF8.self)
  }

  private func conflictOnSave(_ harness: EditorFlowHarness) throws {
    guard case .conflict = try harness.save() else {
      throw XCTSkip("setup did not produce a conflict")
    }
  }

  /// The headed repro: LOCAL typed, an agent appends EXTERNAL, ⌘S → Reload From Disk, type X, ⌘S.
  /// The disk must end as EXTERNAL plus X — never LOCAL plus X.
  func testReloadFromDiskShowsTheDiskTextAndTypingBuildsOnIt() throws {
    let editor = try open("# proj-a\n")
    editor.type("LOCAL ", at: 0)
    try Data("# proj-a\nEXTERNAL change by an agent\n".utf8).write(to: editor.url)

    try conflictOnSave(editor)
    try editor.resolveConflict(choosing: .reload)
    editor.render()

    XCTAssertEqual(editor.textView.string, "# proj-a\nEXTERNAL change by an agent\n")
    editor.type("X", at: 0)
    XCTAssertEqual(editor.activeText, "X# proj-a\nEXTERNAL change by an agent\n")
    guard case .saved = try editor.save() else { return XCTFail("the save after a reload is clean") }
    XCTAssertEqual(try disk(editor), "X# proj-a\nEXTERNAL change by an agent\n")
  }

  func testUndoAfterAReloadNeverBringsBackTheLocalText() throws {
    let editor = try open("# proj-a\n")
    editor.type("LOCAL ", at: 0)
    try Data("# proj-a\nEXTERNAL\n".utf8).write(to: editor.url)
    try conflictOnSave(editor)
    try editor.resolveConflict(choosing: .reload)
    editor.render()
    editor.type("X", at: 0)

    while editor.undoManager.canUndo { editor.window.tryToPerform(Selector(("undo:")), with: nil) }

    XCTAssertEqual(editor.textView.string, "# proj-a\nEXTERNAL\n")
    XCTAssertEqual(editor.activeText, "# proj-a\nEXTERNAL\n")
  }

  /// QA 2026-09-30 (editor A1): the file was removed after the conflict banner came up. Reload From
  /// Disk keeps what was typed — on screen and in the model — and the banner stays for another choice.
  func testReloadingARemovedFileKeepsTheTypedText() throws {
    let editor = try open("# proj-a\n")
    editor.type("LOCAL ", at: 0)
    try Data("# proj-a\nEXTERNAL\n".utf8).write(to: editor.url)
    try conflictOnSave(editor)
    try FileManager.default.removeItem(at: editor.url)

    try editor.resolveConflict(choosing: .reload)
    editor.render()

    XCTAssertEqual(editor.textView.string, "LOCAL # proj-a\n")
    XCTAssertEqual(editor.activeText, "LOCAL # proj-a\n")
    XCTAssertEqual(editor.tabs.isDirty(editor.url), true)
    XCTAssertNotNil(editor.conflict)
  }

  /// The error text tells the user to resolve the markers, so they must be on screen — and the next
  /// keystroke must build on the merged text, not throw it away.
  func testMergeShowsTheConflictMarkersAndTypingBuildsOnThem() throws {
    let editor = try open("one\ntwo\nthree\n")
    editor.type("LOCAL ", at: 4)
    try Data("one\nEXTERNAL two\nthree\n".utf8).write(to: editor.url)

    try conflictOnSave(editor)
    try editor.resolveConflict(choosing: .merge)
    editor.render()

    let merged = try XCTUnwrap(editor.activeText)
    XCTAssertTrue(merged.contains("<<<<<<<"), "precondition: the merge produced markers")
    XCTAssertEqual(editor.textView.string, merged)
    editor.type("X", at: 0)
    XCTAssertEqual(editor.activeText, "X" + merged)
  }

  /// No unsaved edits, and an agent changes the file: the tab shows the new text at once, with the
  /// caret where it was, and typing builds on the new text.
  func testACleanTabFollowsTheDiskKeepingTheCaret() throws {
    let editor = try open("# proj-a\nline two\n")
    editor.textView.setSelectedRange(NSRange(location: 4, length: 0))
    try Data("# proj-a\nline two\nEXTERNAL change by an agent\n".utf8).write(to: editor.url)

    editor.followDisk(changed: [editor.url])
    editor.render()

    XCTAssertEqual(editor.textView.string, "# proj-a\nline two\nEXTERNAL change by an agent\n")
    XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 4, length: 0))
    editor.type("X", at: 0)
    XCTAssertEqual(editor.activeText, "X# proj-a\nline two\nEXTERNAL change by an agent\n")
  }

  // MARK: - Races the review found

  /// An agent writes v1, then v2 while v1's highlight is on its way. The late v1 result must not be
  /// adopted: the disk must end as X + v2.
  func testALateHighlightOfAnOlderVersionIsNeverAdopted() async throws {
    let requested = expectation(description: "highlights of v0, v1 and v2 requested")
    requested.expectedFulfillmentCount = 3
    requested.assertForOverFulfill = false  // typing X afterwards requests more highlights
    let editor = try open("v0\n") { requested.fulfill() }
    try Data("v1 agent edit\n".utf8).write(to: editor.url)
    editor.followDisk(changed: [editor.url])
    try Data("v2 agent edit\n".utf8).write(to: editor.url)
    editor.followDisk(changed: [editor.url])
    await fulfillment(of: [requested], timeout: 5)

    try XCTUnwrap(editor.highlights.requests.first { $0.text == "v1 agent edit\n" })
      .deliver(NSAttributedString(string: "v1 agent edit\n"))
    editor.render()

    XCTAssertEqual(editor.textView.string, "v2 agent edit\n")
    editor.type("X", at: 0)
    guard case .saved = try editor.save() else { return XCTFail("the save is clean") }
    XCTAssertEqual(try disk(editor), "Xv2 agent edit\n")
  }

  /// Settings ▸ Editor ▸ Font size while the tab has unsaved edits and their highlight is on its way:
  /// the edits stay in the buffer and on screen, the text shows at the new size, and the late highlight
  /// computed at the old size is dropped.
  func testAFontSizeChangeKeepsUnsavedEditsAndDropsTheOldSizesHighlight() async throws {
    let requested = expectation(description: "highlights of the opened and the typed text requested")
    requested.expectedFulfillmentCount = 7
    requested.assertForOverFulfill = false  // the size change requests one more
    let editor = try open("# notes\n") { requested.fulfill() }
    editor.type("DRAFT ", at: 0)
    await fulfillment(of: [requested], timeout: 5)
    let lateAtThirteen = try XCTUnwrap(
      editor.highlights.requests.last { $0.text == "DRAFT # notes\n" && $0.style.fontSize == 13 })

    editor.setFontSize(18)
    editor.render()
    lateAtThirteen.deliver(PlainTextStyler.attributedString(for: "DRAFT # notes\n", fontSize: 13))
    editor.render()

    XCTAssertEqual(editor.activeText, "DRAFT # notes\n")
    XCTAssertEqual(editor.tabs.isDirty(editor.url), true)
    XCTAssertEqual(editor.textView.string, "DRAFT # notes\n")
    let font = editor.textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    XCTAssertEqual(font?.pointSize, 18, "the old size's highlight was adopted")
  }

  /// A keystroke lands after Reload replaced the buffer but before the editor adopted it. It was typed
  /// into the old text, so it is dropped — never applied on top of the reloaded bytes.
  func testAKeystrokeTypedIntoTheOldTextBeforeTheAdoptionIsDropped() throws {
    let editor = try open("# proj-a\n")
    editor.type("LOCAL ", at: 0)
    try Data("# proj-a\nEXTERNAL\n".utf8).write(to: editor.url)
    try conflictOnSave(editor)
    try editor.resolveConflict(choosing: .reload)

    editor.type("x", at: 0, rendering: false)
    editor.render()

    XCTAssertEqual(editor.textView.string, "# proj-a\nEXTERNAL\n")
    XCTAssertEqual(editor.activeText, "# proj-a\nEXTERNAL\n")
    editor.type("X", at: 0)
    guard case .saved = try editor.save() else { return XCTFail("the save is clean") }
    XCTAssertEqual(try disk(editor), "X# proj-a\nEXTERNAL\n")
  }

  /// The conflict banner doesn't stop typing. Merge must keep what was typed after the banner came up.
  func testMergeKeepsTypingDoneWhileTheBannerShows() throws {
    let editor = try open("one\ntwo\nthree\n")
    editor.type("LOCAL ", at: 4)
    try Data("one\ntwo\nthree\nEXTERNAL\n".utf8).write(to: editor.url)
    try conflictOnSave(editor)
    editor.type("MORE ", at: 0)

    try editor.resolveConflict(choosing: .merge)
    editor.render()

    let merged = try XCTUnwrap(editor.activeText)
    XCTAssertTrue(merged.contains("MORE "), merged)
    XCTAssertTrue(merged.contains("LOCAL two"), merged)
    XCTAssertTrue(merged.contains("EXTERNAL"), merged)
    XCTAssertEqual(editor.textView.string, merged)
  }

  // MARK: - Two tabs

  /// The review's P1, end to end with two tabs. Tab A is closed while its view still commits a
  /// composition, so a report arrives from A. Then an agent changes the active tab B on disk. B must
  /// show the agent's text, and a keystroke plus ⌘S must keep it.
  func testAClosedTabsLastReportNeverHidesTheActiveTabsChangeOnDisk() throws {
    let a = tempDir.appendingPathComponent("a.md")
    let b = tempDir.appendingPathComponent("b.md")
    try Data("aaa\n".utf8).write(to: a)
    try Data("bbb\n".utf8).write(to: b)
    let display = EditorDisplay(
      highlights: EditorHighlightController(
        scheduler: ManualHighlightScheduler(), style: EditorStyle(appearance: .light)))
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: a)).opening(try EditorBuffer.open(url: b))
    display.tabsChanged(tabs)
    display.refresh()
    // FileWorkspaceViewModel.textDidChange, for whichever editor reports.
    func report(_ text: String, from url: URL, generation: Int) {
      guard display.acceptsReport(text, from: url, generation: generation) else { return }
      let updated = tabs.applyingEdit(from: url, text: text)
      guard updated != tabs else { return }
      tabs = updated
      display.tabsChanged(tabs)
      display.highlight()
    }
    // B's editor, as CodeEditorView builds it.
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 500, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let textView = CompositionTrackingTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    textView.isRichText = false
    let sync = EditorTextSync { text, generation in report(text, from: b, generation: generation) }
    textView.textStorage?.setAttributedString(display.attributedText ?? NSAttributedString())
    sync.attach(to: textView, contentGeneration: display.contentGeneration)
    window.contentView?.addSubview(textView)
    func render() {
      sync.update(
        display.attributedText ?? NSAttributedString(), contentGeneration: display.contentGeneration,
        expectedText: display.expectedScreenText, in: textView)
    }

    tabs = tabs.closing(a)
    display.tabsChanged(tabs)
    report("aaa\nx", from: a, generation: display.contentGeneration)
    try Data("bbb\nAGENT\n".utf8).write(to: b)
    tabs = tabs.followingDisk(changedPaths: [b]) { try? Array(Data(contentsOf: $0)) }
    display.tabsChanged(tabs)
    render()

    XCTAssertEqual(textView.string, "bbb\nAGENT\n")
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    textView.insertText("K", replacementRange: NSRange(location: NSNotFound, length: 0))
    sync.textDidChange(in: textView)
    guard case .saved = try EditorBufferSaver().save(try XCTUnwrap(tabs.active)) else {
      return XCTFail("the save is clean")
    }
    XCTAssertEqual(String(decoding: try Data(contentsOf: b), as: UTF8.self), "Kbbb\nAGENT\n")
  }
}
