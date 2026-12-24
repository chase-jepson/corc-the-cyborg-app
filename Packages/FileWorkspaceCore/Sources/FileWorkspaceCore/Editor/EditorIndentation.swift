import Foundation

/// Settings ▸ Editor's indentation rules as the editor sees them (#70, CT-267): VS Code's own defaults
/// and behaviour. Plain values in, plain values out; `CodeEditorView` only carries them to the text view.
public struct EditorIndentSettings: Equatable, Sendable {
  public var tabSize: Int
  public var insertsSpaces: Bool
  /// An opened file keeps the indentation it already uses.
  public var detectsIndentation: Bool

  /// A new file: 4 spaces, and detection on.
  public init(tabSize: Int = 4, insertsSpaces: Bool = true, detectsIndentation: Bool = true) {
    self.tabSize = max(1, tabSize)
    self.insertsSpaces = insertsSpaces
    self.detectsIndentation = detectsIndentation
  }
}

/// How one file indents: spaces (`width` of them per level) or a tab character per level.
public struct EditorIndentStyle: Equatable, Sendable {
  public let usesSpaces: Bool
  /// Spaces per level, and the width a tab character is shown at.
  public let width: Int

  public init(usesSpaces: Bool, width: Int) {
    self.usesSpaces = usesSpaces
    self.width = max(1, width)
  }

  /// One level of indent as text.
  public var unit: String { usesSpaces ? String(repeating: " ", count: width) : "\t" }

  /// The style a file with no indentation of its own gets: the settings.
  public init(settings: EditorIndentSettings) {
    self.init(usesSpaces: settings.insertsSpaces, width: settings.tabSize)
  }
}

public enum EditorIndentation {
  /// Lines looked at. A long file shows its indentation long before this.
  static let maxLinesRead = 10_000
  /// VS Code's order for the widths it will guess: on a tie, the earlier one wins.
  static let guessedWidths = [2, 4, 6, 8, 3, 5, 7]

  /// The style `text` should indent with. With detection off, or when the text shows no indentation
  /// (or as many tab lines as space lines), the settings decide. Otherwise it follows VS Code's
  /// detector: more tab-indented lines than space-indented ones means tabs; more space-indented lines
  /// means spaces at the most common step between neighbouring lines (the settings' width when no step
  /// is found). Only the first `maxLinesRead` lines are walked, and the text is never copied or split.
  public static func style(for text: String, settings: EditorIndentSettings) -> EditorIndentStyle {
    let fallback = EditorIndentStyle(settings: settings)
    guard settings.detectsIndentation else { return fallback }
    var tabLines = 0
    var spaceLines = 0
    var steps: [Int: Int] = [:]
    var previous = LineIndent.empty
    walkLines(of: text, limit: maxLinesRead) { line in
      if line.isBlank { return }
      if line.startsWithTab { tabLines += 1 } else if line.spaces > 1 { spaceLines += 1 }
      if previous.isSpacesOnly, line.isSpacesOnly, previous.spaces != line.spaces {
        steps[abs(previous.spaces - line.spaces), default: 0] += 1
      }
      previous = line
    }
    if tabLines > spaceLines { return EditorIndentStyle(usesSpaces: false, width: settings.tabSize) }
    guard spaceLines > tabLines else { return fallback }
    var best = settings.tabSize
    var bestCount = 0
    for width in guessedWidths {
      let count = steps[width] ?? 0
      if count > bestCount {
        best = width
        bestCount = count
      }
    }
    return EditorIndentStyle(usesSpaces: true, width: best)
  }

  /// How many lines `style(for:settings:)` reads of `text`: at most `maxLinesRead`. For the cap's test.
  static func linesRead(in text: String) -> Int {
    var count = 0
    walkLines(of: text, limit: maxLinesRead) { _ in count += 1 }
    return count
  }

  /// One line's leading whitespace, counted.
  private struct LineIndent {
    var spaces = 0
    var tabs = 0
    var startsWithTab = false
    var isBlank = true
    var isSpacesOnly: Bool { !isBlank && tabs == 0 }

    static let empty = LineIndent()
  }

  /// A line end as `NSString` counts it: LF, CR (alone or before LF), U+2028, U+2029, U+0085.
  private static func isLineEnd(_ unit: UTF16.CodeUnit) -> Bool {
    unit == 10 || unit == 13 || unit == 0x2028 || unit == 0x2029 || unit == 0x85
  }

  /// Visits up to `limit` lines of `text` in one pass over its UTF-16 units.
  private static func walkLines(of text: String, limit: Int, _ visit: (LineIndent) -> Void) {
    let units = text.utf16
    var index = units.startIndex
    var visited = 0
    while index < units.endIndex, visited < limit {
      var line = LineIndent()
      var isFirst = true
      while index < units.endIndex {
        let unit = units[index]
        if unit == 32 {
          line.spaces += 1
        } else if unit == 9 {
          line.tabs += 1
          if isFirst { line.startsWithTab = true }
        } else {
          break
        }
        isFirst = false
        index = units.index(after: index)
      }
      if index < units.endIndex, !isLineEnd(units[index]) { line.isBlank = false }
      while index < units.endIndex, !isLineEnd(units[index]) { index = units.index(after: index) }
      if index < units.endIndex {
        let end = units[index]
        index = units.index(after: index)
        if end == 13, index < units.endIndex, units[index] == 10 { index = units.index(after: index) }
      }
      visited += 1
      visit(line)
    }
  }

  // MARK: Keys

  /// One text change and the selection to leave behind (in the text after the change).
  public struct Edit: Equatable, Sendable {
    public let range: NSRange
    public let replacement: String
    public let selection: NSRange
  }

  /// Tab. A caret or a selection inside one line becomes the next tab stop (spaces up to a multiple
  /// of the width, or a tab character). A selection over several lines, or over a whole line's text,
  /// indents each of those lines.
  public static func tab(in text: String, selection: NSRange, style: EditorIndentStyle) -> Edit {
    let content = text as NSString
    let line = lineBounds(containing: selection.location, in: content)
    let staysInLine = NSMaxRange(selection) <= line.contentsEnd
    let coversLine = selection.length > 0 && selection.location == line.start && NSMaxRange(selection) == line.contentsEnd
    if staysInLine, !coversLine {
      let column = selection.location - line.start
      let insert = style.usesSpaces ? String(repeating: " ", count: style.width - column % style.width) : "\t"
      return Edit(
        range: selection, replacement: insert,
        selection: NSRange(location: selection.location + insert.utf16.count, length: 0))
    }
    return changeLines(in: content, selection: selection) { line in
      line.isEmpty ? 0 : style.unit.utf16.count
    } edit: { line in
      line.isEmpty ? line : style.unit + line
    }
  }

  /// Shift-Tab: takes one level off each line the selection touches — a tab character, or up to
  /// `width` spaces.
  public static func backtab(in text: String, selection: NSRange, style: EditorIndentStyle) -> Edit {
    changeLines(in: text as NSString, selection: selection) { line in
      -backtabRemoved(from: line, width: style.width)
    } edit: { line in
      String(line.dropFirst(backtabRemoved(from: line, width: style.width)))
    }
  }

  private static func backtabRemoved(from line: String, width: Int) -> Int {
    if line.hasPrefix("\t") { return 1 }
    return min(line.prefix { $0 == " " }.count, width)
  }

  /// Return: the new line starts with the indentation of the line the caret is on (VS Code's
  /// default auto indent keeps the previous line's level).
  public static func newline(in text: String, selection: NSRange) -> String {
    let content = text as NSString
    let lineStart = lineBounds(containing: selection.location, in: content).start
    let beforeCaret = content.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
    return "\n" + String(beforeCaret.prefix { $0 == " " || $0 == "\t" })
  }

  private struct LineBounds {
    let start: Int
    let contentsEnd: Int
    let end: Int
  }

  private static func lineBounds(containing location: Int, in content: NSString) -> LineBounds {
    var start = 0
    var end = 0
    var contentsEnd = 0
    content.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
    return LineBounds(start: start, contentsEnd: contentsEnd, end: end)
  }

  /// Applies `edit` to the text of each whole line the selection touches (line ends are kept as they
  /// are). `delta` says by how many UTF-16 units `edit` grows (+) or shrinks (-) a line at its start.
  /// The selection is carried through: each end moves by the changes on the lines before it, and on its
  /// own line by the change at the line start (an end inside removed text goes to the line start). A
  /// selection that ends at a line start leaves that line out, as VS Code does.
  private static func changeLines(
    in content: NSString, selection: NSRange, delta: (String) -> Int, edit: (String) -> String
  ) -> Edit {
    let first = lineBounds(containing: selection.location, in: content)
    let lastPosition = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
    let last = lineBounds(containing: lastPosition, in: content)
    let block = NSRange(location: first.start, length: last.end - first.start)
    var lines: [(start: Int, delta: Int)] = []
    var replacement = ""
    var position = block.location
    while position < NSMaxRange(block) {
      let bounds = lineBounds(containing: position, in: content)
      let text = content.substring(with: NSRange(location: bounds.start, length: bounds.contentsEnd - bounds.start))
      let terminator = content.substring(with: NSRange(location: bounds.contentsEnd, length: bounds.end - bounds.contentsEnd))
      replacement += edit(text) + terminator
      lines.append((bounds.start, delta(text)))
      position = bounds.end
    }
    func moved(_ point: Int) -> Int {
      var shift = 0
      for line in lines {
        if point < line.start { break }
        shift += line.delta >= 0 ? line.delta : -min(point - line.start, -line.delta)
      }
      return point + shift
    }
    let start = moved(selection.location)
    let end = moved(NSMaxRange(selection))
    return Edit(range: block, replacement: replacement, selection: NSRange(location: start, length: end - start))
  }
}
