import Foundation

/// Parses `git status --porcelain=v2 --branch -z` output. Porcelain v2 is git's stable,
/// machine-parseable status format (unlike the human-format `-s` output, its field layout is a
/// documented contract git will not silently change).
///
/// Wire format recap (with `-z`): the whole stream is NUL-delimited "tokens". Header lines
/// (`# ...`), ordinary ("1 ...") and unmerged ("u ...") records are each exactly one token — the
/// path is the record's last space-separated field and may itself contain spaces (unescaped under
/// `-z`), so it must be taken as the REMAINDER after the fixed leading fields, not just the next
/// space-delimited word. Rename/copy ("2 ...") records are the one exception: the token ends at the
/// (new) path, and the SOURCE path follows as a separate token.
public enum GitStatusParser {
  public static func parse(_ raw: Data) -> GitStatusSnapshot {
    let tokens = raw.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }

    var oid: String?
    var headName: String?
    var upstream: String?
    var ahead = 0
    var behind = 0
    var entries: [GitStatusEntry] = []

    var index = tokens.startIndex
    while index < tokens.endIndex {
      let token = tokens[index]
      index += 1

      if token.hasPrefix("# branch.oid ") {
        oid = String(token.dropFirst("# branch.oid ".count))
      } else if token.hasPrefix("# branch.head ") {
        headName = String(token.dropFirst("# branch.head ".count))
      } else if token.hasPrefix("# branch.upstream ") {
        upstream = String(token.dropFirst("# branch.upstream ".count))
      } else if token.hasPrefix("# branch.ab ") {
        (ahead, behind) = Self.parseAheadBehind(String(token.dropFirst("# branch.ab ".count)))
      } else if token.hasPrefix("1 ") {
        if let entry = Self.parseOrdinary(token) { entries.append(.tracked(entry)) }
      } else if token.hasPrefix("2 ") {
        guard index < tokens.endIndex else { continue }
        let originalPath = tokens[index]
        index += 1
        if let entry = Self.parseRenameOrCopy(token, originalPath: originalPath) {
          entries.append(.tracked(entry))
        }
      } else if token.hasPrefix("u ") {
        if let entry = Self.parseUnmerged(token) { entries.append(.tracked(entry)) }
      } else if token.hasPrefix("? ") {
        entries.append(.untracked(path: String(token.dropFirst(2))))
      }
      // Any other prefix (e.g. "!" ignored, which this command never requests, or a future
      // record kind) is skipped rather than treated as an error — one line we don't yet
      // understand shouldn't blank out an otherwise-valid status snapshot.
    }

    let branch = GitBranchStatus(oid: oid, headName: headName, upstream: upstream, ahead: ahead, behind: behind)
    return GitStatusSnapshot(branch: branch, entries: entries)
  }

  /// "+N -M" -> (N, M). Missing/malformed defaults to (0, 0).
  private static func parseAheadBehind(_ field: String) -> (Int, Int) {
    var ahead = 0
    var behind = 0
    for part in field.split(separator: " ") {
      if part.hasPrefix("+"), let value = Int(part.dropFirst()) { ahead = value }
      else if part.hasPrefix("-"), let value = Int(part.dropFirst()) { behind = value }
    }
    return (ahead, behind)
  }

  /// "1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>" — 8 leading fields, path is the remainder.
  private static func parseOrdinary(_ token: String) -> GitTrackedChange? {
    guard let (fields, path) = Self.splitFields(token, leadingCount: 8) else { return nil }
    let xy = fields[1]
    guard xy.count == 2, let x = xy.first, let y = xy.dropFirst().first,
          let indexStatus = GitStatusLetter(rawValue: x), let worktreeStatus = GitStatusLetter(rawValue: y)
    else { return nil }
    return GitTrackedChange(indexStatus: indexStatus, worktreeStatus: worktreeStatus, path: path)
  }

  /// "2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <Xscore> <path>" — 9 leading fields, path is the
  /// remainder of THIS token; `originalPath` is the separately-passed next token, verbatim.
  private static func parseRenameOrCopy(_ token: String, originalPath: String) -> GitTrackedChange? {
    guard let (fields, path) = Self.splitFields(token, leadingCount: 9) else { return nil }
    let xy = fields[1]
    guard xy.count == 2, let x = xy.first, let y = xy.dropFirst().first,
          let indexStatus = GitStatusLetter(rawValue: x), let worktreeStatus = GitStatusLetter(rawValue: y)
    else { return nil }
    let scoreField = fields[8]  // e.g. "R100" or "C100"
    let score = Int(scoreField.dropFirst())
    return GitTrackedChange(
      indexStatus: indexStatus, worktreeStatus: worktreeStatus, path: path,
      originalPath: originalPath, renameScore: score)
  }

  /// "u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>" — 10 leading fields.
  private static func parseUnmerged(_ token: String) -> GitTrackedChange? {
    guard let (fields, path) = Self.splitFields(token, leadingCount: 10) else { return nil }
    let xy = fields[1]
    guard xy.count == 2, let x = xy.first, let y = xy.dropFirst().first,
          let indexStatus = GitStatusLetter(rawValue: x), let worktreeStatus = GitStatusLetter(rawValue: y)
    else { return nil }
    return GitTrackedChange(indexStatus: indexStatus, worktreeStatus: worktreeStatus, path: path)
  }

  /// Splits `token` on the first `leadingCount` ASCII spaces, returning those fields plus the
  /// (possibly space-containing) remainder as the path. `nil` if the token has fewer fields.
  private static func splitFields(_ token: String, leadingCount: Int) -> (fields: [String], path: String)? {
    var fields: [String] = []
    var rest = Substring(token)
    for _ in 0..<leadingCount {
      guard let spaceIndex = rest.firstIndex(of: " ") else { return nil }
      fields.append(String(rest[rest.startIndex..<spaceIndex]))
      rest = rest[rest.index(after: spaceIndex)...]
    }
    return (fields, String(rest))
  }
}
