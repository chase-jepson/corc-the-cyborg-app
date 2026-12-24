import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore

/// History's "Resume This Session" (CT-151, Q116): an old session of an agent — one a rotation, a failover
/// or a relaunch replaced — opens again in a NEW agent pane, on its own account and model, resuming its own
/// conversation. It is not an undo: the running session keeps its cell, its name, its saved entry and its
/// lineage, and the resumed pane is an agent of its own, through Relaunch's resume (`AgentLauncher`). It
/// fails closed: a session it can't resume has its button off, with the reason under it, and nothing ever
/// starts a blank conversation in its place. Pure; the App reads the facts.
public enum HistoryResume {
  /// Fresh read for the History sheet. The label shares Resume's process fact; it changes no
  /// lineage state or resume decision.
  public struct Display: Sendable {
    public let buttons: [Generation: Button]
    public let endedGenerations: Set<Generation>
  }

  /// A row's button. Off says why, under it.
  public enum Button: Sendable, Equatable {
    case available
    case unavailable(String)
  }

  /// What a click does, by the facts of the click.
  public enum Action: Sendable, Equatable {
    /// The conversation is open in this pane already: it is focused, and nothing starts — never a second
    /// process on one transcript.
    case focus(UUID)
    /// Another live agent works in the folder the resume starts in: the click asks first, with New
    /// Session's shared-folder confirm (P7, `WorkspaceOverlap`), and only a confirmed click resumes.
    case confirmSharedFolder(Resume)
    case resume(Resume)
    case refused(String)
  }

  /// What a click came to, for the sheet.
  public enum Outcome: Sendable, Equatable {
    /// The pane that has the conversation open.
    case focus(UUID)
    /// The sheet asks the shared-folder question first (P7); nothing started.
    case confirmSharedFolder
    /// The new pane, and a warning when it runs but couldn't be saved for Relaunch.
    case launched(UUID, warning: String?)
    case problem(String)
  }

  /// The resume a click starts: the old generation's account, model and conversation. The model is the one
  /// the old generation started on (the lineage keeps no later `/model`), and the permission mode is the
  /// owner's default: the lineage keeps no mode, so a bypass is never carried here (CT-166, CT-168).
  public struct Resume: Sendable, Equatable {
    public let generation: Generation
    public let account: Subscription
    public let model: String
    public let conversation: ConversationID
    public let startedAt: Date

    /// The saved entry Relaunch's resume starts from: entry `id` — a NEW one, never the running session's,
    /// so the running session's entry is never replaced — with the old generation's account, model and
    /// conversation, in `running`'s project and Own copy. It names a new agent (`id`'s, at generation 1),
    /// never the running one: nothing that reads it can act on the running agent (review-hres L1).
    public func savedEntry(id: UUID, besides running: AgentSessionRecord) -> AgentSessionDescriptor {
      AgentSessionDescriptor(
        id: id, subscription: account, model: model, project: running.project,
        conversation: AgentConversation(sessionID: conversation.rawValue, startedAt: startedAt),
        worktree: running.worktree)
    }
  }

  public static let stillEnding = "This session is still ending."
  public static let conversationUnknown = "Corc never learned this session's conversation."
  public static let conversationGone = "Its conversation is no longer on this Mac."
  public static let accountGone = "Its account is no longer set up on this Mac."
  public static let runningNow = "This conversation is the one running now."
  /// The Own copy's folder is gone: a resume never runs in the main folder instead, as Relaunch's
  /// `ownCopyIsGone` gate.
  public static let ownCopyGone = "Its Own copy is no longer on this Mac."
  /// The shared-folder confirm's button (P7's title and message are `WorkspaceOverlap`'s).
  public static let resumeInFolderAnyway = "Resume in Your Folder Anyway"
  /// The agent's Own copy is locked by `user`'s running pane — while its successor runs, always — and the
  /// steps that free it without losing History (review-hres S6): end the CLI inside its pane, keep the
  /// exited pane (its lock goes at the exit), then open History again from this agent's pane menu — not
  /// "its", which reads as the copy user's when that is another agent (review-hres L11). Closing the
  /// pane with × would take away the only way to this agent's History.
  public static func ownCopyInUse(by user: AgentSessionRecord) -> String {
    let end = user.subscription.provider == .claude ? "type /exit in that pane" : "quit Codex in that pane"
    return "\(user.name) uses this Own copy now. To resume this session, \(end). Keep the pane, and open "
      + "History again from this agent's ⋯ menu."
  }
  /// The running agent's own saved entry still resumes this conversation (its save after the switch failed):
  /// a resume would take that entry over. Launch recovery rebuilds it at the next start.
  public static let entryNotUpToDate =
    "This agent's saved session still names this conversation. Quit and reopen Corc, then try again."
  public static let noLongerOffered = "This session can't be resumed now."
  /// The resumed pane's "Don't Rotate This Session" couldn't be saved (review-hres L13): it is on, but only
  /// until Corc quits. Provisional words.
  public static let optOutNotSaved =
    "Don't Rotate This Session is on for the new pane until Corc quits: it couldn't be saved."

  /// What shows under the row for a resumed pane that runs: the launch's "not saved for relaunch" warning,
  /// then `optOutNotSaved` when the opt-out's save failed. nil when both were saved.
  public static func launchedWarning(_ persistenceWarning: String?, isOptOutSaved: Bool) -> String? {
    let parts = [persistenceWarning, isOptOutSaved ? nil : optOutNotSaved].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }

  /// What the decision reads. `running`: the record of the pane the sheet is about — the agent's running
  /// session. `shown`: the agent panes in the grids, running or exited; `live`: the ones whose process
  /// runs. `saved`: the saved sessions (empty when the file can't be read — then no entry can be taken
  /// over: a file that can't be read is never written). `accounts`: this Mac's accounts.
  public struct Facts: Sendable {
    let running: AgentSessionRecord
    let shown: [AgentSessionRecord]
    let live: Set<UUID>
    let saved: [AgentSessionDescriptor]
    let accounts: [AgentAccount]
    let isProcessRunning: @Sendable (AgentProcessIdentity) -> Bool
    let conversationExists: @Sendable (AgentAccount, ConversationID) -> Bool
    let directoryExists: @Sendable (String) -> Bool

    public init(
      running: AgentSessionRecord, shown: [AgentSessionRecord], live: Set<UUID>, saved: [AgentSessionDescriptor],
      accounts: [AgentAccount],
      isProcessRunning: @escaping @Sendable (AgentProcessIdentity) -> Bool = HistoryResume.processRuns,
      conversationExists: @escaping @Sendable (AgentAccount, ConversationID) -> Bool = HistoryResume.isOnDisk,
      directoryExists: @escaping @Sendable (String) -> Bool = SessionLauncher.isDirectory
    ) {
      self.running = running
      self.shown = shown
      self.live = live
      self.saved = saved
      self.accounts = accounts
      self.isProcessRunning = isProcessRunning
      self.conversationExists = conversationExists
      self.directoryExists = directoryExists
    }

    /// The shown pane that has `conversation` open, a running one first.
    func openPane(_ conversation: ConversationID) -> UUID? {
      let holding = shown.filter { $0.conversation?.sessionID == conversation.rawValue }
      return (holding.first { live.contains($0.id) } ?? holding.first)?.id
    }

    /// The running pane that uses the agent's Own copy now, when it runs in one: the copy's lock is one
    /// agent's (git worktree lock), and a resume never runs in the main folder instead.
    var ownCopyUser: AgentSessionRecord? {
      guard let copy = running.worktree else { return nil }
      return shown.first { live.contains($0.id) && $0.worktree?.path == copy.path }
    }

    /// The agent's Own copy, when it runs in one and its folder is gone.
    var isOwnCopyGone: Bool {
      running.worktree.map { !directoryExists($0.launchDirectory) } ?? false
    }

    /// Another running agent works in the folder the resume starts in (the running agent's, or its Own
    /// copy's): New Session asks first then (P7).
    var isFolderShared: Bool {
      WorkspaceOverlap.isOccupied(
        running.launchDirectory, byAnyOf: shown.filter { live.contains($0.id) }.map(\.launchDirectory))
    }

    func isSavedForRunningAgent(_ conversation: ConversationID) -> Bool {
      saved.contains { $0.agentID == running.agent.agentID && $0.conversation?.sessionID == conversation.rawValue }
    }
  }

  /// Every row's button, by generation. A row with none is not in it: the running generation, a successor
  /// still starting, and one that didn't take over.
  public static func buttons(_ lineage: AgentLineage, facts: Facts) -> [Generation: Button] {
    display(lineage, facts: facts).buttons
  }

  public static func display(_ lineage: AgentLineage, facts: Facts) -> Display {
    var buttons: [Generation: Button] = [:]
    var endedGenerations: Set<Generation> = []
    for record in lineage.generations where record.status == .superseded {
      let ended = hasEnded(record, facts: facts)
      if ended && !record.isRetired { endedGenerations.insert(record.generation) }
      buttons[record.generation] = verdict(record, in: lineage, facts: facts, ended: ended)?.button
    }
    return Display(buttons: buttons, endedGenerations: endedGenerations)
  }

  private static func hasEnded(_ record: GenerationRecord, facts: Facts) -> Bool {
    record.isRetired || record.process.map { !facts.isProcessRunning($0) } == true
  }

  /// A click on `generation`'s button, by the facts of now. `sharedFolderConfirmed`: the owner answered the
  /// shared-folder confirm with Resume in Your Folder Anyway.
  public static func action(
    for generation: Generation, in lineage: AgentLineage, facts: Facts, sharedFolderConfirmed: Bool = false
  ) -> Action {
    guard let record = lineage.record(of: generation),
          let verdict = verdict(record, in: lineage, facts: facts, ended: hasEnded(record, facts: facts)) else {
      return .refused(noLongerOffered)
    }
    switch verdict {
    case .off(let reason): return .refused(reason)
    case .focus(let pane): return .focus(pane)
    case .resume(let resume, let asksFirst):
      return asksFirst && !sharedFolderConfirmed ? .confirmSharedFolder(resume) : .resume(resume)
    }
  }

  private enum Verdict {
    case off(String)
    case focus(UUID)
    case resume(Resume, asksFirst: Bool)

    var button: Button {
      if case .off(let reason) = self { return .unavailable(reason) }
      return .available
    }
  }

  /// nil: no button. Only a replaced generation has one, and the checks run in this order.
  private static func verdict(
    _ record: GenerationRecord, in lineage: AgentLineage, facts: Facts, ended: @autoclosure () -> Bool
  ) -> Verdict? {
    guard record.generation != lineage.activeGeneration, record.status == .superseded else { return nil }
    guard let conversation = record.conversation else { return .off(conversationUnknown) }
    if conversation == lineage.active?.conversation { return .off(runningNow) }
    // Its process ends after the switch; until the journal says it ended, only a process seen gone counts.
    guard ended() else { return .off(stillEnding) }
    guard let account = facts.accounts.first(where: { $0.subscription == record.start.account }) else {
      return .off(accountGone)
    }
    if facts.isOwnCopyGone { return .off(ownCopyGone) }
    if let pane = facts.openPane(conversation) { return .focus(pane) }
    if facts.isSavedForRunningAgent(conversation) { return .off(entryNotUpToDate) }
    guard facts.conversationExists(account, conversation) else { return .off(conversationGone) }
    if let user = facts.ownCopyUser { return .off(ownCopyInUse(by: user)) }
    let resume = Resume(
      generation: record.generation, account: record.start.account, model: record.start.model,
      conversation: conversation, startedAt: record.startedAt)
    return .resume(resume, asksFirst: facts.isFolderShared)
  }

  /// Whether the process `identity` names still runs: its pid, with the same start time.
  public static func processRuns(_ identity: AgentProcessIdentity) -> Bool {
    ProcessStartIdentity.read(pid: identity.pid)?.startMicroseconds == identity.startMicroseconds
  }

  /// Whether `conversation` is on this Mac for `account`: Claude's transcript in its config home, or a
  /// Codex rollout of that thread in its `sessions` folder. Reads the disk.
  public static func isOnDisk(_ account: AgentAccount, _ conversation: ConversationID) -> Bool {
    let home = URL(fileURLWithPath: account.configHome, isDirectory: true)
    switch account.subscription.provider {
    case .claude:
      return ClaudeConversationLocator.transcriptExists(configDirectory: home, sessionID: conversation.rawValue)
    case .codex:
      return CodexConversationLocator.rolloutExists(
        sessionsDirectory: home.appendingPathComponent("sessions", isDirectory: true), conversation: conversation.rawValue)
    }
  }
}
