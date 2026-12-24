import AgentSignalsCore
import Foundation
import SessionAllocation

/// A pane's limit wait as it carries across a relaunch (#86 I8): what the relaunched pane's `LimitWatchPane` needs to take the same
/// wait back (`LimitWatchPane.carriedWait`, `adopting`). The App saves it under the conversation it belongs to
/// (`LimitWatchWaits`, `LimitWatchWaitStore`). It holds times, the account and Corc's own decisions; with its conversation, the agent's
/// id, which is the agent's first pane's id (kept on purpose: it keeps History's Resume, a new agent, out). No other pane id, no path,
/// no name, no text from the pane.
public struct LimitWatchCarriedWait: Codable, Sendable, Equatable {
  /// What the give-up's words name: the line, or the goal's command.
  enum Resume: String, Codable, Sendable, Equatable {
    case continueLine
    case goalResume

    init(_ resume: LimitResume) {
      self = resume == .goalResume ? .goalResume : .continueLine
    }

    var resume: LimitResume { self == .goalResume ? .goalResume : .continueLine }
  }

  /// The CLI's own report of the limit: its window and reset win (review-f4 B1), and only its reset ever types (CX5, F2).
  let reported: UsageLimitHit
  /// The limit as the banner showed it: the report, filled by the status line and usage then. A relaunched pane has neither
  /// yet, so this one stands while the wait is adopted.
  let hit: UsageLimitHit
  /// The latest reset any report of the wait named: Claude's stale path counts from it (§3.10).
  let reportedReset: Date?
  /// The random 0…1 the jitter came from.
  let jitterUnit: Double
  /// The schedule's wait: its owner, jitter (so the same due time), first busy look and Claude's stale mark.
  let pending: PendingResume
  /// The resets this conversation already resumed (I14): never typed again after a relaunch either.
  let resumed: [UsageWindowKey]
  let lastClaudeNotice: ClaudeAutoResumeNotice?
  /// Do Nothing: nil when the banner was not dismissed, else whether the dismissed one was the stale path's.
  let dismissedStale: Bool?
  /// The owner resumes this wait: a wake's reading never came, or the pane never could take the write.
  let isLeftToOwner: Bool
  /// The pane wait gave up on this write: the give-up's words show again.
  let gaveUp: Resume?
  /// When the owner pressed a key at this limit, or left a draft: in the running pane that holds the typed resume for good (Rule 5), so a
  /// relaunch leaves the wait to the owner (review HIGH-1). Nil with none.
  let ownerInputAt: Date?

  /// The account the wait is on.
  public var subscription: Subscription { reported.subscription }

  /// The saved wait's existing retention boundary. Presentation may stop showing an adopted limit
  /// here while its schedule and safety history keep running until their normal end.
  var expiresAt: Date {
    max(hit.resetsAt ?? hit.observedAt, hit.observedAt).addingTimeInterval(LimitWatchWaits.keptPastReset)
  }
}

/// A wait this pane took back from before its relaunch (#86 I8). It lives while the pane is still as it started — at its prompt, no
/// turn since — and ends like any wait: a prompt or a turn (the owner resumed), Claude's own resume, an exit, or a new limit in the
/// relaunched pane, which starts a wait of its own with the CLI's new reset.
struct LimitWatchAdoption: Sendable, Equatable {
  /// When the pane took it back.
  let at: Date
  /// The old saved limit stops being presented here; the adopted wait itself continues.
  let expiresAt: Date
  /// When the wait for a pane that can take the typed resume runs out: `ResumeTiming.paneWait` past the later of the due time and the first busy look as
  /// saved — the time Corc was down counts as a pane that couldn't take it (corc's Q1, 2026-11-12). Nil with no due time.
  let runsOutAt: Date?

  /// An expired reset announcement can disappear while the adopted wait keeps its history.
  /// A current action or failed attempt still belongs on the pane until the owner deals with it.
  func hidesExpiredAnnouncement(_ banner: PaneAutomationBanner, at now: Date) -> Bool {
    guard now >= expiresAt, case let .limit(_, _, next, handOffTo, notes) = banner.detail.kind,
      handOffTo == nil, notes.isEmpty, banner.detail.numbers.notes.isEmpty,
      banner.buttons.allSatisfy({ $0.action == .dismiss }) else { return false }
    switch next {
    case .resets, .resetUnknown, .resetPassed: return true
    case .limitScreen, .didNotContinue, .handingOff, .resumes, .shouldContinue: return false
    }
  }

  /// The states of a relaunched pane before its first turn: its CLI starting, at its prompt, a draft in its box, or a start line
  /// Corc can't call ready (Claude's `SessionStart(resume)` reads as restarted). Any other state means a turn ran, the CLI exited,
  /// or a limit of its own showed: the adopted wait is over.
  static func keepsWaiting(_ state: AgentInputState) -> Bool {
    switch state {
    case .starting, .atPrompt, .userDrafting, .unknown: true
    case .working, .awaitingPermission, .limitBlocked, .contextExhausted, .turnFailed, .exited: false
    }
  }

  /// The facts the adopted wait is decided and shown under:
  /// - Keep working hands it to no account on its own after a relaunch (corc's Q2, 2026-11-12): it waits as under Wait and resume,
  ///   Hand Off a button. Any other policy stands as set (the newest setting wins, CT-270).
  /// - While Corc may not type its resume, the capabilities are banner-only: the owner resumes, and the banner says when it resets.
  func facts(_ facts: LimitWatchFacts) -> LimitWatchFacts {
    let policy = facts.policy == .keepWorking ? LimitPolicy.waitAndResume : facts.policy
    let capabilities = holdsTyping(policy: facts.policy) ? LimitWatchPane.bannerOnly(facts.capabilities) : facts.capabilities
    return facts.deciding(policy: policy, capabilities: capabilities)
  }

  /// Whether Corc may not type this wait's resume now: only Wait and resume itself types after a relaunch. Ask me holds, as it always does; Keep working
  /// holds after a relaunch (Q2). The verdict decides the rest (`LimitContinueClearance.relaunchedLimit`): an untouched pane, the captured limit screen.
  func holdsTyping(policy: LimitPolicy) -> Bool {
    policy != .waitAndResume
  }

  /// Whether the adopted typed resume is past its pane wait now, while Corc would type it: then the owner resumes, in today's words.
  func hasRunOut(_ pending: PendingResume?, capabilities: ResumeCapabilities, now: Date) -> Bool {
    guard let runsOutAt, pending?.owner == .typedContinue, capabilities.mayTypeCodexContinue else { return false }
    return now >= runsOutAt
  }
}

extension LimitWatchPane {
  /// Why a typed resume was held when its saved wait couldn't be dropped from the file before its first byte (#86 I8, review LOW-4). Read
  /// after the banner's no-write lead.
  public static let waitNotSavedReason = "its saved wait couldn't be updated"
}
