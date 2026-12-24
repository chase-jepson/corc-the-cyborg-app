import AppKit
import Foundation

/// The nil-highlight fallback (locked constraint): when `SyntaxHighlighting` can't or won't style a
/// file, it renders as plain, unstyled, monospaced text rather than blank or an error. Its color is the
/// dynamic `NSColor.textColor`, never a fixed one, so plain text reads in light and dark mode alike.
public enum PlainTextStyler: Sendable {
  public static func attributedString(
    for text: String, fontSize: CGFloat = EditorStyle.defaultFontSize, fontFamily: String? = nil,
    tabSize: Int = 4
  ) -> NSAttributedString {
    let font = EditorStyle.font(ofSize: fontSize, family: fontFamily)
    return NSAttributedString(
      string: text,
      attributes: [
        .font: font,
        .paragraphStyle: EditorStyle.paragraphStyle(tabSize: tabSize, font: font),
        .foregroundColor: NSColor.textColor,
      ])
  }

  /// Plain text in `style`: its font size and text color (a named theme's, or the dynamic one).
  public static func attributedString(for text: String, style: EditorStyle) -> NSAttributedString {
    NSAttributedString(
      string: text,
      attributes: [
        .font: style.font,
        .paragraphStyle: style.paragraphStyle,
        .foregroundColor: style.textColor,
      ])
  }
}
