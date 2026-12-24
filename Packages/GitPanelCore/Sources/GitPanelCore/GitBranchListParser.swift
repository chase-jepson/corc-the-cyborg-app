import Foundation

/// Parses `git branch --list --format='%(HEAD)\t%(refname:short)'` output — one line per local
/// branch, newline-delimited (branch names can't contain whitespace, so this needs no `-z`/NUL
/// handling the way a path-carrying command would).
public enum GitBranchListParser {
  public static func parse(_ raw: String) -> [GitBranch] {
    raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap(Self.parseLine)
  }

  private static func parseLine(_ line: Substring) -> GitBranch? {
    guard let tabIndex = line.firstIndex(of: "\t") else { return nil }
    let headField = line[line.startIndex..<tabIndex]
    let name = String(line[line.index(after: tabIndex)...])
    // A detached HEAD's row reports the human display string "(HEAD detached at ...)" here, not a
    // real ref — it isn't a branch that can be switched to, so it's excluded rather than surfaced
    // as one.
    guard !name.hasPrefix("(") else { return nil }
    return GitBranch(name: name, isCurrent: headField == "*")
  }
}
