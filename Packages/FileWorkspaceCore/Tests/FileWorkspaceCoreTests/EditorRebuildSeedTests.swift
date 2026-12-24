import AppKit
import DocumentCore
import XCTest

@testable import FileWorkspaceCore

/// review-tabs HIGH-1 (2026-10-01), kept as a permanent test. The styled text the display holds lags
/// the buffer until the debounced highlight lands. A project switched away and back in that gap (or
/// the window closed and reopened, or a theme rebuild) builds a NEW text view. Built from the stale
/// styled string, the next keystroke reported the stale text plus the key and the typed text was
/// silently lost. Two fixes, each enough alone and each pinned here: the new text view is seeded from
/// the buffer's text whenever the styled string lags it (`EditorTextSync.seed`), and the model shows
/// its buffer again when the project is shown (`FileWorkspaceViewModel.start()` refreshes the display;
/// its call is pinned in `EditorAppWiringSourceTests`).
///
/// `Editor` mirrors `FileWorkspaceViewModel`'s glue and `CodeEditorView.makeNSView`/`updateNSView`
/// (reviewer's repro harness). Highlights are held until the test delivers them.
@MainActor
private final class Editor: NSObject, NSTextViewDelegate {
  let url: URL
  let window: NSWindow
  var textView: CompositionTrackingTextView!
  let highlights: ManualHighlightScheduler
  let display: EditorDisplay
  private(set) var tabs = EditorTabs() {
    didSet { display.tabsChanged(tabs) }
  }
  private var sync: EditorTextSync!

  init(opening url: URL) throws {
    self.url = url
    highlights = ManualHighlightScheduler()
    display = EditorDisplay(
      highlights: EditorHighlightController(scheduler: highlights, style: EditorStyle(appearance: .light)))
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 500, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    super.init()
    tabs = tabs.opening(try EditorBuffer.open(url: url))
    display.tabsChanged(tabs)
    display.refresh()
    makeTextView(seeding: true)
  }

  /// `CodeEditorView.makeNSView` and its first `updateNSView`: a NEW text view (a new identity). With
  /// `seeding`, it starts through `EditorTextSync.seed`, as the app does; without, it takes the
  /// display's styled string as is (what the app did before the fix).
  func makeTextView(seeding: Bool) {
    textView?.removeFromSuperview()
    let view = CompositionTrackingTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    view.isRichText = false
    view.allowsUndo = true
    view.delegate = self
    let newSync = EditorTextSync { [unowned self] text, generation in
      self.textDidChange(text, generation: generation)
    }
    let content = display.attributedText ?? NSAttributedString(string: "")
    if seeding {
      newSync.seed(
        content, expectedText: display.expectedScreenText, fontSize: EditorStyle.defaultFontSize,
        contentGeneration: display.contentGeneration, in: view)
    } else {
      view.textStorage?.setAttributedString(content)
      newSync.attach(to: view, contentGeneration: display.contentGeneration)
    }
    sync = newSync
    textView = view
    window.contentView?.addSubview(view)
    window.makeFirstResponder(view)
    render()
  }

  var bufferText: String? { tabs.active.map { String(decoding: $0.snapshot.source, as: UTF8.self) } }

  private func textDidChange(_ text: String, generation: Int) {
    guard display.acceptsReport(text, from: url, generation: generation) else { return }
    let updated = tabs.applyingEdit(from: url, text: text)
    guard updated != tabs else { return }
    tabs = updated
    display.highlight()
  }

  func render() {
    sync.update(
      display.attributedText ?? NSAttributedString(), contentGeneration: display.contentGeneration,
      expectedText: display.expectedScreenText, in: textView)
  }

  func type(_ text: String) {
    textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    for character in text {
      textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
      RunLoop.current.run(mode: .default, before: .distantPast)
      render()
    }
  }

  /// Every held highlight lands now; the revision guard keeps only a current one.
  func deliverHighlights() {
    for request in highlights.requests {
      request.deliver(NSAttributedString(string: request.text))
    }
    render()
  }

  func textDidChange(_ notification: Notification) { sync.textDidChange(in: textView) }
  func undoManager(for view: NSTextView) -> UndoManager? { sync.undoManager }
}

@MainActor
final class EditorRebuildSeedTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() async throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorRebuildSeedTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  /// The seed half alone: the model did NOT show its buffer again before the rebuild.
  func testANewTextViewBuiltBeforeTheHighlightLandsKeepsEveryTypedCharacter() async throws {
    let editor = try typedThenRebuilt(refreshingFirst: false, seeding: true)

    XCTAssertEqual(editor.textView.string, editor.bufferText, "the new text view shows the buffer")
    try await finishTyping(editor)
  }

  /// The model half alone (`start()` refreshes the display): even a text view that takes the display's
  /// styled string as is gets the buffer's text.
  func testShowingTheBufferAgainBeforeTheRebuildKeepsEveryTypedCharacter() async throws {
    let editor = try typedThenRebuilt(refreshingFirst: true, seeding: false)

    XCTAssertEqual(editor.textView.string, editor.bufferText, "the new text view shows the buffer")
    try await finishTyping(editor)
  }

  /// A styled string that holds the buffer's text goes in as is: its colors show at once.
  func testAStyledStringThatHoldsTheBufferIsUsedAsIs() throws {
    let view = CompositionTrackingTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    let styled = NSAttributedString(string: "let a = 1", attributes: [.foregroundColor: NSColor.systemRed])

    EditorTextSync { _, _ in }.seed(
      styled, expectedText: "let a = 1", fontSize: 13, contentGeneration: 0, in: view)

    XCTAssertEqual(view.attributedString(), styled)
  }

  /// "let a = 1\n" on disk; "// typed" typed; the text view rebuilt before the highlight lands.
  private func typedThenRebuilt(refreshingFirst: Bool, seeding: Bool) throws -> Editor {
    let url = tempDir.appendingPathComponent("a.swift")
    try Data("let a = 1\n".utf8).write(to: url)
    let editor = try Editor(opening: url)
    editor.type("// typed")
    XCTAssertEqual(editor.bufferText, "let a = 1\n// typed")
    if refreshingFirst { editor.display.refresh() }
    editor.makeTextView(seeding: seeding)
    return editor
  }

  /// The late highlights land, then one more key: nothing typed before is lost.
  private func finishTyping(_ editor: Editor) async throws {
    try await Task.sleep(for: .milliseconds(100))
    editor.deliverHighlights()
    editor.type("!")

    XCTAssertEqual(editor.bufferText, "let a = 1\n// typed!", "typed text silently lost")
  }
}
