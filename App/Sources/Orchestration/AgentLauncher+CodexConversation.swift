import AgentStateCore
import CorcAsksCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore

// A Codex session's conversation: bound once Codex starts it, and checked after a resume (moved from
// AgentLauncher.swift, review-i1c).
extension AgentLauncher {
  /// The signals queue uses this check before and after inspecting a pane's open rollout files.
  /// Capture the launch identity here. A reused PID or a retired generation must never pass.
  func codexRolloutLiveness(pane: UUID, agent: AgentRef, childPID: pid_t) -> (@Sendable () -> Bool)? {
    guard let root = processes.root(ofPane: pane), root.pid == childPID,
      processes.agent(ofPane: pane) == agent else { return nil }
    return { [processes] in processes.isRootRunning(ofPane: pane, agent: agent, root: root) }
  }

  func scheduleCodexResumeCheck(_ id: UUID, expected sessionID: String) {
    codexLookupQueue.asyncAfter(deadline: .now() + Self.codexResumeCheckInterval) { [weak self] in
      self?.checkCodexResume(id, expected: sessionID)
    }
  }

  /// Confirms a resumed Codex session is on the conversation it resumed: its own process tree holds
  /// that rollout (Codex opens it at once). Holding only other conversations means Codex opened a
  /// different one — e.g. its "fork" choice when the conversation was open elsewhere. That is said
  /// plainly (a notification) and nothing is changed: the saved entry keeps the resumed id. Re-checks
  /// while nothing is held (Codex may be showing a prompt) until the process exits. Runs on
  /// `codexLookupQueue`.
  private func checkCodexResume(_ id: UUID, expected sessionID: String) {
    guard let pane = registry.pane(id), pane.activity.snapshot().exit == nil else { return }
    let held = Set(
      CodexConversationLocator.metasOfOpenRollouts(heldBy: pane.session.childPID)
        .filter(CodexConversationLocator.isResumable).map(\.id))
    switch CodexResumeCheck.verdict(expectedID: sessionID, heldIDs: held) {
    case .confirmed: return
    case .pending: scheduleCodexResumeCheck(id, expected: sessionID)
    case .differentConversation:
      NSLog("Corc: resumed Codex \(sessionID) but the pane holds \(held.sorted())")
      postDifferentConversation(pane)
    }
  }

  func scheduleCodexForkWatch(_ id: UUID, expected sessionID: String, launchedAt: Date) {
    codexLookupQueue.asyncAfter(deadline: .now() + Self.codexBindingInterval) { [weak self] in
      self?.watchCodexFork(id, expected: sessionID, launchedAt: launchedAt)
    }
  }

  /// A session resumed through Codex's server holds no rollout itself, so a fork (Codex's `f` choice)
  /// shows only as a new rollout forked from the resumed conversation after the launch (see
  /// `CodexResumeCheck.forks`). Same alarm and same rule as `checkCodexResume`: said plainly, nothing
  /// changed. Stops at the first fork, when the process exits, or after
  /// `codexDaemonForkWatchWindow`. Runs on `codexLookupQueue`.
  private func watchCodexFork(_ id: UUID, expected sessionID: String, launchedAt: Date) {
    guard let record = tracker.record(for: id), let pane = registry.pane(id), pane.activity.snapshot().exit == nil,
      Date().timeIntervalSince(launchedAt) < Self.codexDaemonForkWatchWindow
    else { return }
    let forks = CodexResumeCheck.forks(
      of: sessionID, launchedAt: launchedAt,
      in: codexFolderMetas(subscription: record.subscription, since: launchedAt))
    guard forks.isEmpty else {
      NSLog("Corc: resumed Codex \(sessionID) through its server, and it was forked into \(forks)")
      postDifferentConversation(pane)
      return
    }
    scheduleCodexForkWatch(id, expected: sessionID, launchedAt: launchedAt)
  }

  /// On `codexLookupQueue`: the one poster keeps its map on the main actor (step 6 U2).
  private func postDifferentConversation(_ pane: SessionPane) {
    let (id, title) = ("codex-different-conversation-\(pane.id.uuidString)", pane.metadata.label)
    Task { @MainActor in
      AgentNotice.post(
        id: id, title: title, body: CodexResumeCheck.differentConversationWarning, about: .codexConversation)
    }
  }

  func scheduleCodexBinding(_ id: UUID) {
    codexLookupQueue.asyncAfter(deadline: .now() + Self.codexBindingInterval) { [weak self] in
      self?.bindCodexConversation(id)
    }
  }

  /// Finds the conversation a running Codex session started and binds it to the session — tracker
  /// record and saved entry — so Relaunch resumes exactly that one. Evidence and rules are
  /// `CodexConversationLocator.bind`: while the process runs, only the rollout its own process tree
  /// holds open for writing. Re-checks every `codexBindingInterval` until bound; after the process
  /// exits it takes one last look — the one unclaimed, uncontested rollout in its folder between
  /// launch and exit, excluding any another process still holds open — and stops. Runs on
  /// `codexLookupQueue`.
  private func bindCodexConversation(_ id: UUID) {
    guard let record = tracker.record(for: id), let conversation = record.conversation,
      conversation.sessionID == nil, let pane = registry.pane(id)
    else { return }
    let exitedAt = Self.wallClock(ofExit: pane.activity.snapshot())
    let openMetas =
      exitedAt == nil ? CodexConversationLocator.metasOfOpenRollouts(heldBy: pane.session.childPID) : []
    let match = CodexConversationLocator.bind(
      openMetas: openMetas,
      folderMetas: codexFolderMetas(subscription: record.subscription, since: conversation.startedAt),
      projectDirectory: record.launchDirectory, from: conversation.startedAt, until: exitedAt ?? Date(),
      claims: try? codexClaims(
        for: id, subscription: record.subscription, projectDirectory: record.launchDirectory,
        excludingRolloutsHeldOpenElsewhere: exitedAt != nil),
      processIsLive: exitedAt == nil)
    if case .found(let sessionID) = match, let bound = tracker.bindConversation(id, sessionID: sessionID) {
      if let conversation = ConversationID(sessionID) { automation?.recordConversation(conversation, of: bound.agent) }
      if let warning = persistDescriptor(bound.descriptor) {
        NSLog("Corc: found the Codex conversation for a session but couldn't save it: \(warning)")
      }
      return
    }
    if exitedAt == nil {
      scheduleCodexBinding(id)
    }
  }

  /// Metadata of the rollouts in `subscription`'s Codex sessions folder touched since `start` (less
  /// the clock skew); empty when that account has no Codex home on this Mac.
  func codexFolderMetas(subscription: Subscription, since start: Date) -> [CodexSessionMeta] {
    guard let codexHome = toolchain.codexHomeByWorkspace[subscription.workspace] else { return [] }
    return CodexConversationLocator.readMetas(
      sessionsDirectory: URL(fileURLWithPath: codexHome).appendingPathComponent("sessions"),
      modifiedSince: start.addingTimeInterval(-CodexConversationLocator.clockSkew))
  }

  /// What rules a Codex conversation out for session `paneID`: every id another session of this run
  /// or a saved session holds, and other unidentified Codex sessions in the same folder. For a folder
  /// search, also every rollout another process holds open for writing (e.g. a Codex started outside
  /// Corc) — that walks every process, so only when asked. Throws when the saved sessions file
  /// can't be read — searching without its ids could pick one of them.
  func codexClaims(
    for paneID: UUID, subscription: Subscription, projectDirectory: String,
    excludingRolloutsHeldOpenElsewhere: Bool
  ) throws -> CodexClaims {
    let saved = try descriptorStore.load()
    let tracked = tracker.allRecords.map { record in
      CodexClaimSource(
        record: record, endedAt: registry.pane(record.id).flatMap { Self.wallClock(ofExit: $0.activity.snapshot()) })
    }
    let claims = CodexClaims.gather(
      for: paneID, subscription: subscription, projectDirectory: projectDirectory, tracked: tracked,
      saved: saved, now: Date())
    let claimedIDs = claims.claimedIDs.union(reservations.ids)
    guard excludingRolloutsHeldOpenElsewhere else {
      return CodexClaims(claimedIDs: claimedIDs, competingWindows: claims.competingWindows)
    }
    return CodexClaims(
      claimedIDs: claimedIDs.union(CodexConversationLocator.idsOfRolloutsHeldOpenForWriting()),
      competingWindows: claims.competingWindows)
  }

  /// Wall-clock time of a pane's recorded exit (nil while it runs) — the end of the Codex search
  /// window, so a Codex session started after this pane ended is never mistaken for its conversation.
  static func wallClock(ofExit snapshot: PaneActivitySnapshot) -> Date? {
    guard let exitedAt = snapshot.exitedAtNanos else { return nil }
    let now = PaneClock.nowNanos()
    let secondsAgo = now > exitedAt ? Double(now - exitedAt) / 1_000_000_000 : 0
    return Date().addingTimeInterval(-secondsAgo)
  }
}
