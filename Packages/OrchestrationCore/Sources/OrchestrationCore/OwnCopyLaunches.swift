import Foundation
import SessionPaneCore

/// Own-copy launches in progress (review L1). `OwnCopyLaunch` records the copy (the saved session),
/// makes it, locks it, and only then starts the pane, so for a moment the copy is owned, clean and
/// unlocked while its agent is not live yet. The Worktrees sheet counts these agents as running
/// (WorktreeCore then blocks the copy, lock or no lock), the same way a playbook run's owner counts
/// while its copy is being made.
public final class OwnCopyLaunches: @unchecked Sendable {
  private let lock = NSLock()
  private var inProgress: Set<UUID> = []

  public init() {}

  /// Runs a whole launch with `id` in progress, success or failure. When it returns the pane is
  /// live — or the launch was undone and nothing of it runs.
  public func during<T>(_ id: UUID, _ body: () async throws -> T) async rethrows -> T {
    begin(id)
    defer { end(id) }
    return try await body()
  }

  /// Every agent that counts as running: the launches in progress, then `live()` (the live panes).
  /// Read in that order, an agent whose launch ends between the two reads — its pane now live — is
  /// seen in one or the other, never in neither.
  public func runningAgentIDs(live: () -> Set<UUID>) -> Set<UUID> {
    let launching = lock.withLock { inProgress }
    return launching.union(live())
  }

  /// Relaunch's check: agent `id` counts as running (`runningAgentIDs`), so a relaunch would start a
  /// second process in its copy.
  public func isRunning(_ id: UUID, live: () -> Set<UUID>) -> Bool {
    runningAgentIDs(live: live).contains(id)
  }

  /// The saved sessions running right now (`AgentResumePlanner.isLive` over `runningAgentIDs`): the
  /// Agents sheet disables Relaunch for them. An Own-copy launch saves its session before its pane is
  /// live, so one still launching counts too.
  public func liveDescriptorIDs(
    _ descriptors: [AgentSessionDescriptor], live: () -> Set<UUID>, liveConversationIDs: Set<String>
  ) -> Set<UUID> {
    let running = runningAgentIDs(live: live)
    return Set(
      descriptors.filter {
        AgentResumePlanner.isLive($0, runningAgentIDs: running, liveConversationIDs: liveConversationIDs)
      }.map(\.id))
  }

  func begin(_ id: UUID) {
    _ = lock.withLock { inProgress.insert(id) }
  }

  func end(_ id: UUID) {
    _ = lock.withLock { inProgress.remove(id) }
  }
}
