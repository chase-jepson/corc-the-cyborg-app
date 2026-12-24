import AppKit
import Foundation

/// One gutter label: a 1-based line number, the band of the line's first line fragment, and the y
/// of that fragment's text baseline — where the number's own baseline belongs.
public struct LineNumberLabel: Equatable, Sendable {
  public let number: Int
  public let lineTop: CGFloat
  public let lineHeight: CGFloat
  public let baseline: CGFloat

  public init(number: Int, lineTop: CGFloat, lineHeight: CGFloat, baseline: CGFloat) {
    self.number = number
    self.lineTop = lineTop
    self.lineHeight = lineHeight
    self.baseline = baseline
  }
}

/// The numbering half of the editor gutter: given a text view's live layout and a rect, which line
/// numbers go at which y. Line boundaries follow the same `NSString` convention `GoToLine` uses (LF,
/// CRLF, and CR are each one terminator; a trailing newline exposes one more, empty, final line).
public enum LineNumberLayout {
  /// Labels for every line whose first line fragment intersects `rect`, top to bottom. `rect` and
  /// every label's y are in the TEXT VIEW's coordinates; a gutter that does not scroll with the text
  /// must convert both ways. Walks only the lines in `rect`, so a redraw costs the visible lines, not
  /// the whole file. A wrapped line gets one label, on its first fragment.
  @MainActor
  public static func labels(
    of textView: NSTextView, in rect: NSRect, lines: LineStartIndex, emptyLineHeight: CGFloat
  ) -> [LineNumberLabel] {
    guard let layoutManager = textView.layoutManager, let container = textView.textContainer else {
      return []
    }
    let content = textView.string as NSString
    let length = content.length
    let origin = textView.textContainerOrigin

    func label(_ number: Int, _ fragment: NSRect, baselineOffset: CGFloat) -> LineNumberLabel? {
      let top = fragment.minY + origin.y
      guard top + fragment.height >= rect.minY, top <= rect.maxY else { return nil }
      return LineNumberLabel(
        number: number, lineTop: top, lineHeight: fragment.height, baseline: top + baselineOffset)
    }

    let containerRect = rect.offsetBy(dx: -origin.x, dy: -origin.y)
    let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: containerRect, in: container)
    // A rect wholly below the last glyph line (the empty final line, or the inset under the text)
    // holds no glyphs, and the empty glyph range points back at glyph 0. Start at the end instead:
    // walking from line 1 would look up the layout of every line in the file.
    let isBelowLastLine: Bool = {
      guard visibleGlyphs.length == 0, layoutManager.numberOfGlyphs > 0 else { return false }
      let lastLine = layoutManager.lineFragmentRect(
        forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil)
      return containerRect.minY >= lastLine.maxY
    }()
    let firstCharacter =
      isBelowLastLine
      ? length : min(layoutManager.characterIndexForGlyph(at: visibleGlyphs.location), length)
    var index = content.lineRange(for: NSRange(location: firstCharacter, length: 0)).location
    var number = lines.lineNumber(containing: index)
    var labels: [LineNumberLabel] = []

    while index < length {
      let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
      let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
      if fragment.minY + origin.y > rect.maxY { return labels }
      // A glyph's location is its baseline point, relative to its line fragment's top.
      let baselineOffset = layoutManager.location(forGlyphAt: glyphIndex).y
      if let visible = label(number, fragment, baselineOffset: baselineOffset) {
        labels.append(visible)
      }

      let lineEnd = NSMaxRange(content.lineRange(for: NSRange(location: index, length: 0)))
      guard lineEnd > index else { return labels }
      index = lineEnd
      number += 1
    }

    // A trailing newline (or an empty file) exposes one more, empty, reachable final line — the
    // layout manager's "extra" fragment. Matches `GoToLine`. It has no glyph, so its baseline comes
    // from the font the next keystroke would use.
    let typingFont =
      textView.typingAttributes[.font] as? NSFont ?? textView.font ?? NSFont.systemFont(ofSize: 0)
    let emptyBaseline = layoutManager.defaultBaselineOffset(for: typingFont)
    let extra = layoutManager.extraLineFragmentRect
    if !extra.isEmpty {
      if let visible = label(number, extra, baselineOffset: emptyBaseline) { labels.append(visible) }
    } else if length == 0 {
      let fallback = NSRect(x: 0, y: 0, width: 0, height: emptyLineHeight)
      if let visible = label(1, fallback, baselineOffset: emptyBaseline) { labels.append(visible) }
    }
    return labels
  }
}
