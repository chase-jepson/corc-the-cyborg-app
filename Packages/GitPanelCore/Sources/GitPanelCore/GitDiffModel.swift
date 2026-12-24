import Foundation

public enum DiffChangeType: Equatable, Sendable {
  case modified
  case added
  case deleted
  case renamed
  case copied
}

public struct DiffLine: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case context
    case addition
    case deletion
  }

  public let kind: Kind
  public let text: String
  public let oldLineNumber: Int?
  public let newLineNumber: Int?
  /// True when git's `\ No newline at end of file` marker followed this line — the file this
  /// line belongs to has no trailing newline at this point.
  public let hasNoNewlineAtEOF: Bool

  public init(kind: Kind, text: String, oldLineNumber: Int?, newLineNumber: Int?, hasNoNewlineAtEOF: Bool = false) {
    self.kind = kind
    self.text = text
    self.oldLineNumber = oldLineNumber
    self.newLineNumber = newLineNumber
    self.hasNoNewlineAtEOF = hasNoNewlineAtEOF
  }
}

public struct DiffHunk: Equatable, Sendable {
  public let oldStart: Int
  public let oldCount: Int
  public let newStart: Int
  public let newCount: Int
  /// The trailing text on the `@@ ... @@` line (git's nearest enclosing function/section, when it
  /// can find one) — e.g. "line 24" in `@@ -25,6 +25,6 @@ line 24`. Empty when git found none.
  public let sectionHeading: String
  public let lines: [DiffLine]

  public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, sectionHeading: String, lines: [DiffLine]) {
    self.oldStart = oldStart
    self.oldCount = oldCount
    self.newStart = newStart
    self.newCount = newCount
    self.sectionHeading = sectionHeading
    self.lines = lines
  }
}

public struct FileDiff: Equatable, Sendable {
  public let oldPath: String?
  public let newPath: String?
  public let changeType: DiffChangeType
  public let isBinary: Bool
  public let similarityIndex: Int?
  public let hunks: [DiffHunk]

  public init(
    oldPath: String?, newPath: String?, changeType: DiffChangeType, isBinary: Bool,
    similarityIndex: Int? = nil, hunks: [DiffHunk] = []
  ) {
    self.oldPath = oldPath
    self.newPath = newPath
    self.changeType = changeType
    self.isBinary = isBinary
    self.similarityIndex = similarityIndex
    self.hunks = hunks
  }
}
