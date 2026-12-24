import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation

/// What one pane reads now, for one rotation observation (core-three F3 #3). The App fills it from the
/// signals snapshot and the pane's monitor on every drain.
public struct RotationPaneReading: Sendable, Equatable {
  public let agent: AgentRef
  public let provider: Provider
  public let state: AgentInputState
  /// The holds of the injection verdict for a handoff request now (`AgentSignalsService.verdict`); empty
  /// when it is allowed, nil when the pane is not watched.
  public let holds: [InjectionHold]?
  public let reading: ContextReading
  /// The machine's last clean turn end (`AgentInputStateMachine.lastCleanTurnEndAt`).
  public let lastCleanTurnEndAt: Date?
  /// A turn is open in the pane by its own lifecycle signals (`AgentInputStateMachine.isTurnOpen`), whatever
  /// the state and the holds say. No default: a caller that left it out would read every pane as between turns.
  public let isTurnOpen: Bool
  /// The session's teammates, background sub-agents and scheduled tasks (`AgentInputStateMachine.dependents`); a Codex
  /// session's sub-agents. No default: a caller that left it out would let a rotation end them unasked.
  public let dependents: SessionDependents
  /// What the Claude session runs with now (`AgentPaneSignals.session`), for its fresh session to keep (Q119). The
  /// default knows nothing: the fresh session starts as before.
  public let session: ClaudeSessionSettings
  /// What the Codex session runs with now (`AgentPaneSignals.codexSession`), for its fresh session to keep (Q119, CX8).
  public let codexSession: CodexSessionSettings
  /// Corc's "can't tell" about a Codex sub-agent has stood long enough to ask (`AgentPaneMonitor.isCodexSubAgentAskDue`).
  /// Until then it is a wait, in the verdict's words, with no banner to click: a moment's doubt asks nothing (N8).
  public let isSubAgentDoubtDue: Bool
  /// Corc lets go of that doubt now: 30 quiet minutes (`AgentPaneMonitor.isCodexSubAgentDoubtLetGo`). The default holds.
  public let isSubAgentDoubtLetGo: Bool
  /// A goal drives this Codex session now (`AgentPaneSignals.isCodexGoalDriven`, G3).
  public let isGoalDriven: Bool
  /// The owner pressed Enter in this Codex pane, and no token count has come since (`AgentPaneSignals.isCodexEnterAwaitingCount`).
  public let isEnterAwaitingCount: Bool
  /// This Codex pane's status row says Plan mode now (`CodexScreenReader.showsPlanMode`): Shift-Tab writes no record until the next turn (CX8h).
  public let isPlanModeShown: Bool

  public init(
    agent: AgentRef, provider: Provider, state: AgentInputState, holds: [InjectionHold]?, reading: ContextReading,
    lastCleanTurnEndAt: Date?, isTurnOpen: Bool, dependents: SessionDependents,
    session: ClaudeSessionSettings = ClaudeSessionSettings(), codexSession: CodexSessionSettings = CodexSessionSettings(),
    isSubAgentDoubtDue: Bool = false, isGoalDriven: Bool = false, isEnterAwaitingCount: Bool = false, isPlanModeShown: Bool = false,
    isSubAgentDoubtLetGo: Bool = false
  ) {
    self.agent = agent
    self.provider = provider
    self.state = state
    self.holds = holds
    self.reading = reading
    self.lastCleanTurnEndAt = lastCleanTurnEndAt
    self.isTurnOpen = isTurnOpen
    self.dependents = dependents
    self.session = session
    self.codexSession = codexSession
    self.isSubAgentDoubtDue = isSubAgentDoubtDue
    self.isSubAgentDoubtLetGo = isSubAgentDoubtLetGo
    self.isGoalDriven = isGoalDriven
    self.isEnterAwaitingCount = isEnterAwaitingCount
    self.isPlanModeShown = isPlanModeShown
  }
}

/// The App's signals, as SessionRotation reads them (§3.4, I6, I9, I30). Pure.
public enum RotationObservationMaker {
  public static let notWatched = "Corc isn't watching this session."

  public static func observation(
    _ pane: RotationPaneReading, work: GenerationWork, protectedOperations: [ProtectedOperation],
    owner: OwnerCommand?, settings: RotationTrigger, isOptedOut: Bool, usagePressure: UsagePressure? = nil,
    cliHelpers: [ProtectedOperation] = [], stopPhase: [ProtectedOperation] = []
  ) -> RotationObservation {
    let pause = readingPause(of: pane)
    return RotationObservation(
      agent: pane.agent, reading: pause == .enterSinceLastCount ? nil : reading(of: pane), work: work, input: input(of: pane),
      protectedOperations: protectedOperations, owner: owner, usagePressure: usagePressure, settings: settings,
      isOptedOut: isOptedOut, dependents: dependentsHolding(pane), carried: carried(pane), isGoalDriven: pane.isGoalDriven,
      readingPause: pause, isSizeSettling: isSizeSettling(pane),
      subAgentDoubtsLetGo: pane.isSubAgentDoubtLetGo ? pane.dependents.unclearSubAgents : 0, cliHelpers: cliHelpers,
      stopPhase: stopPhase)
  }

  /// The pane's size is on its way, and nothing that stands holds it: what `input` says now is no news (CX8h). The size changes as Corc's own banner changes, so a banner that spoke here would move the pane again.
  static func isSizeSettling(_ pane: RotationPaneReading) -> Bool {
    guard pane.provider == .codex, let holds = pane.holds else { return false }
    return holds.contains(.codexScreenUnclear(.sizeSettling)) && holds.allSatisfy(isMomentary)
  }

  /// Why this Codex pane's reading can't be read until the next turn's count (CX8's review, F2 and F3). A Claude pane's never says.
  static func readingPause(of pane: RotationPaneReading) -> ReadingPause? {
    guard pane.provider == .codex else { return nil }
    if pane.isEnterAwaitingCount { return .enterSinceLastCount }
    return pane.reading.isCompactedWithNoNumberYet ? .compactedNoNumberYet : nil
  }

  /// What holds a rotation of the pane, with a banner the owner can answer: all of its dependents, but a sub-agent Corc
  /// can't tell of only once that doubt has stood (`isSubAgentDoubtDue`), and no longer once Corc let go of it.
  static func dependentsHolding(_ pane: RotationPaneReading) -> SessionDependents {
    pane.isSubAgentDoubtDue && !pane.isSubAgentDoubtLetGo ? pane.dependents : pane.dependents.withoutUnclear
  }

  /// What a session's fresh session keeps (Chase's Q119, 2026-10-12). Claude: the model it runs now when a `/model`
  /// changed it, and its permission mode now. Codex (CX8): the model, effort, approval policy and sandbox of its newest `turn_context`.
  public static func carried(_ pane: RotationPaneReading) -> CarriedSession {
    guard pane.provider == .claude else {
      return CarriedSession(
        model: pane.codexSession.model, effort: pane.codexSession.effort, codexPermissions: pane.codexSession.permissions,
        isPlanMode: pane.codexSession.isPlanMode, isPlanModeShown: pane.isPlanModeShown)
    }
    return CarriedSession(model: pane.session.changedModelID, permissionMode: pane.session.permissionMode)
  }

  /// `atPrompt` only on an allowed verdict, never on quiet output alone (I9). A failed turn, a full
  /// context and an exited CLI keep their own states — but only once the turn is over: a limit Codex
  /// reports mid-turn (its token count) comes before that turn's `task_complete`, and a Corc-built
  /// handoff started then would retire the CLI mid-turn, leaving its turn open (C0b delta 7). While a
  /// turn still runs the pane is busy. A Codex pane before its first turn end is `beforeFirstTurn` (I25);
  /// anything else is busy, with the verdict's own words.
  ///
  /// Defense in depth (review-install MUST-1): a pane whose own turn is open by the machine's phase is busy
  /// whatever the holds and the state say — unwatched holds, a compaction just finished, a full context
  /// reported while the turn runs. A full context then never reads as a safe point for a Corc-built
  /// handoff, which would retire the CLI mid-turn. Either provider (A1, CX8).
  ///
  /// A prompt that shows with no turn of the Claude pane's own open — a sub-agent's permission prompt, or one
  /// Claude's unmarked notice told of — says nothing of the pane's turn (review-H SHOULD 2): a full lead keeps
  /// its "context full" reading, and an idle one is busy only as any pane with a hold is. A prompt among a Codex
  /// pane's holds reads busy, fail closed: its overlays come with a turn open, and it has no such notice.
  ///
  /// A pane whose writes are paused — a change its own self-check found, a version Corc can't read — is busy,
  /// with the pause's words, whatever its state (review-anyver F1; Chase's "Stop until fixed"): a limit, a full
  /// context or a failed turn there is no safe point for a Corc-built handoff either, so no rotation and no move
  /// starts from it. Relaunch stays the manual route.
  ///
  /// A sub-agent Corc can't tell of, once `dependentsHolding` names it, is the policy's to hold, with its banner: Rotate
  /// Anyway passes it there, and for the handoff request's own verdict (CX8). Here it would read busy for good.
  public static func input(of pane: RotationPaneReading) -> RotationInputState {
    let holds = dependentsHolding(pane).unclearSubAgents > 0 ? pane.holds?.filter { $0 != .codexSubAgentUnclear } : pane.holds
    let isOwnTurnRunning = { (hold: InjectionHold) in
      isTurnRunning(hold) && !(pane.provider == .claude && !pane.isTurnOpen && isPrompt(hold))
    }
    if let running = holds?.first(where: isOwnTurnRunning) { return .busy(running.text) }
    if pane.isTurnOpen { return .busy(InjectionHold.agentWorking.text) }
    if let paused = holds?.first(where: isWritesPaused) { return .busy(paused.text) }
    switch pane.state {
    case .exited: return .exited
    case .limitBlocked: return .limitBlocked
    case .contextExhausted: return .contextExhausted
    case .turnFailed: return .turnFailed
    default: break
    }
    guard let holds else { return .busy(notWatched) }
    guard let first = holds.first else { return .atPrompt }
    if pane.provider == .codex, holds.contains(.firstTurnPending) { return .beforeFirstTurn }
    return idleInput(holds, first: first, provider: pane.provider)
  }

  /// "Rotating when the agent pauses" would be false here: no turn runs, and the agent has paused (CX8g, live: 96 s on an idle pane, with no word of what it waited for). What the owner left comes first, in
  /// words that say what to do. Corc's own text in the box next to it, as only the owner can take it out. A hold that passes by itself gets short words, so the banner doesn't jump. Claude's other words stay.
  private static func idleInput(_ holds: [InjectionHold], first: InjectionHold, provider: Provider) -> RotationInputState {
    if let left = holds.first(where: isOwnWriteInBox) { return .idleHold(left.text) }
    if let draft = holds.first(where: isDraft) { return .idleHold(provider == .codex ? draftInTheBox : draft.text) }
    if holds.contains(.unseenEnter) { return .idleHold(InjectionHold.unseenEnter.text) }
    guard provider == .codex else { return .busy(first.text) }
    return .idleHold(holds.first { !isMomentary($0) }?.text ?? rotatingInAMoment)
  }

  /// What an idle Codex pane says of a key or text the owner left. Sending it or erasing it frees the rotation, and a key that typed nothing passes by itself once the box has stood empty (`AgentInputStateMachine.notingBoxLook`). The hold doesn't tell a key from text, so the words stand for both: an Esc or a Shift-Tab typed no text (CX8j, live: about 5 s with an empty box).
  public static let draftInTheBox = "You typed or pressed a key in this session. Corc rotates once the box stands empty, so send or erase any text there."
  /// What it says while a hold passes by itself.
  public static let rotatingInAMoment = "Rotating in a moment."

  private static func isOwnWriteInBox(_ hold: InjectionHold) -> Bool {
    if case .ownWriteInBox = hold { return true }
    return false
  }

  private static func isDraft(_ hold: InjectionHold) -> Bool { hold == .userTyping || hold == .userDraft }

  /// A hold that passes in a moment with nothing done: output settling, a turn's end settling, a frame or a size on its way.
  private static func isMomentary(_ hold: InjectionHold) -> Bool {
    switch hold {
    case .recentOutput, .turnSettling, .codexScreenUnclear(.sizeSettling), .codexScreenUnclear(.redrawing), .codexScreenUnclear(.statusLineMoving), .codexScreenUnclear(.keyJustPressed): true
    default: false
    }
  }

  /// The verdict's holds that say a turn has not ended: its work, its dialog, its compaction.
  static func isTurnRunning(_ hold: InjectionHold) -> Bool {
    switch hold {
    case .agentWorking, .turnInterrupted, .permissionPrompt, .elicitationDialog, .compacting: true
    default: false
    }
  }

  /// The verdict's hold that says no write may reach the pane at all (rule 1).
  static func isWritesPaused(_ hold: InjectionHold) -> Bool {
    if case .writesPaused = hold { return true }
    return false
  }

  /// A permission prompt or a dialog: a turn of the pane's own only when one is open.
  static func isPrompt(_ hold: InjectionHold) -> Bool {
    switch hold {
    case .permissionPrompt, .elicitationDialog: true
    default: false
    }
  }

  /// The signals' reading, labeled as they label it. A reading of no generation or with no source is
  /// none at all; the budget path carries such a session. A Codex token count names no generation: it comes from the rollout
  /// the pane's own process writes, read from its launch on, so it is the pane's. Without this, 70 and 90 never fire on Codex (CX8).
  public static func reading(of pane: RotationPaneReading) -> RotationReading? {
    let reading = pane.reading
    guard let generation = generation(of: reading, in: pane), let source = source(reading.source) else { return nil }
    return RotationReading(
      generation: generation, fraction: fraction(reading), usedTokens: reading.usedTokens,
      windowTokens: reading.windowTokens, confidence: confidence(reading.label), source: source,
      isAfterLastTurnEnd: isAfterLastTurnEnd(reading.observedAt, pane.lastCleanTurnEndAt))
  }

  private static func generation(of reading: ContextReading, in pane: RotationPaneReading) -> Generation? {
    if let raw = reading.generation { return Generation(rawValue: raw) }
    return reading.source == .codexTokenCount ? pane.agent.generation : nil
  }

  /// The reading's own percent — Claude's number, checked against its tokens by the fold — and tokens
  /// over the window only with no percent: a forged token count alone never drives a rotation.
  static func fraction(_ reading: ContextReading) -> Double? {
    if let percent = reading.usedPercent { return Double(percent) / 100 }
    guard let used = reading.usedTokens, let window = reading.windowTokens, window > 0 else { return nil }
    return Double(used) / Double(window)
  }

  static func confidence(_ label: ContextReading.Label) -> ContextConfidence {
    switch label {
    case .exact: .exact
    case .estimated: .estimated
    case .stale: .stale
    case .unavailable: .unavailable
    }
  }

  static func source(_ source: ContextReading.Source) -> ReadingSource? {
    switch source {
    case .claudeStatusLine: .statusLine
    case .claudeTranscript: .transcript
    case .codexTokenCount: .rollout
    case .claudeCompaction: .compaction
    case .none: nil
    }
  }

  /// Taken at or after the generation's last clean turn end (Gate FINAL #2); never before the first.
  static func isAfterLastTurnEnd(_ observedAt: Date?, _ lastTurnEnd: Date?) -> Bool {
    guard let observedAt, let lastTurnEnd else { return false }
    return observedAt >= lastTurnEnd
  }
}

/// Settings ▸ Automation ▸ Context & rotation, as one observation's trigger (§4, PF4, PF14). The App
/// passes SettingsCore's values; a change applies at the next observation (S3 #2).
public enum RotationSettingsMapping {
  public static func trigger(
    mode: SessionRotation.RotationMode, pendingPercent: Int, forcePercent: Int, tokenCap: Int?, noticeMinutes: Int,
    budgetTurns: Int, budgetWorkingMinutes: Int
  ) -> RotationTrigger {
    RotationTrigger(
      softThreshold: Double(pendingPercent) / 100, hardCeiling: Double(forcePercent) / 100,
      budgetTurns: budgetTurns > 0 ? budgetTurns : nil,
      budgetWorkingTime: budgetWorkingMinutes > 0 ? TimeInterval(budgetWorkingMinutes) * 60 : nil,
      tokenCap: tokenCap, minimumNotice: TimeInterval(max(0, noticeMinutes)) * 60, mode: mode)
  }
}
