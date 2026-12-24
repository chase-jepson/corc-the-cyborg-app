import Foundation

/// `git diff` shows NOTHING for an untracked path — it isn't in the index, so there's no real diff
/// text to parse. This synthesizes the same `FileDiff` shape (every line rendered as an addition)
/// so the git panel's diff-detail view has one rendering path for both real diffs and a brand-new
/// file's content.
public enum UntrackedFileDiff {
  public static func build(path: String, content: String) -> FileDiff {
    guard !content.isEmpty else {
      return FileDiff(oldPath: nil, newPath: path, changeType: .added, isBinary: false, hunks: [])
    }
    var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    // A trailing "\n" produces one spurious empty element after the last real line — drop it.
    if lines.last == "" { lines.removeLast() }

    let diffLines = lines.enumerated().map { index, text in
      DiffLine(kind: .addition, text: text, oldLineNumber: nil, newLineNumber: index + 1)
    }
    let hunk = DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: diffLines.count, sectionHeading: "", lines: diffLines)
    return FileDiff(oldPath: nil, newPath: path, changeType: .added, isBinary: false, hunks: [hunk])
  }
}
