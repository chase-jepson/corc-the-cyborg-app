import Foundation

/// One entry of `git worktree list --porcelain -z`, as parsed by `GitWorktreeListParser`.
public struct GitWorktree: Equatable, Sendable {
  /// As git printed it — not canonicalized here (callers compare through a real-path identity).
  public let path: String
  /// Nil only for a bare main repository, which has no checked-out HEAD.
  public let head: String?
  /// Short name (`cos/fix`, not `refs/heads/cos/fix`); nil when detached or bare.
  public let branch: String?
  public let isDetached: Bool
  public let isBare: Bool
  public let isLocked: Bool
  public let lockReason: String?
  /// A prunable worktree's folder is gone but git still records it — and it still holds its branch.
  public let isPrunable: Bool
  public let prunableReason: String?

  public init(
    path: String, head: String?, branch: String?,
    isDetached: Bool = false, isBare: Bool = false,
    isLocked: Bool = false, lockReason: String? = nil,
    isPrunable: Bool = false, prunableReason: String? = nil
  ) {
    self.path = path
    self.head = head
    self.branch = branch
    self.isDetached = isDetached
    self.isBare = isBare
    self.isLocked = isLocked
    self.lockReason = lockReason
    self.isPrunable = isPrunable
    self.prunableReason = prunableReason
  }
}
