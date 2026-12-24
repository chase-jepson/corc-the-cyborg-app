import AgentStateCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionRotation

/// The seams of Corc's agent automation (core-three plan I1a #5). Built once by `AppModel`
/// (`AgentAutomation`); the pane menu, the banners and the Agents sheet (F1, F2) reach the services only
/// through `AgentAutomationControlling`, and the services (F2–F5) only through `AgentAutomationHub`.
/// Neither ever edits `AppModel` (A18c).

/// Each pane-menu and banner action the services carry out.
enum AgentAutomationAction: String, CaseIterable, Sendable {
  case rotateNow
  /// Rotate To… another account or model (S3 #8, F5 #4).
  case rotateTo
  case showHandoff
  case history
  /// "Don't Rotate This Session" (P1-Q2).
  case rotationOptOut
  /// A waiting message, typed now (PF9: it still refuses mid-turn, at a limit and on a paused version).
  case deliverNow
  /// After a limit: focus the pane, nothing typed (A1, A2).
  case resume
  case handOffNow
}

/// Whether an action can run now, and why not.
enum AutomationAvailability: Equatable, Sendable {
  case available
  case unavailable(String)

  static let notBuiltYet = AutomationAvailability.unavailable("Not available yet.")

  var isAvailable: Bool { self == .available }
}

/// A saved handoff, for Show Handoff (read-only viewer, Save Copy…).
struct AutomationHandoff: Sendable, Equatable {
  let file: URL
  let text: String
}

/// What the pane menu, the banners and the Agents sheet call (F1, F2 #4). One conformer,
/// `AgentAutomationController`, routes each call to its service.
@MainActor
protocol AgentAutomationControlling: AnyObject {
  func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability
  func rotateNow(pane: UUID)
  func rotate(pane: UUID, to target: RotationTarget)
  func handoff(pane: UUID) async -> AutomationHandoff?
  func history(pane: UUID) async -> LineageLoad
  /// The failed rotation's exact notice while Show Details is available.
  func rotationHistoryNotice(pane: UUID) -> String?
  /// History's Resume This Session (CT-151): each row's button and known-ended display fact.
  func historyDisplay(pane: UUID, lineage: AgentLineage) async -> HistoryResume.Display?
  /// A Resume This Session click: the pane that has that conversation open, the shared-folder question
  /// (P7) unless `sharedFolderConfirmed`, the new pane, or the problem.
  func resumeSession(_ generation: Generation, pane: UUID, sharedFolderConfirmed: Bool) async -> HistoryResume.Outcome
  /// The pane's agent's "Don't Rotate This Session".
  func isRotationOptedOut(pane: UUID) -> Bool
  func setRotationOptOut(_ optOut: Bool, pane: UUID)
  /// Deliver Now for one waiting message (`LedgerMessage.id`).
  func deliverNow(message: UUID)
  func resume(pane: UUID)
  func handOffNow(pane: UUID)
  /// A banner button (`PaneAutomationBoard`).
  func perform(_ action: AutomationBannerAction, pane: UUID)
  /// Dismiss or Do Nothing on `source`'s banner in the pane: it leaves the board.
  func dismissBanner(_ source: PaneAutomationSource, pane: UUID)
}

/// What `AgentLauncher` asks at each launch (the launch call sites, I1a #5). Thread-safe: a relaunch
/// starts off the main thread. nil from `prepareLaunch` launches the agent without automation.
protocol AgentAutomationLaunching: Sendable {
  /// Makes `agents/<id>/` — the hook never makes it — and returns what the launch adds (§3.6); nil
  /// when automation is off for this launch. `lineage`: what the agent's lineage allows (a relaunch's
  /// `AgentRelaunchDecision`); reads only gets no MCP server, no allow entries and no writes (MED-6).
  /// `runsThroughCodexDaemon`: a Codex launch without `--no-daemon` — reads only (`CodexDaemonRoute`).
  /// `lookupWait`: how long this kind of launch may wait for its launch lookups (`LaunchLookupWait`).
  func prepareLaunch(
    agent: AgentRef, subscription: Subscription, launchDirectory: String, kickoff: String?, lineage: AgentLineageUse,
    runsThroughCodexDaemon: Bool, lookupWait: LaunchLookupWait
  ) -> AutomationLaunchArguments?
  /// Whether a launch on `subscription` in `launchDirectory` would get Corc's message tools now —
  /// decided by the same steps as `prepareLaunch` — for a successor's kickoff (review-cx D2). Makes
  /// nothing and keeps nothing.
  func launchesWithMessageTools(subscription: Subscription, launchDirectory: String, runsThroughCodexDaemon: Bool) -> Bool
  /// Whether a Codex launch would load Corc's file now, by the same steps (CX2): the trust check reads that file only
  /// then. Makes nothing and keeps nothing. Reads a file: call it off the main thread.
  func launchLoadsCodexProfile(subscription: Subscription, launchDirectory: String, runsThroughCodexDaemon: Bool) -> Bool
  /// The agent's lineage, for a relaunch's identity (I1). Reads the journal: off the main thread.
  func lineage(of agent: AgentID, expectingHistory: Bool) async -> LineageLoad
  /// Records the generation's start and its process (read at spawn), then loads the lineage back — what
  /// tells the launcher the start landed (review-i1a LOW-1). The journal work runs off the main actor.
  func recordLaunch(
    _ start: GenerationStart, of agent: AgentID, process: AgentProcessIdentity?, expectingHistory: Bool
  ) async -> LineageLoad
  /// A Codex conversation found after launch (A23: the journal carries every generation's conversation).
  func recordConversation(_ conversation: ConversationID, of agent: AgentRef)
  /// A relaunch made a new agent of `old`'s saved entry (I1): what Corc keeps per agent in memory —
  /// "Don't Rotate This Session" — carries over, as the saved entry's does (LOW-5).
  func relaunched(_ old: AgentID, asNewAgent new: AgentID)
  /// A relaunch of `agent`'s session is about to decide who it is (review-i1c N-E): a rotation with `agent`
  /// as its predecessor rolls back first, so its staged successor gives back the agent and its name number.
  /// Returns when that rotation has ended; at once when none runs.
  func relaunching(_ agent: AgentRef) async
  /// A pane that resumed an earlier conversation (a Relaunch, History's Resume) has started: the limit watch looks at once for the wait that
  /// conversation had (#86 I8). A resumed Codex sends nothing before its first prompt, so no drain would ask.
  func resumedPaneStarted(_ pane: UUID)
  /// Launch folders a launch is about to use (a launch form's project, an Own copy just made): their
  /// launch lookups are read ahead on every Claude account, off the launch's thread, so the launch finds
  /// them (review-f2 B9).
  func warmLaunchLookups(launchDirectories: [String])
}

/// AgentSignalsCore counts generations as a raw `UInt64` (its README: AgentStateCore was not in its
/// base); every other package uses AgentStateCore's `Generation`. The App converts at this one boundary
/// (I1b's signals service).
extension Generation {
  /// For AgentSignalsCore's readers, spool lines and signals.
  var signalValue: UInt64 { rawValue }

  /// A signal's generation; nil for 0, which no process ever has.
  init?(signalValue: UInt64) {
    self.init(rawValue: signalValue)
  }
}
