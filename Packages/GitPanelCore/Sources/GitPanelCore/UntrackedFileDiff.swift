import Darwin
import Foundation

/// A file preview cap so a huge or binary untracked file can't hang the panel rendering a giant
/// synthetic diff — 512 KB is generous for anything a "new file" diff view is actually useful for.
private let untrackedPreviewByteLimit = 512 * 1024

/// `git diff` shows NOTHING for an untracked path — it isn't in the index, so there's no real diff
/// text to parse. This synthesizes the same `FileDiff` shape (every line rendered as an addition)
/// so the git panel's diff-detail view has one rendering path for both real diffs and a brand-new
/// file's content.
public enum UntrackedFileDiff {
  public static func load(path: String, in projectURL: URL, runner: any GitCommandRunning) async throws -> FileDiff {
    let output = try await runner.run(GitCommand.showToplevel(), in: projectURL).standardOutput
    let root = GitOutput.line(output)
    guard root.hasPrefix("/"), output.starts(with: root.utf8),
      !path.hasPrefix("/"), !path.split(separator: "/").contains("..")
    else { throw CocoaError(.fileReadInvalidFileName) }
    // A link in the path may now lead to a different file. Never preview its contents.
    let unavailable = FileDiff(oldPath: nil, newPath: path, changeType: .added, isBinary: true)
    let descriptor = open(root + "/" + path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
    guard descriptor >= 0 else { return unavailable }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size <= untrackedPreviewByteLimit else { return unavailable }
    let data = try file.read(upToCount: untrackedPreviewByteLimit + 1) ?? Data()
    guard data.count <= untrackedPreviewByteLimit, let text = String(data: data, encoding: .utf8)
    else { return unavailable }
    return build(path: path, content: text)
  }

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
