import Foundation

/// One of git's single-character status codes, shared by the ordinary ("1"), rename/copy ("2"), and
/// unmerged ("u") record kinds in porcelain v2 — the same letters (D/A/U) also carry conflict-stage
/// meaning on unmerged records, so one enum covers all three record kinds.
public enum GitStatusLetter: Character, Equatable, Sendable {
  case unmodified = "."
  case modified = "M"
  case typeChanged = "T"
  case added = "A"
  case deleted = "D"
  case renamed = "R"
  case copied = "C"
  case updatedButUnmerged = "U"
}

/// A tracked path with a change (porcelain v2 "1" ordinary or "2" rename/copy record, or "u" unmerged).
/// `indexStatus`/`worktreeStatus` are kept separate (not collapsed into one "kind") because they are
/// independent — a partially-staged file (e.g. "MM") is both staged AND has further unstaged edits.
public struct GitTrackedChange: Equatable, Sendable {
  public let indexStatus: GitStatusLetter
  public let worktreeStatus: GitStatusLetter
  public let path: String
  /// Set only for rename/copy ("2") records — the source path.
  public let originalPath: String?
  /// Set only for rename/copy ("2") records — the similarity score (e.g. 100 from "R100").
  public let renameScore: Int?

  public init(
    indexStatus: GitStatusLetter, worktreeStatus: GitStatusLetter, path: String,
    originalPath: String? = nil, renameScore: Int? = nil
  ) {
    self.indexStatus = indexStatus
    self.worktreeStatus = worktreeStatus
    self.path = path
    self.originalPath = originalPath
    self.renameScore = renameScore
  }

  public var isStaged: Bool { indexStatus != .unmodified }
  public var hasUnstagedChanges: Bool { worktreeStatus != .unmodified }
  public var isUnmerged: Bool {
    indexStatus == .updatedButUnmerged || worktreeStatus == .updatedButUnmerged
  }
}

public enum GitStatusEntry: Equatable, Sendable {
  case tracked(GitTrackedChange)
  case untracked(path: String)
}

public struct GitBranchStatus: Equatable, Sendable {
  public let oid: String?
  public let headName: String?
  public let upstream: String?
  public let ahead: Int
  public let behind: Int

  public init(oid: String? = nil, headName: String? = nil, upstream: String? = nil, ahead: Int = 0, behind: Int = 0) {
    self.oid = oid
    self.headName = headName
    self.upstream = upstream
    self.ahead = ahead
    self.behind = behind
  }
}

public struct GitStatusSnapshot: Equatable, Sendable {
  public let branch: GitBranchStatus
  public let entries: [GitStatusEntry]

  public init(branch: GitBranchStatus, entries: [GitStatusEntry]) {
    self.branch = branch
    self.entries = entries
  }
}
