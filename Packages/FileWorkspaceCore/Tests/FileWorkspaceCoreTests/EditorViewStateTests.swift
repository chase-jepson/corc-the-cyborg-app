import AppKit
import XCTest

@testable import FileWorkspaceCore

/// QA pass 6 BUG-2: in project A with the caret at 3, a switch to B and back left the caret at the end
/// of the file. The editor's text view is rebuilt whenever a file is shown again, and a new one started
/// with the caret at the end and scrolled to the top. Each tab's caret, selection and scroll position
/// are now kept by its workspace (`EditorViewStates`) and put back on the new text view
/// (`EditorViewStateKeeper`). Real text views in an off-screen window that is never shown.
@MainActor
final class EditorViewStateTests: XCTestCase {
  private let url = URL(fileURLWithPath: "/private/tmp/qa6-proj/notes.txt")
  private var states = EditorViewStates()
  private var editors: [StateEditor] = []

  override func tearDown() async throws {
    editors.forEach { $0.close() }
    editors = []
    try await super.tearDown()
  }

  /// A new editor for `url` built as `CodeEditorView.makeNSView` builds one — its scroll view has no
  /// size yet — given `url`'s kept state; `laidOut` then gives it a size, as SwiftUI does next.
  private func makeEditor(_ text: String, laidOut: Bool = true) -> StateEditor {
    let editor = StateEditor(text, restoring: states[url]) { [unowned self] state in
      states = states.remembering(state, for: url)
    }
    editors.append(editor)
    if laidOut { editor.layOut() }
    return editor
  }

  private static func lines(_ count: Int) -> String {
    (1...count).map { "line \($0)" }.joined(separator: "\n") + "\n"
  }

  // MARK: - The caret and selection

  /// The QA repro: the caret at 3, the text view torn down by a switch, a new one built for the file.
  func testAFileShownAgainKeepsItsCaret() {
    let text = "line one\nline two\nline three\n"
    let first = makeEditor(text)
    first.textView.setSelectedRange(NSRange(location: 3, length: 0))
    first.close()

    let second = makeEditor(text)

    XCTAssertEqual(second.textView.selectedRange(), NSRange(location: 3, length: 0))
  }

  func testAFileShownAgainKeepsItsSelection() {
    let text = "line one\nline two\nline three\n"
    let first = makeEditor(text)
    first.textView.setSelectedRange(NSRange(location: 9, length: 8))
    first.close()

    let second = makeEditor(text)

    XCTAssertEqual(second.textView.selectedRange(), NSRange(location: 9, length: 8))
  }

  /// The file got shorter while it was not shown (it followed the disk): the selection stays inside it.
  func testASelectionPastTheEndOfAShorterTextIsClamped() {
    let first = makeEditor("line one\nline two\nline three\n")
    first.textView.setSelectedRange(NSRange(location: 5, length: 20))
    first.close()

    let second = makeEditor("line one\nline")

    XCTAssertEqual(second.textView.selectedRange(), NSRange(location: 5, length: 8))
  }

  func testClampingKeepsRangesInsideTheText() {
    let state = EditorViewState(selection: [2..<5, 8..<20, 30..<31])

    XCTAssertEqual(
      state.selection(keptInside: "0123456789").map(\.rangeValue),
      [NSRange(location: 2, length: 3), NSRange(location: 8, length: 2), NSRange(location: 10, length: 0)])
    XCTAssertEqual(
      EditorViewState(selection: []).selection(keptInside: "abcd").map(\.rangeValue), [NSRange(location: 4, length: 0)])
  }

  /// Review L2: an end between a CR and its LF moves onto the CR, so the break is never split.
  func testNoSelectionEndIsKeptInsideACRLFLineBreak() {
    let text: NSString = "a\r\nb\r\n"

    XCTAssertEqual(EditorViewState(selection: [2..<2]).selection(keptInside: text).map(\.rangeValue), [NSRange(location: 1, length: 0)])
    XCTAssertEqual(EditorViewState(selection: [0..<2]).selection(keptInside: text).map(\.rangeValue), [NSRange(location: 0, length: 1)])
    XCTAssertEqual(EditorViewState(selection: [2..<5]).selection(keptInside: text).map(\.rangeValue), [NSRange(location: 1, length: 3)])
    XCTAssertEqual(EditorViewState(selection: [3..<4]).selection(keptInside: text).map(\.rangeValue), [NSRange(location: 3, length: 1)], "a CR alone is no break")
    XCTAssertEqual(EditorViewState(selection: [6..<6]).selection(keptInside: text).map(\.rangeValue), [NSRange(location: 6, length: 0)], "after the last break")
  }

  /// Review L2, end to end: a CRLF file that followed the disk while hidden, a kept caret that now falls
  /// between CR and LF, a key typed at once, then Save. Without the fix the file was saved with a lone
  /// CR ("a\rx\nb").
  func testTypingAtAKeptCaretInsideACRLFBreakSavesNoLoneCR() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("EditorViewStateTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("crlf.txt")
    try Data("a\r\nb".utf8).write(to: file)
    let buffer = try EditorBuffer.open(url: file)
    let editor = StateEditor("a\r\nb", restoring: EditorViewState(selection: [2..<2])) { _ in }
    editors.append(editor)
    editor.layOut()

    editor.textView.insertText("x", replacementRange: editor.textView.selectedRange())
    let edited = try buffer.replacingFullText(from: file, with: editor.textView.string).get()
    guard case .saved = try EditorBufferSaver().save(edited) else { return XCTFail("not saved") }

    XCTAssertEqual(Array(try Data(contentsOf: file)), Array("ax\r\nb".utf8))
  }

  /// A file never shown before (or reopened after a relaunch) has no state: it starts at the top, as in
  /// Xcode and VS Code — a new text view put the caret at the end (corc2 ruling on review question 2).
  func testAFileShownForTheFirstTimeStartsAtTheTop() {
    let editor = makeEditor(Self.lines(200))

    XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 0, length: 0))
    XCTAssertEqual(editor.scrollY, 0)
  }

  /// A kept state still wins over the top.
  func testAKeptStateWinsOverTheTop() {
    let text = Self.lines(200)
    let first = makeEditor(text)
    first.textView.setSelectedRange(NSRange(location: 40, length: 0))
    first.close()

    XCTAssertEqual(makeEditor(text).textView.selectedRange(), NSRange(location: 40, length: 0))
  }

  // MARK: - The scroll position

  func testAFileShownAgainKeepsItsScrollPosition() {
    let text = Self.lines(200)
    let first = makeEditor(text)
    first.scroll(toY: 600)
    first.close()

    let second = makeEditor(text)

    XCTAssertEqual(second.scrollY, 600, accuracy: 0.5)
  }

  /// A new editor has no size until it is laid out. Scrolling it before then goes nowhere, so the
  /// position goes back when the size comes.
  func testTheScrollPositionGoesBackOnceTheEditorHasASize() {
    let text = Self.lines(200)
    let first = makeEditor(text)
    first.scroll(toY: 600)
    first.close()

    let second = makeEditor(text, laidOut: false)
    XCTAssertEqual(second.scrollY, 0, "nothing to scroll yet")
    second.layOut()

    XCTAssertEqual(second.scrollY, 600, accuracy: 0.5)
  }

  /// 20 000 long lines that wrap: before layout the text view's height is an estimate (about 330 000
  /// pt) well short of the real one (1 280 000 pt).
  private static let longWrappedText: String = {
    let words = String(repeating: "wrapping words ", count: 8)
    return (1...20_000).map { "\($0) \(words)" }.joined(separator: "\n") + "\n"
  }()

  /// Review L1: a kept position past the text view's estimated height needs the text laid out that far,
  /// or the scroll stops at the estimate.
  func testAScrollPositionPastTheEstimatedHeightComesBack() {
    states = states.remembering(EditorViewState(selection: [0..<0], scrollOrigin: NSPoint(x: 0, y: 600_000)), for: url)

    let editor = makeEditor(Self.longWrappedText)

    XCTAssertEqual(editor.scrollY, 600_000, accuracy: 16)
  }

  /// Review L1: laying out a whole large file on every switch cost up to 0.6 s. A position the estimate
  /// already reaches lays out nothing more than the screen needs.
  func testAPositionNearTheTopLaysOutNoMore() {
    var wholeLayouts = 0
    let editor = StateEditor(
      Self.longWrappedText, restoring: EditorViewState(selection: [5..<5], scrollOrigin: NSPoint(x: 0, y: 160)),
      beforeRestore: { keeper in
        let layOut = keeper.layOutWholeText
        keeper.layOutWholeText = { wholeLayouts += 1; layOut($0) }
      }
    ) { _ in }
    editors.append(editor)
    editor.layOut()

    XCTAssertEqual(wholeLayouts, 0, "the whole file was laid out for a position near its top")
    XCTAssertEqual(editor.scrollY, 160, accuracy: 0.5)
  }

  /// The other side of the same check: a position past the estimate does lay the text out.
  func testAPositionPastTheEstimateLaysTheTextOut() {
    var wholeLayouts = 0
    let editor = StateEditor(
      Self.longWrappedText, restoring: EditorViewState(selection: [0..<0], scrollOrigin: NSPoint(x: 0, y: 600_000)),
      beforeRestore: { keeper in
        let layOut = keeper.layOutWholeText
        keeper.layOutWholeText = { wholeLayouts += 1; layOut($0) }
      }
    ) { _ in }
    editors.append(editor)
    editor.layOut()

    XCTAssertEqual(wholeLayouts, 1)
  }

  // MARK: - Jumps (Go to Line, a search result, a Find match)

  /// Whether `range` is inside the editor's visible area.
  private func isVisible(_ range: Range<Int>, in editor: StateEditor) -> Bool {
    let layoutManager = editor.textView.layoutManager!
    let glyphs = layoutManager.glyphRange(
      forCharacterRange: NSRange(location: range.lowerBound, length: range.count), actualCharacterRange: nil)
    var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: editor.textView.textContainer!)
    rect.origin.y += editor.textView.textContainerOrigin.y
    return editor.textView.visibleRect.contains(NSPoint(x: editor.textView.visibleRect.midX, y: rect.midY))
  }

  private func lineRange(_ number: Int, in text: String) -> Range<Int> {
    let start = GoToLine.offset(forLine: number, in: text)
    return start..<(start + 4)
  }

  /// Review L3: a search result that opens another file is selected while the new view has no size, so
  /// scrolling to it then went nowhere: it was selected but off-screen. It is scrolled into view once the
  /// view is sized.
  func testAJumpIntoANewViewIsScrolledToOnceTheViewHasASize() {
    let text = Self.lines(2_000)
    let match = lineRange(900, in: text)
    let editor = makeEditor(text, laidOut: false)

    XCTAssertTrue(editor.keeper.make(EditorJump(range: match, serial: 1)))
    editor.layOut()

    XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: match.lowerBound, length: match.count))
    XCTAssertTrue(isVisible(match, in: editor), "the match is selected but off-screen")
  }

  /// Review N1: soon after a view of a wrapped file is built, the text below the laid-out part has an
  /// estimated height. A jump in a view that already has a size (Go to Line, Find Next, a result in the
  /// active file) scrolled by that estimate and left its target off-screen.
  func testAJumpInASizedViewOfAWrappedFileReachesItsTarget() {
    let words = String(repeating: "wrapping words ", count: 15)
    let text = (1...500).map { "\($0) \(words)" }.joined(separator: "\n") + "\n"
    let target = GoToLine.offset(forLine: 490, in: text)
    let editor = makeEditor(text)

    editor.keeper.make(EditorJump(range: target..<(target + 3), serial: 1))

    XCTAssertTrue(isVisible(target..<(target + 3), in: editor), "the jump stopped short of its target")
  }

  /// A jump made into a file with a kept position goes to the jump, not the kept position.
  func testAJumpWinsOverAKeptScrollPosition() {
    let text = Self.lines(2_000)
    let first = makeEditor(text)
    first.scroll(toY: 600)
    first.close()
    let match = lineRange(1_500, in: text)

    let second = makeEditor(text, laidOut: false)
    second.keeper.make(EditorJump(range: match, serial: 1))
    second.layOut()

    XCTAssertTrue(isVisible(match, in: second))
    XCTAssertEqual(states[url]?.selection, [match], "the jump is what is kept now")
  }

  /// A view hands the same jump to every update: it is made once, and the user's own caret move after
  /// it stays. A jump to the same range again (Find Next back to the same match) is a new jump.
  func testAJumpIsMadeOnce() {
    let editor = makeEditor(Self.lines(20))

    XCTAssertTrue(editor.keeper.make(EditorJump(range: 5..<5, serial: 1)))
    editor.textView.setSelectedRange(NSRange(location: 20, length: 0))
    XCTAssertFalse(editor.keeper.make(EditorJump(range: 5..<5, serial: 1)))
    XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 20, length: 0))
    XCTAssertTrue(editor.keeper.make(EditorJump(range: 5..<5, serial: 2)))
    XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 5, length: 0))
  }

  /// Review N2: a stale jump (a search result read from disk) can start between a CR and its LF. It goes
  /// onto the CR, so typing there never splits the break ("a\rx\nb", saved with a lone CR).
  func testAJumpNeverSplitsACRLFLineBreak() {
    let editor = makeEditor("a\r\nb")

    editor.keeper.make(EditorJump(range: 2..<2, serial: 1))
    editor.textView.insertText("x", replacementRange: editor.textView.selectedRange())

    XCTAssertEqual(Array(editor.textView.string.utf8), Array("ax\r\nb".utf8))
  }

  /// A jump past the end of the text (made for other text) is skipped for good: it never lands later,
  /// after the text grew, over whatever the user is doing then.
  func testAJumpPastTheEndIsSkippedForGood() {
    let editor = makeEditor("abc")
    editor.textView.setSelectedRange(NSRange(location: 1, length: 0))

    XCTAssertTrue(editor.keeper.make(EditorJump(range: 10..<12, serial: 1)))
    editor.textView.insertText("0123456789abc", replacementRange: NSRange(location: 3, length: 0))
    let caret = editor.textView.selectedRange()
    XCTAssertFalse(editor.keeper.make(EditorJump(range: 10..<12, serial: 1)))

    XCTAssertEqual(editor.textView.selectedRange(), caret)
  }

  // MARK: - Keeping the state current

  func testCaretMovesAndScrollingAreKept() {
    let editor = makeEditor(Self.lines(200))

    editor.textView.setSelectedRange(NSRange(location: 20, length: 4))
    XCTAssertEqual(states[url]?.selection, [20..<24])
    editor.scroll(toY: 300)
    XCTAssertEqual(states[url]?.scrollOrigin.y ?? -1, 300, accuracy: 0.5)
  }

  /// Until the state is back on screen, the new view's own start (caret at the end, scrolled to the
  /// top) must not replace it: a view torn down that soon would lose it.
  func testNothingIsKeptBeforeTheStateIsBack() {
    let text = Self.lines(200)
    let first = makeEditor(text)
    first.textView.setSelectedRange(NSRange(location: 3, length: 0))
    first.scroll(toY: 600)
    first.close()
    let kept = states[url]

    let second = makeEditor(text, laidOut: false)
    second.textView.setSelectedRange(NSRange(location: 0, length: 0))
    second.close()

    XCTAssertEqual(states[url], kept)
  }

  /// A torn-down view reports nothing more: a late selection change from it never reaches the tab.
  func testAClosedViewKeepsNothingMore() {
    let editor = makeEditor("line one\nline two\n")
    editor.textView.setSelectedRange(NSRange(location: 3, length: 0))
    editor.close()

    editor.textView.setSelectedRange(NSRange(location: 5, length: 0))

    XCTAssertEqual(states[url]?.selection, [3..<3])
  }

  // MARK: - Per tab

  func testAClosedTabsStateGoes() {
    let other = URL(fileURLWithPath: "/private/tmp/qa6-proj/other.txt")
    let kept = EditorViewStates()
      .remembering(EditorViewState(selection: [3..<3]), for: url)
      .remembering(EditorViewState(selection: [5..<5]), for: other)
      .keepingOnly([other])

    XCTAssertNil(kept[url])
    XCTAssertEqual(kept[other]?.selection, [5..<5])
  }

  /// A renamed or moved file — or one in a renamed folder — keeps its state, as its tab keeps its buffer.
  func testARenamedFileKeepsItsState() {
    let folder = URL(fileURLWithPath: "/private/tmp/qa6-proj/docs")
    let inFolder = folder.appendingPathComponent("a.txt")
    let renamedFolder = URL(fileURLWithPath: "/private/tmp/qa6-proj/notes")
    let kept = EditorViewStates()
      .remembering(EditorViewState(selection: [3..<3]), for: url)
      .remembering(EditorViewState(selection: [7..<7]), for: inFolder)

    let renamed = URL(fileURLWithPath: "/private/tmp/qa6-proj/renamed.txt")
    XCTAssertEqual(kept.retargeting(movedFrom: url, to: renamed)[renamed]?.selection, [3..<3])
    XCTAssertNil(kept.retargeting(movedFrom: url, to: renamed)[url])
    let moved = kept.retargeting(movedFrom: folder, to: renamedFolder)
    XCTAssertEqual(moved[renamedFolder.appendingPathComponent("a.txt")]?.selection, [7..<7])
    XCTAssertEqual(moved[url]?.selection, [3..<3], "a file outside the folder stays")
  }
}

/// The editor's views as `CodeEditorView.makeNSView` builds them — text view seeded through
/// `EditorTextSync`, scroll view, line-number ruler, the view options — with an
/// `EditorViewStateKeeper`, in a borderless off-screen window that is never shown.
@MainActor
private final class StateEditor {
  let window: NSWindow
  let scrollView = NSScrollView()
  let textView: CompositionTrackingTextView
  let keeper: EditorViewStateKeeper
  private let sync = EditorTextSync { _, _ in }

  init(
    _ text: String, restoring state: EditorViewState?,
    beforeRestore: (EditorViewStateKeeper) -> Void = { _ in },
    report: @escaping (EditorViewState) -> Void
  ) {
    textView = CompositionTrackingTextView()
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    keeper = EditorViewStateKeeper(report: report)
    textView.isRichText = false
    textView.textContainerInset = NSSize(width: 6, height: 8)
    textView.font = EditorStyle.font(ofSize: EditorStyle.defaultFontSize)
    sync.seed(
      PlainTextStyler.attributedString(for: text), expectedText: text, fontSize: EditorStyle.defaultFontSize,
      contentGeneration: 0, in: textView)
    textView.isVerticallyResizable = true
    textView.minSize = .zero
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    scrollView.hasVerticalScroller = true
    scrollView.documentView = textView
    let ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
    scrollView.hasVerticalRuler = true
    scrollView.verticalRulerView = ruler
    ruler.invalidateLineNumbers()
    EditorViewOptions().apply(to: scrollView, replacing: nil)
    beforeRestore(keeper)
    keeper.restore(state, in: textView)
  }

  /// SwiftUI gives the new editor its size after `makeNSView`.
  func layOut() {
    window.contentView = scrollView
    scrollView.tile()
  }

  var scrollY: CGFloat { scrollView.contentView.bounds.origin.y }

  func scroll(toY y: CGFloat) {
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  /// `CodeEditorView.dismantleNSView`: a switch tore the editor down.
  func close() {
    keeper.finish()
    window.close()
  }
}
