import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation
@testable import CorcAsksCore
@testable import OrchestrationCore

/// The sources the feed reads, built the way the App builds them: banners from the package builders
/// (`RotationBanners`, `LimitWatchText`, `PausedVersionBanner`), the rest in the shape their builder makes
/// (`FailoverText.nearLimitBanner` needs a live offer; `MessagingService` and `AgentSignalsService` are App code),
/// and every occurrence from a real `PaneAutomationBoardState` publish and clear (review-a0 default 6: no entry is
/// made by hand).
enum Ask {
  static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  static let timeText = LimitTimeText(locale: Locale(identifier: "en_US_POSIX"), timeZone: TimeZone(identifier: "UTC")!)
  static let api = UUID(uuidString: "00000000-0000-0000-0000-0000000000a1")!
  static let web = UUID(uuidString: "00000000-0000-0000-0000-0000000000b2")!
  static let message = UUID(uuidString: "00000000-0000-0000-0000-0000000000c3")!
  static let securitySweep = AskPlaybookKey(repository: "/private/tmp/repo", projectSubpath: "", id: "security-sweep")
  static let mainSwift = AskFileTab(projectID: "/private/tmp/repo", fileURL: URL(fileURLWithPath: "/private/tmp/repo/main.swift"))

  // MARK: Sources

  /// A board with `banners` published in turn into `pane`'s slots.
  static func board(_ banners: [PaneAutomationBanner], pane: UUID = api) -> PaneAutomationBoardState {
    var board = PaneAutomationBoardState()
    for banner in banners { board.publish(banner, pane: pane) }
    return board
  }

  static func pane(
    _ id: UUID = api, _ label: String = "api", board: PaneAutomationBoardState = PaneAutomationBoardState(),
    waiting: Bool = false
  ) -> AskPane {
    AskPane(id: id, label: label, entries: board.entries(for: id, at: t0), hasWaitingAlert: waiting)
  }

  static func sources(_ panes: [AskPane] = [], at now: Date = t0) -> AskSources {
    AskSources(now: now, timeText: timeText, panes: panes)
  }

  /// The sources of one pane "api" showing `banner`.
  static func showing(_ banner: PaneAutomationBanner?) -> AskSources {
    sources([pane(board: board([banner].compactMap { $0 }))])
  }

  /// The one ask of `sources`; nil with none or several.
  static func only(_ sources: AskSources) -> CorcAsk? {
    let asks = CorcAskFeed.asks(from: sources)
    return asks.count == 1 ? asks[0] : nil
  }

  // MARK: Rotation (RotationBanners)

  static let npm = ProtectedOperation(kind: .process, name: "npm", pid: 7)
  static let node = ProtectedOperation(kind: .process, name: "node", pid: 8)
  static let lockFile = ProtectedOperation(kind: .gitIndexLock, name: "/private/tmp/x/.git/index.lock")
  static let deps = SessionDependents(teammates: 2, subAgents: 1)

  static func rotation(
    _ status: RotationStatus, percent: Int? = 72, hasHandoff: Bool = false, identity: String? = nil
  ) -> PaneAutomationBanner? {
    let facts = RotationBannerFacts(
      percent: percent, mode: .automatic, rotatedAt: t0, hasHandoff: hasHandoff, identity: identity)
    return RotationBanners.display(status, facts: facts, time: { "+\(Int($0.timeIntervalSince(t0)))s" }).banner
  }

  static func pending(
    _ reason: RotationReason? = .context, wait: RotationWait? = nil, isForced: Bool = false, isContextFull: Bool = false,
    isLimitBlocked: Bool = false, lastRollback: RotationRollback? = nil
  ) -> RotationStatus {
    RotationStatus(
      phase: .pending, reason: reason, isForced: isForced, wait: wait, isContextFull: isContextFull,
      isLimitBlocked: isLimitBlocked, lastRollback: lastRollback)
  }

  // MARK: Limits (LimitResponder, then LimitWatchText — the real shapes, A1 fix R6)

  static let codex = FailoverTarget(subscription: .codexPersonal, name: "Codex", model: "gpt-6-sol", reason: "Codex has room")
  static let claude = FailoverTarget(subscription: .claudePersonal, name: "Claude", model: "opus", reason: "Claude has room")

  /// Which of the responder's answers the limit watch shows (`LimitWatchPane`'s paths).
  enum LimitPath {
    /// `respond(to:in:)`: the policy's own answer.
    case respond
    /// `claudeDidNotContinue`: the stale path (Show Pane, Hand Off while a target has room).
    case stale
    /// `fallBack`: a handoff that did not finish, with its typed note.
    case handOffFailed(String)
    /// No failover is running: Wait and resume's answer with its note (review-f4 B11).
    case automaticHandOffUnavailable
    /// A limit with other accounts and none with room (CT-269): Wait and resume's answer with its typed note.
    case noRoom(String)
  }

  /// The limit watch's banner for a hit on `subscription` (5 h, reset in an hour by default) under `policy`. A Claude
  /// hit's target is Codex, a Codex hit's Claude; `note` is the pane's own note (the one Codex resume).
  static func limit(
    _ policy: LimitPolicy = .ask, on subscription: Subscription = .claudePersonal, window: UsageLimitWindow = .fiveHour,
    resetsIn: TimeInterval? = 3_600, hasTarget: Bool = true, isUsageOn: Bool = true,
    autoContinue: ClaudeAutoContinueSetting = .notKnownOff, codexWrites: Bool = false,
    accounts: [Subscription] = [.claudePersonal, .codexPersonal], path: LimitPath = .respond, note: LimitPaneNote? = nil
  ) -> PaneAutomationBanner {
    let hit = UsageLimitHit(
      subscription: subscription, window: window, resetsAt: resetsIn.map { t0.addingTimeInterval($0) }, observedAt: t0)
    let target = hasTarget ? (subscription.provider == .claude ? codex : claude) : nil
    let situation = LimitSituation(
      accounts: accounts, target: FailoverTargetChoice(target: target, assessments: []),
      capabilities: ResumeCapabilities(claudeAutoContinue: autoContinue, codexWritesEnabled: codexWrites, codexLimitContinue: codexWrites),
      isUsageOn: isUsageOn, automaticMove: .allowed)
    let responder = LimitResponder(policy: policy)
    let shown: LimitShown
    switch path {
    case .respond: shown = LimitShown(responder.respond(to: hit, in: situation))
    case .stale: shown = LimitShown(responder.claudeDidNotContinue(after: hit, in: situation))
    case .handOffFailed(let why):
      shown = LimitShown(responder.fallBack(to: hit, in: situation, handoffFailure: why), note: .handOffFailed(why: why))
    case .automaticHandOffUnavailable:
      let waiting = LimitResponder(policy: .waitAndResume).respond(to: hit, in: situation)
      let banner = LimitBanner(
        subject: waiting.banner.subject, window: waiting.banner.window, detail: waiting.banner.detail,
        note: LimitWatchText.automaticHandOffUnavailable)
      shown = LimitShown(
        LimitResponse(action: waiting.action, banner: banner, buttons: waiting.buttons), note: .automaticHandOffUnavailable)
    case .noRoom(let why):
      let response = responder.respond(to: hit, in: situation)
      let banner = LimitBanner(subject: response.banner.subject, window: response.banner.window, detail: response.banner.detail, note: why)
      shown = LimitShown(
        LimitResponse(action: response.action, banner: banner, buttons: response.buttons), note: .noRoom(why: why))
    }
    return LimitWatchText.banner(shown, text: timeText, note: note)
  }

  static let lastTurnFailed = LimitWatchText.lastTurnFailedBanner()

  static func limitContinued() -> PaneAutomationBanner {
    LimitWatchText.continuedBanner(subject: "Claude", at: t0, onItsOwn: true, text: timeText)
  }

  /// `FailoverText.nearLimitBanner`'s shape.
  static func nearLimit(account: String = "Claude", window: UsageLimitWindow = .fiveHour, percent: Int = 91) -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: .limit, text: "\(account) is near its \(window.label) limit.",
      detail: PaneAutomationBannerDetail(
        .nearLimit(account: account, window: window, handOffTo: "Codex"), numbers: PaneAutomationBannerNumbers(percent: percent)),
      tone: .warning,
      buttons: [
        AutomationBannerButton(LimitButton.handOffNow(codex).title, action: .handOffNow),
        AutomationBannerButton("Not Now", action: .dismiss),
      ])
  }

  // MARK: Paused version (PausedVersionBanner)

  static let changed = WritePause.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."])

  static func paused(
    _ pause: WritePause?, provider: Provider = .codex, needsRelaunch: Bool = false, hooksOff: String? = nil
  ) -> PaneAutomationBanner? {
    let notice = pause.flatMap { PausedVersionNotice(.paused($0), provider: provider) }
    return PausedVersionBanner.banner(notice: notice, needsRelaunch: needsRelaunch, hooksOff: hooksOff)
  }

  // MARK: Messages and the input lock (in the App builders' shape)

  static func messageLoop(_ count: Int? = 8) -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: .messages, text: "8 message turns in a row with no prompt from you.",
      detail: PaneAutomationBannerDetail(.messageLoop, numbers: PaneAutomationBannerNumbers(count: count)),
      tone: .warning, buttons: [AutomationBannerButton("Keep Delivering", action: .keepDelivering)])
  }

  static let breaker = PaneAutomationBanner(
    source: .messages, text: "Corc couldn't confirm its last input.", detail: PaneAutomationBannerDetail(.breaker),
    tone: .warning)

  static let inputLock = PaneAutomationBanner(
    source: .inputLock, text: "Input is locked while this session hands off to a fresh one.",
    detail: PaneAutomationBannerDetail(.inputLock))

  // MARK: Buttons

  static func button(_ role: CorcAskButton.Role, _ label: String, _ route: CorcAskRoute) -> CorcAskButton {
    CorcAskButton(role: role, label: label, route: route)
  }

  static func onBanner(
    _ action: AutomationBannerAction, pane: UUID = api, source: PaneAutomationSource = .rotation
  ) -> CorcAskRoute {
    .banner(pane: pane, source: source, action: action)
  }
}

/// Every banner that asks, by name: each rotation state and reason that asks, each limit shape, the near-limit
/// offer, the paused versions that ask, and the two message banners. The route and slot tests run over all of them.
struct PaneAutomationBannerFixture {
  let name: String
  let banner: PaneAutomationBanner

  static var all: [Self] {
    let rotation = { (name: String, status: RotationStatus, hasHandoff: Bool) in
      Ask.rotation(status, hasHandoff: hasHandoff).map { Self(name: "rotation." + name, banner: $0) }
    }
    let reasons: [RotationReason?] = RotationReason.allCases + [nil]
    let rotations: [Self?] =
      reasons.map { rotation("due.\($0?.rawValue ?? "none")", Ask.pending($0), false) }
      + reasons.map { rotation("askFirst.\($0?.rawValue ?? "none")", Ask.pending($0, wait: .askFirst), false) }
      + reasons.map { rotation("forced.\($0?.rawValue ?? "none")", Ask.pending($0, isForced: true), false) }
      + [
        rotation("dependents", Ask.pending(.context, wait: .subAgentsRunning(Ask.deps)), false),
        rotation("dependentsFull", Ask.pending(.usageLimit, wait: .subAgentsRunning(Ask.deps), isContextFull: true), false),
        rotation(
          "backgroundProcesses",
          RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([Ask.npm])), false),
        rotation("full", Ask.pending(.contextFull, isContextFull: true), false),
        rotation("fullHandoff", Ask.pending(.contextFull, isContextFull: true), true),
        rotation("fullRetryHold", Ask.pending(.contextFull, wait: .goalKeepsWorking, isContextFull: true), true),
        rotation("fullFailed", Ask.pending(.contextFull, isContextFull: true, lastRollback: .noHandoff), false),
        rotation("fullDraft", Ask.pending(.contextFull, isContextFull: true, lastRollback: .unsentDraft), true),
        rotation("fullEnter", Ask.pending(.contextFull, isContextFull: true, lastRollback: .unseenEnter), false),
        rotation("atLimitDraft", RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unsentDraft), false),
        rotation("atLimitEnter", RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unseenEnter), false),
        rotation("youTyped", Ask.pending(.context, wait: .stoppedByYourInput), false),
        rotation("draft", Ask.pending(.context, wait: .stoppedByYourInput, lastRollback: .unsentDraft), false),
        rotation("enter", Ask.pending(.context, wait: .stoppedByYourInput, lastRollback: .unseenEnter), false),
        rotation("retryHold", Ask.pending(.context, wait: .processesKeepStarting([Ask.npm])), false),
        rotation("retryHoldAtLimit", Ask.pending(.usageLimit, wait: .backgroundTasksKeepWorking), false),
        rotation("failed", RotationStatus(phase: .rolledBack, lastRollback: .noHandoff), false),
        rotation("failedTwice", Ask.pending(.context, wait: .pausedAfterFailures, lastRollback: .keptWorkingAfterHandoff), false),
        rotation("failedEnded", RotationStatus(phase: .rolledBack, lastRollback: .predecessorEnded), false),
      ]
    let limits: [Self] = [
      Self(name: "limit.shouldContinue", banner: Ask.limit()),
      Self(name: "limit.waitAndResume", banner: Ask.limit(.waitAndResume)),
      Self(
        name: "limit.workAccount",
        banner: Ask.limit(on: .claudeWork, hasTarget: false, accounts: [.claudePersonal, .claudeWork, .codexPersonal])),
      Self(name: "limit.limitScreen", banner: Ask.limit(.waitAndResume, autoContinue: .knownOff)),
      Self(name: "limit.limitScreenNoChoice", banner: Ask.limit(.waitAndResume, hasTarget: false, autoContinue: .knownOff)),
      Self(name: "limit.didNotContinue", banner: Ask.limit(path: .stale)),
      Self(name: "limit.didNotContinueEveryChoice", banner: Ask.limit(isUsageOn: false, path: .stale)),
      Self(name: "limit.resumes", banner: Ask.limit(.waitAndResume, on: .codexPersonal, hasTarget: false, isUsageOn: false, codexWrites: true)),
      Self(name: "limit.resetsWeekly", banner: Ask.limit(on: .codexPersonal, window: .weekly, resetsIn: 3 * 86_400)),
      Self(name: "limit.resetUnknown", banner: Ask.limit(window: .unknown, resetsIn: nil)),
      Self(name: "limit.everyChoice", banner: Ask.limit(isUsageOn: false)),
      Self(name: "limit.handOffFailed", banner: Ask.limit(.keepWorking, path: .handOffFailed("Codex is signed out"))),
      Self(
        name: "limit.typedFailed",
        banner: Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .typedContinueFailed(.notWritten("busy")))),
      Self(name: "limit.continueGaveUp", banner: Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .continueGaveUp(.continueLine))),
      Self(name: "limit.goalFailed", banner: Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .typedContinueFailed(.notWritten("busy"), resume: .goalResume))),
      Self(name: "limit.goalGaveUp", banner: Ask.limit(.waitAndResume, on: .codexPersonal, codexWrites: true, note: .continueGaveUp(.goalResume))),
      Self(name: "limit.lastTurnFailed", banner: Ask.lastTurnFailed),
      Self(name: "nearLimit.fiveHour", banner: Ask.nearLimit()),
      Self(name: "nearLimit.weekly", banner: Ask.nearLimit(account: "Claude Work", window: .weekly, percent: 96)),
    ]
    let others: [Self?] = [
      Ask.paused(Ask.changed, provider: .claude).map { Self(name: "paused.contractChanged", banner: $0) },
      Self(name: "messages.loop", banner: Ask.messageLoop()),
      Self(name: "messages.loopUncounted", banner: Ask.messageLoop(nil)),
      Self(name: "messages.breaker", banner: Ask.breaker),
      RotationBanners.lockBanner(
        RotationStatus(phase: .nominal, automationOff: "The journal can't be read."), isInputLocked: true
      ).map { Self(name: "lock.untilRestart", banner: $0) },
    ]
    return rotations.compactMap { $0 } + limits + others.compactMap { $0 }
  }
}
