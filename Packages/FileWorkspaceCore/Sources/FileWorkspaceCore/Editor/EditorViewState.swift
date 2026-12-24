import AppKit

/// Where the user left one tab's editor: the caret and selection, and how far the text is scrolled.
/// The editor's text view is rebuilt whenever a file is shown again — a tab or project switch, the
/// window reopened, a theme switch — and a new one starts with the caret at the end of the file and
/// scrolled to the top (QA pass 6 BUG-2). Each workspace keeps this per tab (`EditorViewStates`), and
/// `EditorViewStateKeeper` puts it back on the new text view.
public struct EditorViewState: Equatable, Sendable {
  /// The selected ranges, in UTF-16 offsets. An empty range is the caret.
  public let selection: [Range<Int>]
  /// The top-left corner of the visible part of the text view.
  public let scrollOrigin: CGPoint

  public init(selection: [Range<Int>], scrollOrigin: CGPoint = .zero) {
    self.selection = selection
    self.scrollOrigin = scrollOrigin
  }

  /// What `textView` shows now.
  @MainActor
  public init(of textView: NSTextView) {
    selection = textView.selectedRanges.map { value in
      let range = value.rangeValue
      return range.location..<NSMaxRange(range)
    }
    scrollOrigin = textView.enclosingScrollView?.contentView.bounds.origin ?? .zero
  }

  /// The selection inside `text`, for `NSTextView.selectedRanges`. The file may have changed since it
  /// was left (it followed the disk): a range past its end is cut at the end, and an end that now falls
  /// between a CR and its LF moves onto the CR (`SelectionBounds`). Never empty: no ranges is the caret
  /// at the end.
  public func selection(keptInside text: NSString) -> [NSValue] {
    let ranges = selection.map { range -> NSValue in
      let start = max(range.lowerBound, 0)
      let kept = SelectionBounds.kept(NSRange(location: start, length: max(range.upperBound - start, 0)), in: text)
      return NSValue(range: kept)
    }
    return ranges.isEmpty ? [NSValue(range: NSRange(location: text.length, length: 0))] : ranges
  }
}

/// Puts a tab's `EditorViewState` back on its new text view, then keeps the workspace's copy current —
/// each caret move and each scroll — so it is right whenever the view is rebuilt. One per text view,
/// owned by `CodeEditorView`'s coordinator.
///
/// The new view's own start (the caret at the end, scrolled to the top) is never reported: reporting
/// begins once the kept state is back on screen. A view torn down before that leaves the kept state as
/// it was.
@MainActor
public final class EditorViewStateKeeper: NSObject {
  private let report: (EditorViewState) -> Void
  private weak var textView: NSTextView?
  /// What still has to be scrolled to. A new text view's scroll view has no size until SwiftUI lays it
  /// out, and scrolling it before then goes nowhere.
  private var pending: PendingScroll?
  private var isReporting = false
  /// The last jump this view made (`make`).
  private var madeJumpSerial: Int?
  /// Lays the whole text out and sizes the text view to it; a test counts the calls.
  var layOutWholeText: @MainActor (NSTextView) -> Void = { textView in
    guard let container = textView.textContainer else { return }
    textView.layoutManager?.ensureLayout(for: container)
    textView.sizeToFit()
  }

  public init(report: @escaping (EditorViewState) -> Void) {
    self.report = report
    super.init()
  }

  /// Puts `state` on `textView`, which is already its scroll view's document view: the selection at
  /// once, the scroll position as soon as the scroll view has a size. With no state — a file shown for
  /// the first time, or again after a relaunch — the caret goes to the top, as in Xcode and VS Code; a
  /// new text view would put it at the end.
  public func restore(_ state: EditorViewState?, in textView: NSTextView) {
    self.textView = textView
    guard let clipView = textView.enclosingScrollView?.contentView else { return }
    clipView.postsFrameChangedNotifications = true
    clipView.postsBoundsChangedNotifications = true
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(clipViewResized), name: NSView.frameDidChangeNotification, object: clipView)
    center.addObserver(
      self, selector: #selector(stateChanged), name: NSView.boundsDidChangeNotification, object: clipView)
    center.addObserver(
      self, selector: #selector(stateChanged), name: NSTextView.didChangeSelectionNotification, object: textView)
    guard let state else {
      textView.setSelectedRange(NSRange(location: 0, length: 0))
      isReporting = true
      return
    }
    textView.selectedRanges = state.selection(keptInside: textView.string as NSString)
    pending = .origin(state.scrollOrigin)
    clipViewResized()
  }

  /// Makes `jump`: selects its range and scrolls it into view (`reveal`), once. A jump this view made
  /// already is skipped — SwiftUI hands the same one to every update — and so is one past the end of the
  /// text, for good. An end between a CR and its LF moves onto the CR (`SelectionBounds`): a search
  /// result reads the file on disk, so its offsets can be stale (review N2). Returns whether `jump` was
  /// new here, so the model marks it made and a text view built later never repeats it over the caret
  /// kept for it.
  @discardableResult
  public func make(_ jump: EditorJump?) -> Bool {
    guard let jump, jump.serial != madeJumpSerial, let textView else { return false }
    madeJumpSerial = jump.serial
    let length = (textView.string as NSString).length
    guard jump.range.lowerBound >= 0, jump.range.upperBound <= length else { return true }
    let range = SelectionBounds.kept(
      NSRange(location: jump.range.lowerBound, length: jump.range.count), in: textView.string as NSString)
    textView.setSelectedRange(range)
    reveal(range)
    return true
  }

  /// Scrolls `range` into view: at once when the view has a size, else as soon as it gets one — in
  /// place of a kept scroll position still waiting, since a jump wins. Review L3: a search result that
  /// opened another file was selected but left off-screen, scrolled while its view had no size.
  public func reveal(_ range: NSRange) {
    guard let textView else { return }
    guard let clipView = textView.enclosingScrollView?.contentView, Self.hasSize(clipView) else {
      pending = .range(range)
      return
    }
    Self.scroll(to: range, in: textView)
  }

  /// Scrolls `range` into view, the text laid out as far as it first: below the laid-out part a wrapped
  /// file's height is an estimate, and the scroll stopped short of the range (review N1). The cost grows
  /// with the range's place in the file, not the file's size.
  private static func scroll(to range: NSRange, in textView: NSTextView) {
    textView.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(range)))
    textView.scrollRangeToVisible(range)
  }

  /// The text view is going away (a switch rebuilt it): nothing more is reported. Its last state
  /// already was.
  public func finish() {
    NotificationCenter.default.removeObserver(self)
    isReporting = false
    pending = nil
    textView = nil
  }

  @objc private func clipViewResized() {
    guard let waiting = pending, let textView, let scrollView = textView.enclosingScrollView else { return }
    let clipView = scrollView.contentView
    guard Self.hasSize(clipView) else { return }
    pending = nil
    switch waiting {
    case .origin(let scrollTo):
      // Before layout the text view's height is an estimate. Only a position past it needs the text
      // laid out that far: laying out a whole large file on every switch cost up to 0.6 s (review L1).
      if textView.frame.height < scrollTo.y + clipView.bounds.height {
        layOutWholeText(textView)
      }
      clipView.scroll(to: scrollTo)
      scrollView.reflectScrolledClipView(clipView)
    case .range(let range):
      // The ruler placed first: the text's width, and so its wrapping, depends on it.
      scrollView.tile()
      Self.scroll(to: range, in: textView)
    }
    isReporting = true
    // What is on screen now is what to keep: a jump made while the view had no size moved the caret
    // and the scroll before reports began.
    stateChanged()
  }

  private static func hasSize(_ clipView: NSClipView) -> Bool {
    clipView.bounds.width > 0 && clipView.bounds.height > 0
  }

  /// A kept scroll position, or a jump's range to bring into view.
  private enum PendingScroll {
    case origin(CGPoint)
    case range(NSRange)
  }

  @objc private func stateChanged() {
    guard isReporting, let textView else { return }
    report(EditorViewState(of: textView))
  }
}
