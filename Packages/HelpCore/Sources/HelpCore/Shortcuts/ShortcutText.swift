/// A piece of a table cell drawn as key caps: a key combination, or the text between two.
public enum KeyCapToken: Equatable, Sendable {
  case key(String)
  case separator(String)
}

/// Reads shortcut glyphs in Help text.
public enum ShortcutText {
  private static let modifierGlyphs: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
  private static let keyNames = ["Return", "Esc", "Delete", "Tab", "Space"]
  private static let separators = [" / ", "–", ", ", " or ", " then "]

  /// Every shortcut written with modifier glyphs in `text`: `⌘P`, `⇧⌘F`, a range `⌘1–⌘9`, and any
  /// wrong spelling such as `⌘⇧F` or `⌘-click`. A glyph followed by a space (the key itself, not a
  /// shortcut) is skipped.
  public static func glyphRuns(in text: String) -> [String] {
    let characters = Array(text)
    var runs: [String] = []
    var index = 0
    while index < characters.count {
      guard let (run, end) = glyphRun(in: characters, at: index) else {
        index += 1
        continue
      }
      var whole = run
      var next = end
      if next < characters.count, characters[next] == "–",
        let (second, secondEnd) = glyphRun(in: characters, at: next + 1)
      {
        whole += "–" + second
        next = secondEnd
      }
      runs.append(whole)
      index = next
    }
    return runs
  }

  /// The display strings the catalog knows: every chord and every entry (`⌘1–⌘9`).
  public static var catalogDisplays: Set<String> {
    Set(ShortcutCatalog.entries.flatMap { [$0.display] + $0.chords.map(\.display) })
  }

  /// The cell as key caps when it holds only shortcuts joined by separators (`⌘G / ⇧⌘G`,
  /// `⌘1–⌘9`, `Return`); nil for ordinary text.
  public static func keyCapTokens(_ text: String) -> [KeyCapToken]? {
    var rest = Substring(text)
    var tokens: [KeyCapToken] = []
    while true {
      guard let chord = leadingChord(rest) else { return nil }
      tokens.append(.key(String(chord)))
      rest = rest.dropFirst(chord.count)
      if rest.isEmpty { return tokens }
      guard let separator = separators.first(where: { rest.hasPrefix($0) }) else { return nil }
      tokens.append(.separator(separator))
      rest = rest.dropFirst(separator.count)
    }
  }

  /// A run starting at `start`: one or more modifier glyphs, then one key character.
  private static func glyphRun(in characters: [Character], at start: Int) -> (String, Int)? {
    var index = start
    while index < characters.count, modifierGlyphs.contains(characters[index]) { index += 1 }
    guard index > start, index < characters.count, !characters[index].isWhitespace else { return nil }
    return (String(characters[start...index]), index + 1)
  }

  /// A chord at the start of `text`: glyph modifiers and one key, or a bare key name.
  private static func leadingChord(_ text: Substring) -> Substring? {
    let modifiers = text.prefix { modifierGlyphs.contains($0) }
    let afterModifiers = text.dropFirst(modifiers.count)
    if let name = keyNames.first(where: { afterModifiers.hasPrefix($0) }) {
      return text.prefix(modifiers.count + name.count)
    }
    guard !modifiers.isEmpty, let key = afterModifiers.first, !key.isWhitespace else { return nil }
    return text.prefix(modifiers.count + 1)
  }
}

extension ShortcutCatalog {
  /// The generated body of Help ▸ Keyboard Shortcuts: per scope, a heading, its intro and a table
  /// of keys, command and details.
  public static func helpBlocks(for entries: [ShortcutEntry] = entries) -> [HelpBlock] {
    ShortcutScope.allCases.flatMap { scope -> [HelpBlock] in
      let rows = entries.filter { $0.scope == scope }
      guard !rows.isEmpty else { return [] }
      return [
        .heading(level: 2, text: HelpInline(plain: scope.title)),
        .paragraph(HelpInline(plain: scope.intro)),
        .table(
          HelpTable(
            header: ["Keys", "Command", "Details"].map(HelpInline.init(plain:)),
            rows: rows.map { entry in
              [entry.display, entry.title, entry.detail].map(HelpInline.init(plain:))
            })),
      ]
    }
  }
}
