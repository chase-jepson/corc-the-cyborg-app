import Foundation
import OrchestrationCore

/// One snapshot of the existing state the asks come from (plan §4.4). The App fills it from the live services each
/// time it asks; nothing here is kept between two snapshots, so the existing state stays the only source of truth
/// and an answer in either place empties both. Each field is named after what it is in its source; the package
/// README maps each one to the App value that fills it.
public struct AskSources: Sendable, Equatable {
  /// When the snapshot was taken: the time a new ask is first seen (`CorcAskBook`).
  public var now: Date
  /// How a limit's reset reads ("3:10 PM", "Mon Oct 12, 9:00 AM"), as the limit banners format it.
  public var timeText: LimitTimeText
  /// Every agent pane, in the grid's order: its name, its banners and whether it is waiting.
  public var panes: [AskPane]
  /// The messages that failed or expired, with whether that happened in this run (A6b's scope) and whether Send
  /// Again can go.
  public var failedMessages: [AskFailedMessage]
  /// The messages that are not confirmed (`.uncertain`): each waits for Retry or Cancel (A1 fix R7).
  public var uncertainMessages: [AskUncertainMessage]
  /// The playbooks whose record is Needs review (A9), one per key.
  public var playbooksNeedingReview: [AskPlaybook]
  /// Why the Playbooks state can't be read (A9b); nil when it reads.
  public var playbookUnreadableState: String?
  /// The Sessions notice "Notifications are off" shows (A10).
  public var isNotificationsOffNoticeVisible: Bool
  /// The open files whose save met a change on disk (A11).
  public var fileConflicts: [AskFileConflict]

  public init(
    now: Date, timeText: LimitTimeText = LimitTimeText(), panes: [AskPane] = [], failedMessages: [AskFailedMessage] = [],
    uncertainMessages: [AskUncertainMessage] = [], playbooksNeedingReview: [AskPlaybook] = [],
    playbookUnreadableState: String? = nil,
    isNotificationsOffNoticeVisible: Bool = false, fileConflicts: [AskFileConflict] = []
  ) {
    self.now = now
    self.timeText = timeText
    self.panes = panes
    self.failedMessages = failedMessages
    self.uncertainMessages = uncertainMessages
    self.playbooksNeedingReview = playbooksNeedingReview
    self.playbookUnreadableState = playbookUnreadableState
    self.isNotificationsOffNoticeVisible = isNotificationsOffNoticeVisible
    self.fileConflicts = fileConflicts
  }
}

/// One agent pane: what Corc calls it, the banners on its board slots, and the waiting alert.
public struct AskPane: Sendable, Equatable {
  /// The pane's id on the banner board and in the grid.
  public var id: UUID
  /// The pane's name as its cell shows it (`SessionPaneMetadata.label`).
  public var label: String
  /// The board's banners for the pane at the snapshot's time, with their occurrences
  /// (`PaneAutomationBoard.entries(for:at:)`).
  public var entries: [PaneAutomationBoardEntry]
  /// The waiting policy alerted for the pane and the alert is still out: it went Waiting while Chase could not see
  /// it, and he has not focused it since (A8).
  public var hasWaitingAlert: Bool
  /// The first message waiting at this pane, when Corc has held it a while because it can't tell whether a Codex sub-agent ended
  /// (`AgentPaneMonitor.isCodexSubAgentAskDue`). Nil with nothing to send: then there is nothing to ask.
  public var messageHeldForSubAgent: UUID?
  /// Why the pane's Hand Off can't run now, as the cell's greyed button says it (the App's `PaneAutomationPresenter`);
  /// nil while it can. The bubble then offers no hand-off and says why instead (Chase 11-07: "Say why, in both").
  public var handOffRefusal: String?

  public init(
    id: UUID, label: String, entries: [PaneAutomationBoardEntry] = [], hasWaitingAlert: Bool = false, messageHeldForSubAgent: UUID? = nil,
    handOffRefusal: String? = nil
  ) {
    self.id = id
    self.label = label
    self.entries = entries
    self.hasWaitingAlert = hasWaitingAlert
    self.messageHeldForSubAgent = messageHeldForSubAgent
    self.handOffRefusal = handOffRefusal
  }
}

/// A message of the ledger that closed as Failed or Expired (A6b).
public struct AskFailedMessage: Sendable, Equatable {
  public enum State: Sendable, Equatable {
    case failed
    case expired
  }

  /// Whether Send Again can go now (Chase's Q-C ruling, 2026-10-27).
  public enum SendAgain: Sendable, Equatable {
    /// Messages are on and the ledger's check passes (`MessageLedgerState.resendRefusal` is nil): ✓ Send again.
    /// That check can't search the pane's records, so a message typed before may still be refused at the click.
    case offered
    /// It would be refused now (its pane is gone, messages are off, the pane's queue is full, …): ✓ Show.
    case unavailable
    /// It was sent again already (`LedgerMessage.resentAs`): no ask, the new message carries on.
    case sent
  }

  /// `LedgerMessage.id`.
  public var id: UUID
  /// The recipient's name as the message names it (`QueuedMessage.recipientName`).
  public var recipientName: String
  public var state: State
  /// It closed in this run: the messaging service posted its Failed or Expired notice for it. A message that closed
  /// in an earlier run stays in the ledger (it is never compacted) and is no ask.
  public var closedThisRun: Bool
  public var sendAgain: SendAgain

  public init(id: UUID, recipientName: String, state: State, closedThisRun: Bool, sendAgain: SendAgain) {
    self.id = id
    self.recipientName = recipientName
    self.state = state
    self.closedThisRun = closedThisRun
    self.sendAgain = sendAgain
  }
}

/// A message of the ledger whose delivery is not confirmed (`MessageState.uncertain`, "Not confirmed"): Retry
/// searches the recipient's record for it and delivers or requeues it (`MessageLedger.retry`).
public struct AskUncertainMessage: Sendable, Equatable {
  /// `LedgerMessage.id`.
  public var id: UUID
  /// The recipient's name as the message names it (`QueuedMessage.recipientName`).
  public var recipientName: String

  public init(id: UUID, recipientName: String) {
    self.id = id
    self.recipientName = recipientName
  }
}

/// A playbook's key, field for field as `PlaybookKey` (PlaybookCore) has it.
public struct AskPlaybookKey: Sendable, Hashable {
  public var repository: String
  public var projectSubpath: String
  public var id: String

  public init(repository: String, projectSubpath: String, id: String) {
    self.repository = repository
    self.projectSubpath = projectSubpath
    self.id = id
  }
}

/// A playbook whose spend lines changed since Turn On (`PlaybookMode.needsReview`).
public struct AskPlaybook: Sendable, Equatable {
  public var key: AskPlaybookKey
  /// The name its row shows.
  public var displayName: String

  public init(key: AskPlaybookKey, displayName: String) {
    self.key = key
    self.displayName = displayName
  }
}

/// The editor tab a save conflict belongs to: the project's file workspace and the file.
public struct AskFileTab: Sendable, Hashable {
  /// `FileWorkspaceViewModel.projectID`.
  public var projectID: String
  /// The file's URL, as the workspace's active buffer has it.
  public var fileURL: URL

  public init(projectID: String, fileURL: URL) {
    self.projectID = projectID
    self.fileURL = fileURL
  }
}

/// A save refused because the file changed on disk while it had edits (`FileWorkspaceViewModel.conflict`).
public struct AskFileConflict: Sendable, Equatable {
  public var tab: AskFileTab
  /// The workspace's project-relative tab name, or the basename for an outside file.
  /// Only used to distinguish colliding file names in the ask's words; `tab` remains its identity and route.
  public var displayName: String
  /// Debug sample asks are excluded from decisions about real file names.
  public var isSample: Bool

  public init(tab: AskFileTab, displayName: String? = nil, isSample: Bool = false) {
    self.tab = tab
    self.displayName = displayName ?? tab.fileURL.lastPathComponent
    self.isSample = isSample
  }
}
