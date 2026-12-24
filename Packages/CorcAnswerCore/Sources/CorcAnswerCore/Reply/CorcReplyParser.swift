import Foundation

/// A model's reply is untrusted text (plan §4.5, item 10). It becomes plain text with no control,
/// format or replacement characters; lines that look like tool markup are dropped (P0 C7: fake
/// `<parameter …>` / `</invoke>` lines); the `Help:` line becomes topic buttons from the catalog only;
/// the rest is capped. Nothing in a reply can become an action.
public enum CorcReplyParser {
  public static let maximumLength = 1_200
  public static let maximumTopics = 3
  static let helpPrefix = "help:"

  /// The reply as Corc shows it, or nil when nothing usable is left (bad output). `catalog`: every Help
  /// topic id; `fallbackTopics`: the ranking's best topics, used when the reply names no known one.
  public static func parse(_ raw: String, catalog: Set<String>, fallbackTopics: [String]) -> CorcReply? {
    let lines = CorcText.withoutControlCharacters(raw, keepingNewlines: true)
      .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let named = lines.last(where: isHelpLine).map { topicIDs(in: $0, catalog: catalog) } ?? []
    let kept = lines.filter { !isHelpLine($0) && !isMarkup($0) }
    let text = joined(kept)
    guard !text.isEmpty else { return nil }
    return CorcReply(
      text: capped(text), topicIDs: named.isEmpty ? Array(fallbackTopics.prefix(maximumTopics)) : named)
  }

  /// `Help: a, b` — in any case, with Markdown emphasis around the word or not.
  static func isHelpLine(_ line: String) -> Bool {
    plainLine(line).lowercased().hasPrefix(helpPrefix)
  }

  /// The known ids on a Help line, in order, once each, at most `maximumTopics`.
  static func topicIDs(in line: String, catalog: Set<String>) -> [String] {
    let list = plainLine(line).dropFirst(helpPrefix.count)
    var ids: [String] = []
    for word in list.split(whereSeparator: { ",;/ ".contains($0) }) {
      let id = word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".:()[]<>'\"").union(.whitespaces))
      guard catalog.contains(id), !ids.contains(id) else { continue }
      ids.append(id)
      if ids.count == maximumTopics { break }
    }
    return ids
  }

  /// A closing tag, an opening tag with an attribute, or a line that is one tag alone.
  static func isMarkup(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return markupPatterns.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
  }

  private static let markupPatterns = [
    #"</[A-Za-z_][A-Za-z0-9_:.-]*\s*>"#,
    #"<[A-Za-z_][A-Za-z0-9_:.-]*\s+[A-Za-z_][A-Za-z0-9_:.-]*\s*="#,
    #"^<[^<>]+>$"#,
  ]

  /// The line without Markdown emphasis or code marks, trimmed.
  private static func plainLine(_ line: String) -> String {
    line.filter { !"*_`".contains($0) }.trimmingCharacters(in: .whitespaces)
  }

  /// Lines trimmed at both ends, with at most one blank line between paragraphs.
  private static func joined(_ lines: [String]) -> String {
    var out: [String] = []
    for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) {
      if line.isEmpty, out.last?.isEmpty ?? true { continue }
      out.append(line)
    }
    while out.last?.isEmpty == true { out.removeLast() }
    return out.joined(separator: "\n")
  }

  /// At most `maximumLength` characters, cut at a space, with an ellipsis.
  private static func capped(_ text: String) -> String {
    guard text.count > maximumLength else { return text }
    let head = text.prefix(maximumLength - 1)
    let cut = head.lastIndex(where: { $0 == " " || $0 == "\n" }).map { head[..<$0] } ?? head
    return cut.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
  }
}

/// The App's own pane names, put back into a shown answer (item 9): the prompt only ever says "pane 2".
public enum CorcPaneNames {
  /// `text` with each "pane N" whose N is in `names` written as `pane "<name>"` (the voice guide's
  /// form). Call it on a parsed reply, right before it is shown — never on anything sent to a model.
  public static func swapped(_ text: String, names: [Int: String]) -> String {
    guard let pattern = try? NSRegularExpression(pattern: #"\b([Pp])ane ([0-9]{1,3})\b"#) else { return text }
    let source = text as NSString
    let out = NSMutableString(string: source)
    for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
      guard let number = Int(source.substring(with: match.range(at: 2))), let name = names[number] else { continue }
      let shown = CorcText.withoutControlCharacters(name, keepingNewlines: false)
      out.replaceCharacters(in: match.range, with: "\(source.substring(with: match.range(at: 1)))ane \"\(shown)\"")
    }
    return out as String
  }
}
