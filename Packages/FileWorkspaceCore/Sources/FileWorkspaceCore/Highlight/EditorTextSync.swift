import AppKit

/// Keeps the editor's model and its text view in step in both directions: the text on screen goes to
/// the model (`report`), and the model's content goes onto the screen. One per text view, owned by
/// `CodeEditorView`'s coordinator.
///
/// Content from the model normally only restyles the text on screen (`ExternalStyling`). When the
/// model replaced the buffer's text from outside the editor — `EditorScreenTracker` moved its
/// generation — the content is adopted wholesale instead.
///
/// Two changes to the text post no text-change notification, so they are reported here:
/// - undo and redo. NSTextView changes the text and posts nothing; without this, ⌘Z changed the screen
///   but not the buffer, and ⌘S saved the text the user had just undone;
/// - an input method's composition ending in a cancel. While a composition runs, styling is skipped
///   (it would commit the half-typed text). A commit posts a change, which reports the text and
///   schedules a fresh highlight. A cancel posts nothing, so when a composition ends this reports the
///   screen text if the model hasn't seen it, and applies the latest style.
@MainActor
public final class EditorTextSync: NSObject {
  /// This text view's own undo history — the coordinator hands it out as the text view's undo manager.
  /// The window's shared one would outlive the text view, so an undo could reach the actions of a view
  /// since replaced; and only an undo manager of our own can be watched for undo and redo.
  public let undoManager = UndoManager()
  /// Reports the text on screen with the content generation it was typed into.
  private let report: (String, Int) -> Void
  private weak var textView: NSTextView?
  private var lastReported: String?
  private var latestStyled: NSAttributedString?
  private var contentGeneration = 0
  /// The font family and tab width the editor shows, for the plain text a lagging restyle falls back
  /// to. Kept here, not read back from the text view: its font is that of the first character, which
  /// may be an emoji's. The coordinator keeps them current with Settings ▸ Editor.
  public var fontFamily: String?
  public var tabSize = 4
  /// Set while adopting: ending the old content's composition posts changes that must not be reported.
  private var isAdopting = false

  public init(report: @escaping (String, Int) -> Void) {
    self.report = report
    super.init()
    for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(undoManagerChangedText), name: name, object: undoManager)
    }
  }

  @objc private func undoManagerChangedText(_ notification: Notification) {
    guard let textView else { return }
    reportIfNew(textView.string)
  }

  /// Starts listening for the end of compositions in `textView`. The model has its current text, as of
  /// `contentGeneration`.
  public func attach(to textView: CompositionTrackingTextView, contentGeneration: Int = 0) {
    self.textView = textView
    lastReported = textView.string
    self.contentGeneration = contentGeneration
    textView.onCompositionEnd = { [weak self, weak textView] in
      guard let self, let textView else { return }
      self.compositionEnded(in: textView)
    }
  }

  /// Puts the model's content into a NEW text view, then attaches to it. `content` (the display's
  /// styled string) is used only when it holds exactly `expectedText`, the text the buffer holds now;
  /// otherwise `expectedText` goes in plain, at `fontSize`. The styled string lags the buffer until the
  /// debounced highlight lands, and a text view is rebuilt in that gap — a project switched away and
  /// back, the window closed and reopened, a theme switch. Built from the stale string, it showed text
  /// the buffer no longer held, the late highlight was skipped (its text no longer matched the screen),
  /// and the next keystroke reported the stale text plus the key: everything typed since was dropped.
  public func seed(
    _ content: NSAttributedString, expectedText: String?, fontSize: CGFloat, fontFamily: String? = nil, tabSize: Int = 4, contentGeneration: Int,
    in textView: CompositionTrackingTextView
  ) {
    self.fontFamily = fontFamily
    self.tabSize = tabSize
    let start: NSAttributedString
    if let expectedText, !content.string.utf8.elementsEqual(expectedText.utf8) {
      start = PlainTextStyler.attributedString(
        for: expectedText, fontSize: fontSize, fontFamily: fontFamily, tabSize: tabSize)
    } else {
      start = content
    }
    textView.textStorage?.setAttributedString(start)
    attach(to: textView, contentGeneration: contentGeneration)
  }

  /// The text view posted a change: report its text.
  public func textDidChange(in textView: NSTextView) {
    guard !isAdopting else { return }
    lastReported = textView.string
    report(textView.string, contentGeneration)
  }

  /// Puts the model's `content` on screen: adopted when `contentGeneration` moved since last time,
  /// otherwise shown as a restyle of the text already there. `expectedText` is the text the model says
  /// the screen must hold for that generation. Content that doesn't match it (a stale styled string)
  /// is never adopted; the expected text is adopted plain instead, at the size the text on screen has.
  public func update(
    _ content: NSAttributedString, contentGeneration: Int, expectedText: String? = nil,
    in textView: NSTextView
  ) {
    guard contentGeneration != self.contentGeneration else {
      show(content, in: textView)
      return
    }
    self.contentGeneration = contentGeneration
    guard let expectedText, !content.string.utf8.elementsEqual(expectedText.utf8) else {
      adopt(content, in: textView)
      return
    }
    let fontSize = textView.font?.pointSize ?? EditorStyle.defaultFontSize
    adopt(
      PlainTextStyler.attributedString(for: expectedText, fontSize: fontSize, fontFamily: fontFamily, tabSize: tabSize),
      in: textView)
  }

  /// Shows `styled` when it can; otherwise keeps it for the end of the composition.
  public func show(_ styled: NSAttributedString, in textView: NSTextView) {
    latestStyled = styled
    ExternalStyling.apply(styled, to: textView)
  }

  /// Replaces the text on screen with `content`, which the model already holds, so nothing is
  /// reported back. The caret and selection stay put (kept inside the new text: cut to its length, and
  /// never between a CR and its LF — `SelectionBounds`), and so does the
  /// scroll position: it is the same text view. Undo history starts fresh, so ⌘Z can never bring back
  /// the replaced text. A composition in progress is ended first — the input method told to drop it —
  /// and nothing it posts is reported: its text belonged to the old content.
  func adopt(_ content: NSAttributedString, in textView: NSTextView) {
    latestStyled = content
    isAdopting = true
    defer { isAdopting = false }
    if textView.hasMarkedText() {
      textView.inputContext?.discardMarkedText()
      textView.unmarkText()
    }
    lastReported = content.string
    let text = content.string as NSString
    let ranges = textView.selectedRanges.map { NSValue(range: SelectionBounds.kept($0.rangeValue, in: text)) }
    textView.textStorage?.setAttributedString(content)
    textView.selectedRanges = ranges
    undoManager.removeAllActions()
  }

  func compositionEnded(in textView: NSTextView) {
    reportIfNew(textView.string)
    if let latestStyled { ExternalStyling.apply(latestStyled, to: textView) }
  }

  private func reportIfNew(_ text: String) {
    guard !isAdopting, lastReported.map({ !$0.utf8.elementsEqual(text.utf8) }) ?? true else { return }
    lastReported = text
    report(text, contentGeneration)
  }
}
