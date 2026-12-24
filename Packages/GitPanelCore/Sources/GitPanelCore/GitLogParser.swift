import Foundation

/// Parses `git log --pretty=format:'%H\u{1f}%an\u{1f}%aI\u{1f}%s\u{0}'` output. NUL is the record
/// terminator — a commit message can never contain a NUL byte (git's object format is
/// NUL-terminated internally), so unlike the field delimiter this is a hard guarantee, not just a
/// practical one. Git also inserts a "\n" between one record's NUL and the next record's hash
/// (though not after the final record) — trimmed off per record below.
public enum GitLogParser {
  public static func parse(_ raw: Data) -> [GitLogEntry] {
    raw.split(separator: 0x00).compactMap(Self.parseRecord)
  }

  private static func parseRecord(_ chunk: Data.SubSequence) -> GitLogEntry? {
    guard let text = String(data: Data(chunk), encoding: .utf8) else { return nil }
    let trimmed = text.trimmingCharacters(in: .newlines)
    guard let (fields, subject) = Self.splitFields(trimmed, leadingCount: 3) else { return nil }
    let hash = fields[0]
    guard !hash.isEmpty else { return nil }
    return GitLogEntry(hash: hash, author: fields[1], date: Self.parseDate(fields[2]), subject: subject)
  }

  private static func parseDate(_ field: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: field)
  }

  /// Splits `token` on the first `leadingCount` unit-separator characters, returning those fields
  /// plus the (possibly delimiter-containing) remainder as the last field. Mirrors
  /// `GitStatusParser.splitFields`'s "fixed leading fields, remainder is free text" approach — the
  /// same technique that keeps a path containing a space unambiguous there keeps a subject
  /// containing a stray delimiter unambiguous here.
  private static func splitFields(_ token: String, leadingCount: Int) -> (fields: [String], remainder: String)? {
    var fields: [String] = []
    var rest = Substring(token)
    for _ in 0..<leadingCount {
      guard let separatorIndex = rest.firstIndex(of: "\u{1f}") else { return nil }
      fields.append(String(rest[rest.startIndex..<separatorIndex]))
      rest = rest[rest.index(after: separatorIndex)...]
    }
    return (fields, String(rest))
  }
}
