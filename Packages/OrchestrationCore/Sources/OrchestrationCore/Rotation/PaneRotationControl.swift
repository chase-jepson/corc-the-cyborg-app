import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionRotation

/// What the rotation's pane control needs from the App (core-three F3 #1): I1b's signals, its injector
/// and the turn origins, and I1c's retire path, by agent generation. The App conforms over
/// `AgentSignalsService`, `PaneInjector`, `AutomationTurnOrigins` and `AgentLauncher`; the end-to-end
/// tests conform over real PTYs and AgentSignalsCore's monitors.
public protocol RotationPaneSeams: Sendable {
  /// The pane running `agent`'s generation while signals watch it (a staged successor included).
  func pane(of agent: AgentRef) async -> UUID?
  /// The owner's Rotate Anyway passed a Codex sub-agent Corc can't tell has ended, for this rotation's handoff request (CX8).
  func passSubAgentDoubt(pane: UUID) async
  /// The injector: the only automation writer (I1b #3).
  func inject(
    _ write: AutomationWrite, into pane: UUID, lease: AutomationLease, writeAhead: any AutomationWriteAhead
  ) async -> AutomationWriteOutcome
  func setRotationHold(_ isHeld: Bool, pane: UUID) async
  /// The fresh session that lost Plan mode waits for the owner (CX8). No default: a seam that forgot would let messages start turns there.
  func setPlanModeWait(_ isWaiting: Bool, pane: UUID) async
  func setInputLock(_ isLocked: Bool, pane: UUID) async
  /// What the pane's input machine holds that the user never sent, as of now (`unsentInput(now:)`, CT-76):
  /// typed text, or an Enter whose prompt never showed (lane-cx3 S3).
  func unsentInput(pane: UUID) async -> UnsentInput?
  /// A look at the pane's input box now reads across a change of its terminal's size (`ViewFacts.isAcrossResize`, CX8d). A seam that forgot says no, and the rotation stops on what it read.
  func isLookAcrossResize(pane: UUID) async -> Bool
  /// The pane runs a Codex session, and Type into Codex sessions is off now (CX8d). A seam that forgot says no, and the launch's own refusal stands.
  func isTypingOff(pane: UUID) async -> Bool
  /// The background processes under the pane's CLI now (`ProtectedOperationScan.backgroundProcesses`).
  func backgroundProcesses(pane: UUID) async -> [ProtectedOperation]
  /// What the pane's CLI started for itself that runs now (`ProtectedOperationScan.helpersInFlight`), whenever it was born, without what lives as long as the CLI. No default: one
  /// that forgot would answer "none", and retire would end a hook that still runs.
  func helpersInFlight(pane: UUID) async -> [ProtectedOperation]
  /// What the pane's CLI started at the end of the agent's last turn that still runs (`ProtectedOperationScan.stopPhase`). No default, as `helpersInFlight`.
  func stopPhaseProcesses(pane: UUID) async -> [ProtectedOperation]
  /// The session's teammates, background sub-agents and scheduled tasks (`AgentInputStateMachine.dependents`),
  /// on a drain made now, as `turnSettle`; none for a pane signals don't watch.
  func dependents(pane: UUID) async -> SessionDependents
  /// Whether a turn runs in the pane, or may still start on its own (`AgentInputStateMachine.turnSettle`),
  /// on a drain made now — every source read to its end, as the injector drains — never the timer's last;
  /// `.settled` for a pane signals don't watch. `handoff`: when the rotation's handoff was taken
  /// (`AgentPaneSignals.turnSettle(now:since:)`).
  func turnSettle(pane: UUID, since handoff: HandoffMark) async -> TurnSettle
  /// `pane`'s next turn is a rotation turn (PF11); `false`: it never started, so its origin goes
  /// (review-i1a N1, MED-7).
  func noteRotationTurn(_ isStarting: Bool, pane: UUID) async
  /// SIGTERM, up to 3 s, then the SIGKILL sweep of the tracked tree (A8). Never types.
  func retire(_ agent: AgentRef) async -> Bool
  /// `retire(_:)`, with what it left running for a `git` (lane-mark14 items 3 and 5: `TrackedProcessTree.EndReport`). A seam that forgot reports nothing left.
  func retireOutcome(_ agent: AgentRef) async -> RetireOutcome
  /// Ends the process with this saved identity, only while its pid still has that start time (I8).
  func end(process: AgentProcessIdentity) async -> Bool
  /// Rotate Anyway's end of a Stop-phase hook at the click (lane-mark12 item 9): as `end(process:)`, never a `git` (lane-mark13 item 1, `AgentPaneProcesses.end(process:neverGit:)`
  /// with `.wholeTree`). True when nothing of it runs any more.
  func endHook(process: AgentProcessIdentity) async -> Bool
}

extension RotationPaneSeams {
  public func retireOutcome(_ agent: AgentRef) async -> RetireOutcome { RetireOutcome(isEnded: await retire(agent)) }
  /// A seam that forgot ends no hook: a stall, never a kill.
  public func endHook(process: AgentProcessIdentity) async -> Bool { false }
  /// A seam that forgot passes nothing: the handoff request holds.
  public func passSubAgentDoubt(pane: UUID) async {}
  public func isLookAcrossResize(pane: UUID) async -> Bool { false }
  public func isTypingOff(pane: UUID) async -> Bool { false }
}

/// SessionRotation's live pane (F3 #1): the handoff request and "Continue" go through the injector as
/// one line each (a preface paste, then the guarded Enter, I26); the hold and the lock are the signals
/// service's; retirement is by signal only (A8, I19).
public struct PaneRotationControl: RotationSessionControl {
  public static let notWatched = "Corc isn't watching this session."
  public static let notARotationLine = "Corc only types its own rotation lines here."

  private let seams: any RotationPaneSeams

  public init(seams: any RotationPaneSeams) {
    self.seams = seams
  }

  public func write(_ line: String, to agent: AgentRef, lease: AutomationLease) async -> RotationWriteOutcome {
    guard let kind = RotationLineKind.of(line), let marker = RotationLineKind.nonce(in: line),
      case .success(let promptLine) = PromptLine.request(line, marker: marker)
    else { return .held(Self.notARotationLine) }
    guard let pane = await seams.pane(of: agent) else { return .held(Self.notWatched) }
    let write = AutomationWrite(kind: kind, injection: PromptInjection(line: promptLine))
    // Only the handoff request's turn is quiet (PF11); "Continue" starts real work, so its turn end
    // alerts as Chase's would (corc4's ruling, Q2).
    let origin: any AutomationWriteAhead =
      kind == .handoffRequest ? RotationTurnOrigin(seams: seams, pane: pane) : NoTurnOrigin()
    switch await seams.inject(write, into: pane, lease: lease, writeAhead: origin) {
    case .recorded: return .recorded
    case .notWritten(let reason): return .held(reason)
    case .uncertain(_, enterSent: false, _): return .leftInTheBox
    case .uncertain: return .uncertain
    }
  }

  public func hold(_ agent: AgentRef) async {
    guard let pane = await seams.pane(of: agent) else { return }
    await seams.setRotationHold(true, pane: pane)
  }

  public func release(_ agent: AgentRef) async {
    guard let pane = await seams.pane(of: agent) else { return }
    await seams.setRotationHold(false, pane: pane)
  }

  public func passSubAgentDoubt(_ agent: AgentRef) async {
    guard let pane = await seams.pane(of: agent) else { return }
    await seams.passSubAgentDoubt(pane: pane)
  }

  public func setPlanModeWait(_ isWaiting: Bool, of agent: AgentRef) async {
    guard let pane = await seams.pane(of: agent) else { return }
    await seams.setPlanModeWait(isWaiting, pane: pane)
  }

  public func lockInput(_ agent: AgentRef) async {
    guard let pane = await seams.pane(of: agent) else { return }
    await seams.setInputLock(true, pane: pane)
  }

  public func unlockInput(_ agent: AgentRef) async {
    guard let pane = await seams.pane(of: agent) else { return }
    await seams.setInputLock(false, pane: pane)
  }

  /// A pane Corc doesn't watch has no draft it can see, and its input lock never went on.
  public func unsentInput(_ agent: AgentRef) async -> UnsentInput? {
    guard let pane = await seams.pane(of: agent) else { return nil }
    return await seams.unsentInput(pane: pane)
  }

  /// No for a pane Corc doesn't watch: it has no look to wait for.
  public func isLookAcrossResize(_ agent: AgentRef) async -> Bool {
    guard let pane = await seams.pane(of: agent) else { return false }
    return await seams.isLookAcrossResize(pane: pane)
  }

  /// No for a pane Corc doesn't watch.
  public func isTypingOff(_ agent: AgentRef) async -> Bool {
    guard let pane = await seams.pane(of: agent) else { return false }
    return await seams.isTypingOff(pane: pane)
  }

  /// None for a pane Corc doesn't watch.
  public func backgroundProcesses(of agent: AgentRef) async -> [ProtectedOperation] {
    guard let pane = await seams.pane(of: agent) else { return [] }
    return await seams.backgroundProcesses(pane: pane)
  }

  /// None for a pane Corc doesn't watch.
  public func helpersInFlight(of agent: AgentRef) async -> [ProtectedOperation] {
    guard let pane = await seams.pane(of: agent) else { return [] }
    return await seams.helpersInFlight(pane: pane)
  }

  /// None for a pane Corc doesn't watch.
  public func stopPhaseProcesses(of agent: AgentRef) async -> [ProtectedOperation] {
    guard let pane = await seams.pane(of: agent) else { return [] }
    return await seams.stopPhaseProcesses(pane: pane)
  }

  /// None for a pane Corc doesn't watch: it has none Corc can see.
  public func dependents(of agent: AgentRef) async -> SessionDependents {
    guard let pane = await seams.pane(of: agent) else { return .none }
    return await seams.dependents(pane: pane)
  }

  /// Settled for a pane Corc doesn't watch: it has no turn Corc can see.
  public func turnSettle(of agent: AgentRef, since handoff: HandoffMark) async -> TurnSettle {
    guard let pane = await seams.pane(of: agent) else { return .settled }
    return await seams.turnSettle(pane: pane, since: handoff)
  }

  public func end(_ agent: AgentRef) async -> Bool {
    await seams.retire(agent)
  }

  public func retire(_ agent: AgentRef) async -> RetireOutcome {
    await seams.retireOutcome(agent)
  }

  public func end(process: AgentProcessIdentity) async -> Bool {
    await seams.end(process: process)
  }

  public func endHook(_ process: AgentProcessIdentity) async -> Bool {
    await seams.endHook(process: process)
  }
}

/// The write-ahead of a rotation line (§3.5): the turn it starts is a rotation turn from just before
/// the first byte (PF11). Any outcome but "recorded" means the turn may never start, so the origin
/// goes: a missed quiet skip only lets one alert through, a stale one would swallow Chase's next turn
/// end (MED-7).
struct RotationTurnOrigin: AutomationWriteAhead {
  let seams: any RotationPaneSeams
  let pane: UUID

  func typing(_ write: AutomationWrite) async throws {
    await seams.noteRotationTurn(true, pane: pane)
  }

  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {
    if case .recorded = outcome { return }
    await seams.noteRotationTurn(false, pane: pane)
  }
}

/// "Continue" records no origin: its turn is the successor's real work.
struct NoTurnOrigin: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}

/// Which rotation line a text is: exactly the handoff request or "Continue" for the nonce it holds.
/// Nothing else is ever typed by the rotation.
public enum RotationLineKind {
  public static func of(_ line: String) -> WriteKind? {
    guard let nonce = nonce(in: line) else { return nil }
    if line == RotationTemplates.handoffRequest(nonce: nonce) { return .handoffRequest }
    if line == RotationTemplates.continueLine(nonce: nonce) { return .continuePrompt }
    return nil
  }

  /// The nonce right after "Corc rotation " (or the old "CommandOS rotation "), as the line holds it.
  static func nonce(in line: String) -> String? {
    guard let rest = CorcWords.rotation.remainder(of: line) else { return nil }
    guard let colon = rest.firstIndex(of: ":") else { return nil }
    let nonce = String(rest[..<colon])
    return PromptMarkers.markers(in: nonce) == [nonce.lowercased()] ? nonce : nil
  }
}

/// The rotation's nonces (handoff and readiness): 16 lowercase hex digits. `PromptMarkers` compare
/// lowercased, so the request turn's recorded markers hold the nonce exactly as the coordinator looks
/// for it (`RotationCoordinator.activity`, A9).
public enum RotationNonce {
  public static func make() -> String {
    RotationEnvironment.randomNonce().lowercased()
  }
}
