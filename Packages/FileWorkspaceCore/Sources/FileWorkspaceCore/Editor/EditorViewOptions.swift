import AppKit

/// Settings ▸ Editor's view options (settings plan SH3): the font family and size, line wrapping and the line-number
/// gutter. They go onto the editor's views in place — the same text view keeps its text, caret, scroll
/// position and undo history — so changing a setting never costs an unsaved edit.
public struct EditorViewOptions: Equatable, Sendable {
  public var fontSize: CGFloat
  /// The font family; nil is the system monospaced font.
  public var fontFamily: String?
  /// Columns a tab character draws as (Settings ▸ Editor ▸ Tab size).
  public var tabSize: Int
  public var wrapsLines: Bool
  public var showsLineNumbers: Bool

  /// The editor from before Settings: 13 pt, wrapped, with line numbers.
  public init(
    fontSize: CGFloat = EditorStyle.defaultFontSize, wrapsLines: Bool = true, showsLineNumbers: Bool = true,
    fontFamily: String? = nil, tabSize: Int = 4
  ) {
    self.fontSize = fontSize
    self.fontFamily = fontFamily
    self.tabSize = max(1, tabSize)
    self.wrapsLines = wrapsLines
    self.showsLineNumbers = showsLineNumbers
  }

  /// Puts the options on an editor: `scrollView`'s document view is its text view, and its vertical ruler
  /// its `LineNumberRulerView`. Only what differs from `previous` changes; nil sets everything.
  ///
  /// The text view's font is set only when its text is at another size or family: the font setter
  /// restyles the whole text in one plain font, dropping the highlight's bold runs until the model
  /// restyles it (which it does after a size or family change).
  @MainActor
  public func apply(to scrollView: NSScrollView, replacing previous: EditorViewOptions?) {
    guard let textView = scrollView.documentView as? NSTextView else { return }
    if previous?.fontSize != fontSize || previous?.fontFamily != fontFamily {
      let font = EditorStyle.font(ofSize: fontSize, family: fontFamily)
      if textView.font?.pointSize != fontSize || textView.font?.familyName != font.familyName { textView.font = font }
      (scrollView.verticalRulerView as? LineNumberRulerView)?.editorFontSize = fontSize
    }
    if previous?.fontSize != fontSize || previous?.fontFamily != fontFamily || previous?.tabSize != tabSize {
      // What a new character draws with: a tab as wide as Tab size says, in the font now set. The
      // existing text takes it from the model's restyle (`EditorStyle.paragraphStyle`).
      let paragraph = EditorStyle.paragraphStyle(
        tabSize: tabSize, font: EditorStyle.font(ofSize: fontSize, family: fontFamily))
      textView.defaultParagraphStyle = paragraph
      textView.typingAttributes[.paragraphStyle] = paragraph
    }
    if previous?.wrapsLines != wrapsLines {
      Self.setWrapping(wrapsLines, of: textView, in: scrollView)
    }
    if previous?.showsLineNumbers != showsLineNumbers {
      scrollView.rulersVisible = showsLineNumbers
    }
  }

  /// Wrapped: the text is as wide as the visible area and long lines wrap. Not wrapped: each line is one
  /// line however long, and a horizontal scroller appears when a line is wider than the view.
  @MainActor
  private static func setWrapping(_ wraps: Bool, of textView: NSTextView, in scrollView: NSScrollView) {
    guard let container = textView.textContainer else { return }
    // The ruler is a content inset of the clip view: the text column is the width inside the insets.
    let insets = scrollView.contentView.contentInsets
    let visibleWidth = scrollView.contentSize.width - insets.left - insets.right
    scrollView.hasHorizontalScroller = !wraps
    textView.isHorizontallyResizable = !wraps
    textView.autoresizingMask = wraps ? [.width] : [.width, .height]
    container.widthTracksTextView = wraps
    if wraps {
      textView.setFrameSize(NSSize(width: visibleWidth, height: textView.frame.height))
      container.containerSize = NSSize(
        width: max(0, visibleWidth - 2 * textView.textContainerInset.width), height: .greatestFiniteMagnitude)
    } else {
      container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    }
    textView.sizeToFit()
  }
}
