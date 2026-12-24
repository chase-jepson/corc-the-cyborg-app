import AppKit
import Foundation
import ThemeCore
import ThemeCoreAppKit

/// A vertical line-number gutter for the code editor, backed by `NSRulerView`. The ruler itself never
/// scrolls: the scroll view redraws it (whole, or only a newly exposed strip) as the text moves, and
/// every draw maps between the ruler's fixed coordinates and the text view's scrolled ones. Every
/// draw pass re-derives the visible line numbers from the live layout manager rather than a cached
/// count, so they stay aligned as the text scrolls, wraps, or is edited. Theme-aware: with no palette
/// every color is a semantic system color (`controlBackgroundColor`, `secondaryLabelColor`,
/// `labelColor`), resolved fresh against the current appearance on each draw, so it tracks light/dark
/// automatically; a named theme's palette replaces them. Needs headed QA in light and dark mode,
/// including a wrapped-line file.
public final class LineNumberRulerView: NSRulerView {
  private weak var codeTextView: NSTextView?
  /// The 1-based line currently containing the caret, drawn with emphasis. `nil` shows no emphasis.
  public private(set) var currentLine: Int?
  /// Where each line starts, kept in step with every edit to the text storage.
  public private(set) var lineIndex: LineStartIndex
  /// A named theme's editor colors; nil draws in the system colors.
  public var palette: EditorPalette? {
    didSet { if palette != oldValue { needsDisplay = true } }
  }

  /// The editor's font size (Settings ▸ Editor). The numbers scale with it: 10 pt beside 13 pt text.
  public var editorFontSize: CGFloat = EditorStyle.defaultFontSize {
    didSet {
      guard editorFontSize != oldValue else { return }
      labelFont = Self.numberFont(forEditorSize: editorFontSize)
      invalidateLineNumbers()
    }
  }

  private var labelFont = LineNumberRulerView.numberFont(forEditorSize: EditorStyle.defaultFontSize)

  /// The numbers' font beside `size`-point text: 10/13 of it, rounded, so 13 pt text keeps 10 pt numbers.
  static func numberFont(forEditorSize size: CGFloat) -> NSFont {
    NSFont.monospacedSystemFont(ofSize: (size * 10 / 13).rounded(), weight: .regular)
  }

  public init(textView: NSTextView, scrollView: NSScrollView) {
    self.codeTextView = textView
    self.lineIndex = LineStartIndex(textView.string as NSString)
    super.init(scrollView: scrollView, orientation: .verticalRuler)
    clientView = textView
    ruleThickness = 32
    // Since macOS 14 views do not clip to their bounds by default, and the ruler's edge line drew
    // past the gutter as a 1 px line down through the Sessions pane above.
    clipsToBounds = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(textStorageEdited(_:)),
      name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
  }

  public required init(coder: NSCoder) {
    fatalError("init(coder:) is not supported — LineNumberRulerView is always created in code")
  }

  /// Recomputes the gutter's width from the document's current line count (widening as digit count
  /// grows, e.g. crossing from 9 to 10 lines) and marks it for redraw. Call after any edit.
  public func invalidateLineNumbers() {
    let digitWidth = labelFont.maximumAdvancement.width
    let digits = max(3, String(max(1, totalLineCount())).count)
    ruleThickness = ceil(digitWidth * CGFloat(digits)) + 16
    needsDisplay = true
  }

  /// Recomputes which line the caret is on; a no-op redraw when it hasn't moved to a new line.
  public func updateCurrentLine(from textView: NSTextView) {
    let content = textView.string as NSString
    let caret = min(max(textView.selectedRange().location, 0), content.length)
    let line = lines(for: content).lineNumber(containing: caret)
    guard line != currentLine else { return }
    currentLine = line
    needsDisplay = true
  }

  /// The labels a draw of `rect` paints, top to bottom, in this ruler's coordinates. The ruler does
  /// not scroll; the text view does. So the rect maps into the text view's coordinates and every label
  /// maps back — skipping that painted line 1 at the top after any scroll (headed QA 2026-09-29).
  public func labelPlacements(in rect: NSRect) -> [LineNumberLabel] {
    guard let textView = codeTextView else { return [] }
    let dirty = convert(rect, to: textView)
    let visible = NSRect(
      x: textView.bounds.minX, y: dirty.minY, width: textView.bounds.width, height: dirty.height)
    let labels = LineNumberLayout.labels(
      of: textView, in: visible, lines: lines(for: textView.string as NSString),
      emptyLineHeight: labelFont.boundingRectForFont.height + 4)
    return labels.map { label in
      let band = convert(
        NSRect(x: 0, y: label.lineTop, width: 1, height: label.lineHeight), from: textView)
      let baseline = convert(NSPoint(x: 0, y: label.baseline), from: textView).y
      return LineNumberLabel(
        number: label.number, lineTop: band.minY, lineHeight: band.height, baseline: baseline)
    }
  }

  public override func drawHashMarksAndLabels(in rect: NSRect) {
    (palette?.gutterBackground.nsColor ?? .controlBackgroundColor).setFill()
    bounds.fill()

    let regularAttrs: [NSAttributedString.Key: Any] = [
      .font: labelFont, .foregroundColor: palette?.gutterText.nsColor ?? .secondaryLabelColor,
    ]
    let currentAttrs: [NSAttributedString.Key: Any] = [
      .font: labelFont, .foregroundColor: palette?.gutterCurrentText.nsColor ?? .labelColor,
    ]

    for label in labelPlacements(in: rect) {
      let numberString = "\(label.number)" as NSString
      let attrs = label.number == currentLine ? currentAttrs : regularAttrs
      let width = numberString.size(withAttributes: attrs).width
      // Without `.usesLineFragmentOrigin` the rect's origin is the text's baseline, so the number
      // sits on the same baseline as its line of code rather than centered in the line's band.
      numberString.draw(
        with: NSRect(x: ruleThickness - width - 8, y: label.baseline, width: width, height: 0),
        options: [], attributes: attrs)
    }
  }

  private func totalLineCount() -> Int {
    guard let textView = codeTextView else { return 1 }
    let content = textView.string as NSString
    return lines(for: content).lineCount
  }

  /// Follows every character edit — typing, paste, undo, a reload — by rescanning only the lines
  /// around it. Attribute-only edits (syntax highlighting) leave the lines alone.
  @objc private func textStorageEdited(_ notification: Notification) {
    guard let storage = notification.object as? NSTextStorage,
      storage.editedMask.contains(.editedCharacters)
    else { return }
    // A read of the ruler inside an open beginEditing/endEditing batch rebuilds the index from text
    // that already holds this edit; applying it again would double it, and the lengths would then
    // agree, so nothing would ever repair it. Apply an edit only on top of pre-edit-length text.
    guard lineIndex.length == storage.length - storage.changeInLength else {
      return lineIndex.rebuild(from: storage.mutableString)
    }
    lineIndex.applyEdit(
      editedRange: storage.editedRange, changeInLength: storage.changeInLength,
      in: storage.mutableString)
  }

  /// The line index for `content`, rescanned whole if it ever falls out of step with the text.
  private func lines(for content: NSString) -> LineStartIndex {
    if lineIndex.length != content.length { lineIndex.rebuild(from: content) }
    return lineIndex
  }
}
