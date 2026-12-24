import Foundation

/// Parses `git diff` / `git diff --cached` unified-diff text output into `FileDiff` values.
///
/// Deliberately does NOT read `diff --git a/X b/Y` for paths — git does not reliably quote/escape
/// paths containing spaces on that line, so it is ambiguous in the general case. Paths instead come
/// from the authoritative per-file lines that follow: `--- a/X` / `+++ b/Y` (or `/dev/null` for an
/// add/delete), and `rename from X` / `rename to Y` for a pure rename with no content hunks.
public enum GitDiffParser {
  public static func parse(_ raw: String) -> [FileDiff] {
    let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var diffs: [FileDiff] = []

    var index = lines.startIndex
    while index < lines.endIndex {
      guard lines[index].hasPrefix("diff --git ") else {
        index += 1
        continue
      }
      index += 1  // consume "diff --git ..."

      var oldPath: String?
      var newPath: String?
      var changeType: DiffChangeType = .modified
      var isBinary = false
      var similarityIndex: Int?
      var hunks: [DiffHunk] = []

      metadataLoop: while index < lines.endIndex {
        let line = lines[index]
        if line.hasPrefix("diff --git ") { break metadataLoop }

        if line.hasPrefix("new file mode") {
          changeType = .added
          index += 1
        } else if line.hasPrefix("deleted file mode") {
          changeType = .deleted
          index += 1
        } else if line.hasPrefix("rename from ") {
          changeType = .renamed
          oldPath = String(line.dropFirst("rename from ".count))
          index += 1
        } else if line.hasPrefix("rename to ") {
          newPath = String(line.dropFirst("rename to ".count))
          index += 1
        } else if line.hasPrefix("copy from ") {
          changeType = .copied
          oldPath = String(line.dropFirst("copy from ".count))
          index += 1
        } else if line.hasPrefix("copy to ") {
          newPath = String(line.dropFirst("copy to ".count))
          index += 1
        } else if line.hasPrefix("similarity index ") {
          similarityIndex = Int(line.dropFirst("similarity index ".count).dropLast())  // drop trailing "%"
          index += 1
        } else if line.hasPrefix("Binary files ") {
          isBinary = true
          if oldPath == nil { oldPath = Self.binaryPath(line, side: "a/") }
          if newPath == nil { newPath = Self.binaryPath(line, side: "b/") }
          index += 1
        } else if line.hasPrefix("--- ") {
          oldPath = Self.headerPath(line, marker: "--- ")
          index += 1
        } else if line.hasPrefix("+++ ") {
          newPath = Self.headerPath(line, marker: "+++ ")
          index += 1
        } else if line.hasPrefix("@@ ") {
          guard let (hunk, next) = Self.parseHunk(lines, from: index) else { break metadataLoop }
          hunks.append(hunk)
          index = next
        } else {
          // "index <hash>..<hash> <mode>", "old mode"/"new mode", or a blank separator line —
          // none carry information this model needs.
          index += 1
        }
      }

      diffs.append(FileDiff(
        oldPath: oldPath, newPath: newPath, changeType: changeType, isBinary: isBinary,
        similarityIndex: similarityIndex, hunks: hunks))
    }

    return diffs
  }

  /// "--- a/path" -> "path"; "--- /dev/null" -> nil.
  private static func headerPath(_ line: String, marker: String) -> String? {
    let rest = line.dropFirst(marker.count)
    if rest == "/dev/null" { return nil }
    if rest.hasPrefix("a/") || rest.hasPrefix("b/") { return String(rest.dropFirst(2)) }
    return String(rest)
  }

  /// "Binary files a/X and b/Y differ" -> X (for side "a/") or Y (for side "b/"); nil for /dev/null.
  private static func binaryPath(_ line: String, side: String) -> String? {
    guard let range = line.range(of: side) else { return nil }
    let rest = line[range.upperBound...]
    guard let end = rest.range(of: side == "a/" ? " and " : " differ") else { return nil }
    return String(rest[rest.startIndex..<end.lowerBound])
  }

  /// Parses one `@@ -oldStart,oldCount +newStart,newCount @@ heading` hunk header plus its content
  /// lines, starting at `lines[start]` (the `@@` line). Returns the hunk and the index of the first
  /// line NOT consumed (the next `@@`, the next `diff --git`, or end of input).
  private static func parseHunk(_ lines: [String], from start: Int) -> (DiffHunk, Int)? {
    let header = lines[start]
    guard let secondMarker = header.range(of: "@@", range: header.index(header.startIndex, offsetBy: 2)..<header.endIndex)
    else { return nil }
    let rangeSpec = header[header.index(header.startIndex, offsetBy: 3)..<secondMarker.lowerBound]
      .trimmingCharacters(in: .whitespaces)
    let heading = header[secondMarker.upperBound...].trimmingCharacters(in: .whitespaces)

    let parts = rangeSpec.split(separator: " ")
    guard parts.count == 2,
          let (oldStart, oldCount) = Self.parseHunkRange(parts[0]),
          let (newStart, newCount) = Self.parseHunkRange(parts[1])
    else { return nil }

    var diffLines: [DiffLine] = []
    var oldLine = oldStart
    var newLine = newStart
    var index = start + 1

    while index < lines.count {
      let line = lines[index]
      if line.hasPrefix("\\") {
        // "\ No newline at end of file" — applies to the line just appended.
        if let last = diffLines.popLast() {
          diffLines.append(DiffLine(
            kind: last.kind, text: last.text, oldLineNumber: last.oldLineNumber,
            newLineNumber: last.newLineNumber, hasNoNewlineAtEOF: true))
        }
        index += 1
      } else if line.hasPrefix(" ") {
        diffLines.append(DiffLine(kind: .context, text: String(line.dropFirst()), oldLineNumber: oldLine, newLineNumber: newLine))
        oldLine += 1
        newLine += 1
        index += 1
      } else if line.hasPrefix("+") {
        diffLines.append(DiffLine(kind: .addition, text: String(line.dropFirst()), oldLineNumber: nil, newLineNumber: newLine))
        newLine += 1
        index += 1
      } else if line.hasPrefix("-") {
        diffLines.append(DiffLine(kind: .deletion, text: String(line.dropFirst()), oldLineNumber: oldLine, newLineNumber: nil))
        oldLine += 1
        index += 1
      } else {
        break
      }
    }

    let hunk = DiffHunk(oldStart: oldStart, oldCount: oldCount, newStart: newStart, newCount: newCount, sectionHeading: heading, lines: diffLines)
    return (hunk, index)
  }

  /// "-A,B" / "+A,B" -> (A, B); "-A" / "+A" (count omitted means 1) -> (A, 1).
  private static func parseHunkRange(_ field: Substring) -> (start: Int, count: Int)? {
    let body = field.dropFirst()  // drop leading '-' or '+'
    let components = body.split(separator: ",")
    guard let start = Int(components[0]) else { return nil }
    if components.count > 1, let count = Int(components[1]) { return (start, count) }
    return (start, 1)
  }
}
