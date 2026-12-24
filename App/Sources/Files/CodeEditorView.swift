import AppKit
import FileWorkspaceCore
import SwiftUI
import ThemeCore
import ThemeCoreAppKit

/// A plain NSTextView editor hosting an externally-styled attributed string. The styled string it
/// displays is purely a rendering detail — `onTextChange` always reports the view's plain `.string`,
/// never anything touched by styling, matching the locked "bytes are the source of truth" rule one
/// layer up in `FileWorkspaceViewModel`.
struct CodeEditorView: NSViewRepresentable {
  var attributedText: NSAttributedString
  var isEditable: Bool = true
  /// A jump to make — the current find match, a go-to-line target (a zero-length range at the line's
  /// start), a search result: select its UTF-16 range and scroll it into view, once
  /// (`EditorViewStateKeeper.make`). One past the end of the text is skipped.
  var jump: EditorJump? = nil
  /// The jump was made: the model marks it, so a text view built later never repeats it.
  var onJumpMade: (Int) -> Void = { _ in }
  /// How many times the file on screen has been saved. When it moves, typing-undo coalescing ends,
  /// so ⌘Z after a save undoes only what was typed since.
  var saveCount: Int = 0
  /// Moves when the model replaced the file's text from outside the editor (reload, merge, following
  /// the disk). The text view then adopts `attributedText` wholesale instead of restyling.
  var contentGeneration: Int = 0
  /// The text the model says the screen must hold for `contentGeneration`: a check on what is adopted.
  var expectedText: String? = nil
  /// The app theme's editor look: a named theme's colors, or the system's (nil palette); Light/Dark
  /// in Settings ▸ Editor force the editor's own appearance.
  var look: EditorLook = EditorLook(appearance: .light, palette: nil, forcesViewAppearance: false)
  /// Settings ▸ Editor's font size, wrapping and line numbers. A change is put on this same text view in
  /// place, so the text, caret, scroll position and undo history stay (`EditorViewOptions`).
  var options = EditorViewOptions()
  /// Settings ▸ Editor's tab size, insert spaces and detect indentation. The Tab and Return keys use
  /// them (`EditorIndentation`); a file that already shows an indentation keeps it when detection is on.
  var indentSettings = EditorIndentSettings()
  /// Where this file's editor was left — caret, selection, scroll position — put back on a new text
  /// view: a tab or project switch, a reopened window or a theme switch rebuilds it (QA pass 6 BUG-2).
  var viewState: EditorViewState? = nil
  /// The caret, selection or scroll position moved; kept for the next rebuild.
  var onViewStateChange: (EditorViewState) -> Void = { _ in }
  /// The text on screen, with the content generation it was typed into.
  var onTextChange: (String, Int) -> Void
  /// Esc in the text: closes the Find bar if it is open (true), else nothing (`EditorEscapeKey`).
  var onEscape: () -> Bool = { false }

  func makeCoordinator() -> Coordinator {
    Coordinator(onTextChange: onTextChange, onViewStateChange: onViewStateChange, saveCount: saveCount)
  }

  func makeNSView(context: Context) -> NSScrollView {
    let textView = HighlightingTextView()
    textView.isEditable = isEditable
    textView.isRichText = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.textContainerInset = NSSize(width: 6, height: 8)
    // The system text background, never a theme's CSS background. Typed text always gets this font
    // and the dynamic text color: a non-rich text view never takes typing attributes from a styled run.
    textView.drawsBackground = true
    textView.backgroundColor = .textBackgroundColor
    textView.font = EditorStyle.font(ofSize: options.fontSize, family: options.fontFamily)
    textView.textColor = .textColor
    // Before the file goes in: the view's colors now are the system look a switch back restores.
    context.coordinator.systemLook = SystemEditorLook(textView)
    textView.delegate = context.coordinator
    // The buffer's text, never a styled string that lags it (a highlight not landed yet when a project
    // switch, a reopened window or a theme switch rebuilds this view): typing into stale text dropped
    // what was typed before (review-tabs HIGH-1).
    context.coordinator.sync.seed(
      attributedText, expectedText: expectedText, fontSize: options.fontSize, fontFamily: options.fontFamily,
      tabSize: options.tabSize, contentGeneration: contentGeneration, in: textView)
    context.coordinator.setIndentation(indentSettings, text: textView.string)

    // Wrapping (the horizontal sizing) and whether the gutter shows come from `options` below.
    textView.isVerticallyResizable = true
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.documentView = textView

    let ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
    scrollView.hasVerticalRuler = true
    scrollView.verticalRulerView = ruler
    ruler.invalidateLineNumbers()

    context.coordinator.apply(options, to: scrollView)
    context.coordinator.apply(look, to: scrollView)
    context.coordinator.viewStateKeeper.restore(viewState, in: textView)
    context.coordinator.onEscape = onEscape
    return scrollView
  }

  static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
    coordinator.viewStateKeeper.finish()
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = scrollView.documentView as? NSTextView else { return }
    if textView.isEditable != isEditable { textView.isEditable = isEditable }
    context.coordinator.sync.update(
      attributedText, contentGeneration: contentGeneration, expectedText: expectedText, in: textView)
    context.coordinator.saveUndoBoundary.update(saveCount: saveCount, textView: textView)
    context.coordinator.onEscape = onEscape
    context.coordinator.setIndentation(indentSettings, text: textView.string)
    if context.coordinator.viewStateKeeper.make(jump), let jump {
      onJumpMade(jump.serial)
    }
    context.coordinator.apply(look, to: scrollView)
    // After the model's content is on screen, so a new font size is what this update leaves there.
    context.coordinator.apply(options, to: scrollView)
    if let ruler = scrollView.verticalRulerView as? LineNumberRulerView {
      ruler.invalidateLineNumbers()
      ruler.updateCurrentLine(from: textView)
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    /// Reports the text on screen to the model and puts the model's styling on screen — including
    /// when an input method's composition ends without posting a change.
    let sync: EditorTextSync
    let saveUndoBoundary: SaveUndoBoundary
    /// Puts the file's kept caret, selection and scroll position back, then keeps them current.
    let viewStateKeeper: EditorViewStateKeeper
    /// The text view's own colors before any theme touched it, to put back for a system look.
    var systemLook: SystemEditorLook?
    /// `CodeEditorView.onEscape`, kept current by each update.
    var onEscape: () -> Bool = { false }
    /// How this file indents: decided when the editor opens and when the settings change, never while
    /// typing, so a new file does not flip style at its second line.
    private var indentSettings = EditorIndentSettings()
    private var indentStyle = EditorIndentStyle(settings: EditorIndentSettings())
    private var hasIndentation = false
    private var appliedLook: EditorLook?
    private var appliedOptions: EditorViewOptions?

    init(
      onTextChange: @escaping (String, Int) -> Void, onViewStateChange: @escaping (EditorViewState) -> Void,
      saveCount: Int
    ) {
      sync = EditorTextSync(report: onTextChange)
      saveUndoBoundary = SaveUndoBoundary(saveCount: saveCount)
      viewStateKeeper = EditorViewStateKeeper(report: onViewStateChange)
    }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else { return }
      sync.textDidChange(in: textView)
      // The line count may have changed (lines added/removed), which can widen or narrow the gutter —
      // and the current-line highlight rect may have shifted with it.
      if let ruler = textView.enclosingScrollView?.verticalRulerView as? LineNumberRulerView {
        ruler.invalidateLineNumbers()
        ruler.updateCurrentLine(from: textView)
      }
      textView.setNeedsDisplay(textView.bounds)
    }

    /// Decides the file's indentation from `text` the first time and whenever the settings change.
    func setIndentation(_ settings: EditorIndentSettings, text: String) {
      guard !hasIndentation || settings != indentSettings else { return }
      hasIndentation = true
      indentSettings = settings
      indentStyle = EditorIndentation.style(for: text, settings: settings)
    }

    /// Esc in the text closes an open Find bar — here, not as a window-wide key, so Esc in a terminal
    /// still reaches the agent. Composing text and a closed bar keep Esc's own behavior. Tab, Shift-Tab
    /// and Return follow Settings ▸ Editor's indentation (`EditorIndentKeys`).
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      if EditorIndentKeys.handle(commandSelector, in: textView, style: indentStyle) { return true }
      return EditorEscapeKey.handle(commandSelector, in: textView, closeFindBar: onEscape)
    }

    /// The text view's own undo history, so ⌘Z never reaches a replaced view's actions and undo/redo
    /// can be reported to the model (NSTextView posts no text change for them).
    func undoManager(for view: NSTextView) -> UndoManager? {
      sync.undoManager
    }

    /// Fires on every caret/selection move (typing, arrow keys, mouse clicks, or a programmatic jump
    /// like find or go-to-line) — this is what keeps the current-line highlight and the gutter's
    /// emphasized line number tracking the caret.
    func textViewDidChangeSelection(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else { return }
      textView.setNeedsDisplay(textView.bounds)
      if let ruler = textView.enclosingScrollView?.verticalRulerView as? LineNumberRulerView {
        ruler.updateCurrentLine(from: textView)
      }
    }

    /// Puts `look` on the editor: a named theme's background, text, caret, selection and caret-line
    /// colors and its gutter colors, or the system's own for a nil palette (today's editor exactly);
    /// Light/Dark force the editor's appearance (A12 of the Settings plan). Only when it changed.
    func apply(_ look: EditorLook, to scrollView: NSScrollView) {
      guard look != appliedLook, let textView = scrollView.documentView as? HighlightingTextView,
        let systemLook
      else { return }
      appliedLook = look
      scrollView.appearance =
        look.forcesViewAppearance ? NSAppearance(named: look.appearance == .dark ? .darkAqua : .aqua) : nil
      if let palette = look.palette {
        textView.backgroundColor = palette.background.nsColor
        textView.textColor = palette.text.nsColor
        textView.insertionPointColor = palette.caret.nsColor
        textView.selectedTextAttributes = [.backgroundColor: palette.selection.nsColor]
        textView.currentLineTint = palette.currentLine.nsColor
      } else {
        systemLook.restore(textView)
        textView.currentLineTint = nil
      }
      (scrollView.verticalRulerView as? LineNumberRulerView)?.palette = look.palette
      textView.needsDisplay = true
    }

    /// Puts Settings ▸ Editor's options on the editor in place, only what changed. Never during an input
    /// method's composition, which a font change would commit; the next update applies them.
    func apply(_ options: EditorViewOptions, to scrollView: NSScrollView) {
      guard options != appliedOptions, let textView = scrollView.documentView as? NSTextView,
        !textView.hasMarkedText()
      else { return }
      options.apply(to: scrollView, replacing: appliedOptions)
      appliedOptions = options
      sync.fontFamily = options.fontFamily
      sync.tabSize = options.tabSize
    }
  }
}

/// An `NSTextView` that additionally paints a subtle, full-width highlight behind the line containing
/// the caret. Drawn ON TOP of `super`'s own background/selection paint at low alpha, never in place of
/// it — so it just tints whatever is already there instead of fighting `NSTextView`'s own background
/// drawing order. AppKit/`NSLayoutManager` geometry — not unit-tested (see `testing.md`'s jsdom-style
/// warning against faking a geometry claim); needs headed QA in light and dark mode.
final class HighlightingTextView: CompositionTrackingTextView {
  /// A named theme's caret-line tint; nil draws today's `labelColor` at 6 %.
  var currentLineTint: NSColor? {
    didSet { needsDisplay = true }
  }

  /// A plain click on the empty last line, or below it, puts the caret at the end (`EmptyLastLineClick`,
  /// QA pass 6 BUG-1): AppKit left it on the line above, at the click's column. Read after `super`,
  /// which tracks the mouse until it is released.
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    super.mouseDown(with: event)
    if let end = EmptyLastLineClick.caret(
      afterClickAt: point, in: self, clickCount: event.clickCount, modifiers: event.modifierFlags)
    {
      setSelectedRange(NSRange(location: end, length: 0))
    }
  }

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard let layoutManager else { return }

    var lineRect = currentLineRect(layoutManager: layoutManager)
    lineRect.origin.x = 0
    lineRect.origin.y += textContainerInset.height
    lineRect.size.width = max(bounds.width, lineRect.maxX)
    guard lineRect.intersects(rect) else { return }

    (currentLineTint ?? NSColor.labelColor.withAlphaComponent(0.06)).setFill()
    lineRect.fill(using: .sourceOver)
  }

  /// The line-fragment rect (in text-container coordinates, before the `textContainerInset` offset)
  /// for the line the caret currently sits in. Falls back gracefully — never crashes on an
  /// out-of-bounds glyph index — for the edge cases plain glyph lookup does not cover directly: an
  /// empty document, and the caret sitting on the phantom empty line after a trailing newline (which
  /// `NSLayoutManager` tracks as its "extra" line fragment rather than a normal glyph line).
  private func currentLineRect(layoutManager: NSLayoutManager) -> NSRect {
    let content = string as NSString
    let length = content.length
    let fallbackHeight = (font ?? NSFont.systemFont(ofSize: 13)).boundingRectForFont.height + 4

    guard length > 0 else {
      return NSRect(x: 0, y: 0, width: bounds.width, height: fallbackHeight)
    }

    let caret = min(max(selectedRange().location, 0), length)
    let lineRange = content.lineRange(for: NSRange(location: caret, length: 0))
    let glyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)

    if glyphRange.length > 0 {
      return layoutManager.lineFragmentUsedRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
    }
    if !layoutManager.extraLineFragmentRect.isEmpty {
      return layoutManager.extraLineFragmentRect
    }
    guard layoutManager.numberOfGlyphs > 0 else {
      return NSRect(x: 0, y: 0, width: bounds.width, height: fallbackHeight)
    }
    return layoutManager.lineFragmentUsedRect(
      forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil)
  }
}
