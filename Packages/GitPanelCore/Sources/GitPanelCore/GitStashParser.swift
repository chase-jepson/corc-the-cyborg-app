import Foundation

/// Parses `git stash list --pretty=format:'%gd\u{1f}%s\u{0}'` output — same NUL-record /
/// unit-separator-field scheme as `GitLogParser`, with one leading field (`%gd`, the reflog
/// selector like `"stash@{0}"`) before the free-text subject.
public enum GitStashParser {
  public static func parse(_ raw: Data) -> [GitStashEntry] {
    raw.split(separator: 0x00).compactMap(Self.parseRecord)
  }

  private static func parseRecord(_ chunk: Data.SubSequence) -> GitStashEntry? {
    guard let text = String(data: Data(chunk), encoding: .utf8) else { return nil }
    let trimmed = text.trimmingCharacters(in: .newlines)
    guard let separatorIndex = trimmed.firstIndex(of: "\u{1f}") else { return nil }
    let reference = String(trimmed[trimmed.startIndex..<separatorIndex])
    guard !reference.isEmpty else { return nil }
    let subject = String(trimmed[trimmed.index(after: separatorIndex)...])
    return GitStashEntry(reference: reference, subject: subject)
  }
}
