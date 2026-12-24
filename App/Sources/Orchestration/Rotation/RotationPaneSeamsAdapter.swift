import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import SessionRotation

/// F3's pane control over the App (core-three F3 #1): I1b's signals (the hold, the lock, the pane of a
/// generation), its injector (the only writer), the turn origins (PF11) and I1c's retire path. The rules
/// are `PaneRotationControl`'s, tested in OrchestrationCore; this only reaches the App's objects.
struct RotationPaneSeamsAdapter: RotationPaneSeams {
  let hub: AgentAutomationHub

  func pane(of agent: AgentRef) async -> UUID? {
    await hub.signals.pane(of: agent)
  }

  func inject(
    _ write: AutomationWrite, into pane: UUID, lease: AutomationLease, writeAhead: any AutomationWriteAhead
  ) async -> AutomationWriteOutcome {
    await hub.injector.inject(write, into: pane, lease: lease, writeAhead: writeAhead)
  }

  func setRotationHold(_ isHeld: Bool, pane: UUID) async {
    await hub.signals.setRotationHold(isHeld, pane: pane)
  }

  func setPlanModeWait(_ isWaiting: Bool, pane: UUID) async {
    await hub.signals.setPlanModeWait(isWaiting, pane: pane)
  }

  func passSubAgentDoubt(pane: UUID) async {
    await hub.signals.passSubAgentDoubt(pane: pane)
  }

  func setInputLock(_ isLocked: Bool, pane: UUID) async {
    await hub.signals.setInputLock(isLocked, pane: pane)
  }

  func unsentInput(pane: UUID) async -> UnsentInput? {
    await hub.signals.unsentInput(pane: pane)
  }

  func isLookAcrossResize(pane: UUID) async -> Bool {
    await hub.signals.isLookAcrossResize(pane: pane)
  }

  func isTypingOff(pane: UUID) async -> Bool {
    await hub.signals.isCodexTypingOff(pane: pane)
  }

  /// The cutover's look at what would end with the process (review-install S1): a drain made now.
  func dependents(pane: UUID) async -> SessionDependents {
    guard let monitor = await hub.signals.monitor(of: pane) else { return .none }
    return await monitor.drainForWrite().signals.machine.dependents
  }

  /// The cutover's last look (C0b2 R5): a drain made now, as the injector's, off the main thread.
  func turnSettle(pane: UUID, since handoff: HandoffMark) async -> TurnSettle {
    guard let monitor = await hub.signals.monitor(of: pane) else { return .settled }
    let drained = await monitor.drainForWrite()
    return drained.signals.turnSettle(now: drained.now, since: handoff)
  }

  /// The cutover's rescan (review-f3 B3): the agent's work under the pane's CLI (`look`), never what the CLI started for itself, as the tick's scan leaves it out: what a server
  /// from launch starts still holds (lane-mark4 item 3). With what left the CLI's tree from the agent's work (lane-mark11 item 2): it keeps the work rules.
  func backgroundProcesses(pane: UUID) async -> [ProtectedOperation] {
    guard let look = await look(pane: pane) else { return [] }
    return ProtectedOperationScan.backgroundProcesses(in: look.tree, root: look.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)
      + (await workOrphans(pane: pane, look: look))
  }

  /// What the pane's CLI started for itself that runs (headed-89 U6, lane-mark6 item 1), from the same kind of look, without what it started at launch (lane-proc R2b): that lives as
  /// long as it does. What left the CLI's tree from one of its own is never here (lane-mark12 item 2): retire spares it.
  func helpersInFlight(pane: UUID) async -> [ProtectedOperation] {
    guard let look = await look(pane: pane) else { return [] }
    return ProtectedOperationScan.helpersInFlight(in: look.tree, root: look.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)
  }

  /// A look at the pane's CLI: its tree, root, turns, launch-time set and verdicts.
  private typealias Look = (tree: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, launchTime: LaunchTimeProcesses, verdicts: ChildVerdicts)

  /// What left the pane's CLI tree and still runs, with the look's root entry (lane-mark10 item 6, lane-mark11 item 2, lane-mark12 item 2); nil with none.
  private func orphans(pane: UUID, look: Look) async -> (root: ProcessSnapshotEntry, orphans: [TrackedProcessTree.Orphan])? {
    guard let launcher = await hub.launcher, let root = look.tree.first(where: { $0.pid == look.root }) else { return nil }
    let orphans = launcher.orphans(ofPane: pane)
    return orphans.isEmpty ? nil : (root, orphans)
  }

  /// What left the pane's CLI tree from the agent's work and still runs (lane-mark11 item 2): listed, held below the mark and named, and stopped only from a begin list.
  private func workOrphans(pane: UUID, look: Look) async -> [ProtectedOperation] {
    guard let found = await orphans(pane: pane, look: look) else { return [] }
    return ProtectedOperationScan.workOrphans(found.orphans, root: found.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)
  }

  /// What the pane's CLI started at the end of the agent's last turn that still runs (lane-mark6 item 7), from the same kind of look: no rotation types into it. Claude's Stop
  /// phase ends when its own direct hooks end, so what left its tree is never here (lane-mark12 item 2).
  func stopPhaseProcesses(pane: UUID) async -> [ProtectedOperation] {
    guard let look = await look(pane: pane) else { return [] }
    return ProtectedOperationScan.stopPhase(in: look.tree, root: look.root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)
  }

  /// The pane's CLI tree, read off the main thread, then the pane's turns, on a drain made after that read (lane-mark6 item 1): every process in the tree was born before the
  /// newest word the drain read, so each turn end that came before one is known. A pane signals don't watch has no record: what its CLI started is the agent's work, as on main
  /// (lane-mark8 item 2 step 8). Each child is placed once its records are in, and the tick's scan reads the same verdicts (lane-mark8 item 3). One an orphan came under keeps its
  /// verdict while that orphan runs (lane-mark12 item 3).
  private func look(pane: UUID) async -> Look? {
    guard let root = await hub.signals.session(of: pane)?.session.childPID, root > 0 else { return nil }
    let launchTime = hub.launchProcesses.value(of: pane)
    let tree = await OwnThread.run { ProtectedOperationScan.snapshot(root: root) }
    let turns = await hub.signals.monitor(of: pane)?.drainForWrite().signals.machine.turnWindows ?? .none
    let origins = (await hub.launcher)?.orphans(ofPane: pane).compactMap(\.origin) ?? []
    let verdicts = hub.childVerdicts.note(tree, root: root, turns: turns, at: Date(), pane: pane, orphanOrigins: origins)
    return (tree, root, turns, launchTime, verdicts)
  }

  /// `.owner` clears the origin: the turn never started (MED-7).
  func noteRotationTurn(_ isStarting: Bool, pane: UUID) async {
    await hub.turnOrigins.record(isStarting ? .rotation : .owner, pane: pane)
  }

  func retire(_ agent: AgentRef) async -> Bool {
    await retireOutcome(agent).isEnded
  }

  /// lane-mark14 items 3 and 5: the end's report, so the run's stopped note names only what retire ended, never what it left running for a `git`.
  func retireOutcome(_ agent: AgentRef) async -> RetireOutcome {
    guard let launcher = await hub.launcher else { return RetireOutcome(isEnded: true) }
    // lane-mark10 item 6, lane-mark12 items 1 and 2: what left the CLI's tree from one of its own trees is never ended here. The look is bounded, one that can't read in time spares
    // every recorded orphan, and with none recorded there is no look: Claude's plain retire, as on main. The orphans are read again after the look (lane-mark13 item 7).
    let pane = launcher.trackedPane(of: agent)
    let spared = await RetireSparing.spared({ pane.map { launcher.orphans(ofPane: $0) } ?? [] }) { await self.retireLook(of: agent) }
    let report = await launcher.retire(agent, sparing: spared)
    // lane-mark15 items 1 and 3: what retire signalled while it ran, so the note names only that, and whether the old CLI itself is held for a `git`.
    return RetireOutcome(
      isEnded: report.isEnded, leftForGit: report.leftForGit, isEndedButForGit: report.isEndedButForGit, signalled: report.signalled,
      isOldSessionHeld: report.isRootLeft)
  }

  /// Retire's look at the pane `agent` runs in (lane-mark12 item 1): the same look as the run's, for `RetireSparing`; nil when it can't read.
  private func retireLook(of agent: AgentRef) async -> RetireSparing.Look? {
    guard let pane = await hub.signals.pane(of: agent), let look = await look(pane: pane), let root = look.tree.first(where: { $0.pid == look.root }) else { return nil }
    return RetireSparing.Look(root: root, turns: look.turns, launchTime: look.launchTime, verdicts: look.verdicts)
  }

  func end(process: AgentProcessIdentity) async -> Bool {
    guard let launcher = await hub.launcher else { return false }
    return await launcher.end(process: process)
  }

  func endHook(process: AgentProcessIdentity) async -> Bool {
    guard let launcher = await hub.launcher else { return false }
    return await launcher.endHook(process: process)
  }
}
