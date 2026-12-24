import AgentSignalsCore
import Foundation
import SessionAllocation

/// What a pane's failed turn shows (core-three I31, §3.4 failed-turn table, F4 #1). Each kind has its
/// own banner, or none; every kind holds every write (A1, AgentSignalsCore's verdict).
public enum FailedTurnBanner: Sendable, Equatable {
  /// The limit watch's own banners (§6).
  case usageLimit(UsageLimitHit)
  /// F3's path: "Context full" and Start Fresh Session. The limit watch publishes nothing for it.
  case contextFull
  /// A hold reason only, no buttons: "The last turn ended with an error — type in the pane to retry."
  /// It clears on the next clean turn end.
  case lastTurnFailed
  /// Not a failed turn.
  case none

  public init(_ state: AgentInputState) {
    switch state {
    case .limitBlocked(let hit): self = .usageLimit(hit)
    case .contextExhausted: self = .contextFull
    case .turnFailed: self = .lastTurnFailed
    case .starting, .working, .awaitingPermission, .atPrompt, .userDrafting, .exited, .unknown: self = .none
    }
  }
}

/// Everything around one pane that the limit watch reads at an update. The App gathers it; nothing here
/// reads settings, usage or the pane.
public struct LimitWatchFacts: Sendable {
  /// The pane's input state now (its signals' fold).
  public let state: AgentInputState
  /// "claude·personal·opus 2": what a notification calls the pane.
  public let paneName: String
  /// The accounts on this Mac.
  public let accounts: [Subscription]
  /// The pane's own account's newest usage reading; nil with usage off or no reading yet.
  public let quota: LaunchQuota?
  public let isUsageOn: Bool
  /// Settings ▸ Automation ▸ "When a session hits its limit".
  public let policy: LimitPolicy
  /// `codexWritesEnabled`; Claude's auto-continue setting is never read (fold A).
  public let capabilities: ResumeCapabilities
  /// `FailoverTargetPicker`'s answer for this pane, made now.
  public let target: FailoverTargetChoice
  /// `MoveBudget` for an automatic move now (A15). F5 keeps the move history.
  public let automaticMove: MoveAllowance
  /// Whether Keep working can start a handoff (F5's failover is wired). Without it a Keep working
  /// decision waits for the reset and says why.
  public let canHandOffAutomatically: Bool
  public let clock: ResumeClock
  /// A random 0…1 for a typed resume's jitter; used once per hit.
  public let jitterUnit: Double
  public let timeText: LimitTimeText
  /// The pane's state machine on its turn now (`AgentInputStateMachine.turnSettle`); nil when not known.
  public let turnSettle: TurnSettle?
  /// Why the pane can't take a due "continue" now, from the verdict (`WriteKind.limitContinue`); nil when it can, or when none is
  /// due (CX5). The App asks only once one is due, for a Codex pane with both switches on.
  public let continueHold: LimitContinueHold?
  /// What the pane's screen asks Corc to type when the "continue" is due (`CodexLimitScreenReading.resume`). The App reads it with `continueHold`.
  public let continueResume: LimitResume
  /// The owner's newest key in the pane (`AgentInputStateMachine.lastUserInputAt`), and whether it left text the CLI never took (`hasUnsentDraft`):
  /// at a limit either holds Corc's typed resume in this pane (Rule 5), and a relaunch carries it (#86 I8, review HIGH-1).
  public let lastOwnerInputAt: Date?
  public let hasUnsentDraft: Bool

  public init(
    state: AgentInputState, paneName: String, accounts: [Subscription], quota: LaunchQuota?, isUsageOn: Bool,
    policy: LimitPolicy, capabilities: ResumeCapabilities, target: FailoverTargetChoice,
    automaticMove: MoveAllowance = .allowed, canHandOffAutomatically: Bool, clock: ResumeClock, jitterUnit: Double,
    timeText: LimitTimeText, turnSettle: TurnSettle? = nil, continueHold: LimitContinueHold? = nil,
    continueResume: LimitResume = .continueLine, lastOwnerInputAt: Date? = nil, hasUnsentDraft: Bool = false
  ) {
    self.state = state
    self.paneName = paneName
    self.accounts = accounts
    self.quota = quota
    self.isUsageOn = isUsageOn
    self.policy = policy
    self.capabilities = capabilities
    self.target = target
    self.automaticMove = automaticMove
    self.canHandOffAutomatically = canHandOffAutomatically
    self.clock = clock
    self.jitterUnit = jitterUnit
    self.timeText = timeText
    self.turnSettle = turnSettle
    self.continueHold = continueHold
    self.continueResume = continueResume
    self.lastOwnerInputAt = lastOwnerInputAt
    self.hasUnsentDraft = hasUnsentDraft
  }
}

extension LimitWatchFacts {
  /// These facts with the screen verdict for a due "continue" (`continueHold`, `continueResume`) replaced; the rest stays.
  func askingContinue(hold: LimitContinueHold?, resume: LimitResume) -> LimitWatchFacts {
    LimitWatchFacts(
      state: state, paneName: paneName, accounts: accounts, quota: quota, isUsageOn: isUsageOn, policy: policy,
      capabilities: capabilities, target: target, automaticMove: automaticMove,
      canHandOffAutomatically: canHandOffAutomatically, clock: clock, jitterUnit: jitterUnit, timeText: timeText,
      turnSettle: turnSettle, continueHold: hold, continueResume: resume, lastOwnerInputAt: lastOwnerInputAt, hasUnsentDraft: hasUnsentDraft)
  }

  /// These facts with the policy and capabilities a decision goes by replaced (an adopted wait's, #86 I8); the rest stays.
  func deciding(policy: LimitPolicy, capabilities: ResumeCapabilities) -> LimitWatchFacts {
    LimitWatchFacts(
      state: state, paneName: paneName, accounts: accounts, quota: quota, isUsageOn: isUsageOn, policy: policy,
      capabilities: capabilities, target: target, automaticMove: automaticMove,
      canHandOffAutomatically: canHandOffAutomatically, clock: clock, jitterUnit: jitterUnit, timeText: timeText,
      turnSettle: turnSettle, continueHold: continueHold, continueResume: continueResume, lastOwnerInputAt: lastOwnerInputAt,
      hasUnsentDraft: hasUnsentDraft)
  }

  /// When the owner's input at a limit seen at `hitAt` came: a key since it, or text the CLI never took (now); nil with neither.
  func ownerInput(since hitAt: Date) -> Date? {
    if let lastOwnerInputAt, lastOwnerInputAt >= hitAt { return lastOwnerInputAt }
    return hasUnsentDraft ? clock.wall : nil
  }
}

/// Why a pane can't take its due "continue" now (CX5).
public enum LimitContinueHold: Sendable, Equatable {
  /// The session may take it in a moment: a key, an overlay, its output. The verdict's words.
  case pane(why: String)
  /// Nothing holds it but a screen Corc doesn't recognize (I3). The screen may come back inside the wait, so no one is asked until it gives up (N8).
  case screenNotCaptured
  /// Nothing holds it but a goal the owner paused: their own choice, so no one is asked, then or at the give-up (N10).
  case goalPausedByOwner

  /// A verdict's holds, as the watch words them; nil with none. A hold that says what's on screen comes before "can't recognize it".
  public init?(holds: [InjectionHold]) {
    guard !holds.isEmpty else { return nil }
    let others = holds.filter { $0 != .limitScreenNotCaptured && $0 != .limitGoalPausedByOwner }
    if let other = others.first {
      self = .pane(why: other.text)
    } else {
      self = holds.contains(.limitGoalPausedByOwner) ? .goalPausedByOwner : .screenNotCaptured
    }
  }
}

/// One natural recorder request. The token belongs only to the watch's recorder state.
public struct LimitScreenRecordingRequest: Sendable, Equatable {
  public enum Source: Sendable, Equatable { case failedTurn, cleanEnd }
  public let id: UUID
  public let kind: CodexLimitCapture.Kind
  public let source: Source
  /// The source's position in the drain that produced this request. Timestamps
  /// can tie, including a failure and the next turn's start.
  public let sourceEventIndex: Int?
  /// Keep a later failed turn's own typed log boundary without taking another
  /// visible screen from the same physical limit.
  public let linesOnly: Bool
  /// A distinct failed turn arrived while another turn's capture was pending.
  /// Its own typed metadata is useful even if its delayed screen has no rows.
  public let preserveMetadata: Bool
  /// A lines-only look already stands for this physical limit. A later natural
  /// report needs rows at its delayed, context-checked look to save a visible file.
  public let needsVisibleFirstLook: Bool

  public init(id: UUID, kind: CodexLimitCapture.Kind, needsVisibleFirstLook: Bool,
    source: Source = .failedTurn, sourceEventIndex: Int? = nil, linesOnly: Bool = false,
    preserveMetadata: Bool = false) {
    self.id = id
    self.kind = kind
    self.needsVisibleFirstLook = needsVisibleFirstLook
    self.source = source
    self.sourceEventIndex = sourceEventIndex
    self.linesOnly = linesOnly
    self.preserveMetadata = preserveMetadata
  }
}

/// What one update asks the App to do. Nothing here ever writes to a pane but `typeContinue`, which
/// only a Codex pane with `codexWritesEnabled` and `codexLimitContinue` gets, once per reset, after it (I14).
public struct LimitWatchEffects: Sendable, Equatable {
  /// What the pane's `.limit` banner becomes.
  public enum BannerChange: Sendable, Equatable {
    case unchanged
    case show(PaneAutomationBanner)
    case clear
  }

  public var banner: BannerChange
  public var notices: [LimitNotice] = []
  /// A new limit hit: the App tells the agent's arbiter, so a rotation before its input lock rolls back
  /// (A16, I20).
  public var newLimitHit: UsageLimitHit?
  /// Type "continue" through `PaneInjector` (Codex with both switches on: A1's one exception, I14).
  public var typeContinue = false
  /// The particular planned write whose eventual result may change this watch's words.
  public var continueOperation: UUID?
  /// When that "continue" came due: the reset plus its jitter. The verdict checks it again at every drain (CX5, D2).
  public var continueDue: Date?
  /// What that write types: what the screen asked for when it was planned. The verdict holds it to the screen again at the write (CX5).
  public var continueResume = LimitResume.continueLine
  /// #86 I8: the limit that write is for when the pane was relaunched during its wait (`LimitWatchPane.relaunchedLimit`): its clearance names it. Nil otherwise.
  public var continueRelaunchedLimit: UsageLimitHit?
  /// Save this Codex pane's screen and the limit lines of Codex's log now, under this kind (CX5, D5; `CodexLimitRecorder`). Never a Claude pane.
  public var recordLimitScreen: LimitScreenRecordingRequest?
  /// A confirmed exit of this pane's still open limit turn, with typed lines frozen by its monitor.
  public var recordLimitExit: CodexProcessExit?
  /// Keep working: hand the session to this account now (F5's failover, Corc-built handoff).
  public var handOff: FailoverTarget?
  /// The Mac slept: read usage again before anything acts (`ResumeStep.recheckFirst`).
  public var refreshUsage = false
  /// Show Pane / Resume: focus the pane. Nothing is typed (A1, A2).
  public var focusPane = false
  /// The owner clicked Turn On Usage (P3-Q5: Corc never turns usage on by itself).
  public var turnOnUsage = false

  public init(banner: BannerChange = .clear) {
    self.banner = banner
  }

  /// The banner shown after this update; nil when it is cleared or unchanged.
  public var shownBanner: PaneAutomationBanner? {
    if case .show(let banner) = banner { return banner }
    return nil
  }
}

/// A limit notification (§6 "Notifications: limit hit, continued"). Each names the account and the time.
public struct LimitNotice: Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    case limitHit
    case continued
  }

  public let kind: Kind
  /// One per pane and hit, so a repeat replaces instead of stacking.
  public let id: String
  public let title: String
  public let body: String
}

/// Times as the limit banners and notifications show them: "3:10 PM", and "Mon Oct 12, 9:00 AM" for a
/// reset 12 hours or more away (§6). The time follows the Mac's 12- or 24-hour setting.
public struct LimitTimeText: Sendable, Equatable {
  public let locale: Locale
  public let timeZone: TimeZone

  public init(locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) {
    self.locale = locale
    self.timeZone = timeZone
  }

  /// "3:10 PM". The formatter's no-break spaces become plain ones, so the words read as §6 writes them.
  public func time(_ date: Date) -> String {
    let format = DateFormatter.dateFormat(fromTemplate: "jmm", options: 0, locale: locale) ?? "h:mm a"
    return formatter(format).string(from: date)
      .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
  }

  /// "Mon Oct 12, 9:00 AM".
  public func date(_ date: Date) -> String {
    "\(formatter("EEE MMM d").string(from: date)), \(time(date))"
  }

  private func formatter(_ format: String) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateFormat = format
    return formatter
  }
}
