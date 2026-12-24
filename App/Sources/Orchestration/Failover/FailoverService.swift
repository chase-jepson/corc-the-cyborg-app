import AgentSignalsCore
import AgentStateCore
import AppKit
import CommandOSShell
import CorcAsksCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionRotation
import SettingsCore

/// F5 — handing a session to another account (core-three plan §3.10, §6, AP-8). Glue only: the decisions
/// are OrchestrationCore's (`FailoverMoveBook`, `FailoverRun`, `FailoverTargets`, `FailoverBudget`,
/// `FailoverAvailability`, `NearLimitOfferSlot`) and SessionAllocation's (`PreemptiveHandoffRule`,
/// `MoveQueue`, `MoveBudget`); the move itself is F3's rotation to another account.
///
/// - Hand Off Now (the limit banner's, the near-limit offer's) and Rotate To another account are the
///   owner's moves: `RotationService.rotate(pane:to:reason:handoff:)`, with a Corc-built handoff when
///   the agent can't run a turn (A1). A move to the other vendor asks first (PF1).
/// - Keep working and the automatic early handoff are the rotation's own trigger (`UsagePressure`), so
///   every loop-guard hold applies (I16); the move budget stops them at the bound (A15, PF8).
/// - Moves to one target run one at a time, each after a fresh check, and each target's batch ends in one
///   notification naming every change (I23). A move to another account ends in the identity banner (I12).
/// - A limit move that does not finish falls back to waiting: the limit banner says why.
@MainActor
final class FailoverService {
  static let tickInterval: TimeInterval = 1

  let hub: AgentAutomationHub
  let rotation: RotationService
  let limits: LimitWatchService
  var book = FailoverMoveBook()
  /// Each agent's near-limit windows already offered or moved for (once per window; Not Now holds).
  var histories: [AgentID: PreemptiveHistory] = [:]
  var offers: [UUID: NearLimitOfferSlot] = [:]
  /// The cause of the near-limit offer each pane shows, for its Hand Off Now.
  var offered: [UUID: FailoverCause] = [:]
  /// The cell's name and account when each agent's latest rotation began: the identity banner's "was".
  private var runStarts: [AgentID: (name: String, account: Subscription)] = [:]
  /// The targets a fresh reading was asked for, until a move to them starts.
  private var readingsAsked: Set<Subscription> = []
  /// Whether each pane's move target can start in its folder, as last checked (headed-1107d F1): the offer is off with it.
  private var launchChecks = FailoverLaunchChecks()
  private var timer: Timer?

  init(hub: AgentAutomationHub, rotation: RotationService, limits: LimitWatchService) {
    self.hub = hub
    self.rotation = rotation
    self.limits = limits
  }

  func start() {
    guard timer == nil else { return }
    limits.handOffs = self
    rotation.onStatusChange = { [weak self] agent, status, previous in
      self?.statusChanged(agent, status, previous: previous)
    }
    // Its moves notify once per batch: the rotation's own Done and failed notices stay quiet (MF4).
    rotation.isFailoverMove = { [weak self] agent in self?.book.runs[agent] != nil }
    let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    rotation.onStatusChange = nil
    rotation.isFailoverMove = nil
    if limits.handOffs === self { limits.handOffs = nil }
  }

  // MARK: Facts

  var settings: AutomationSettings { hub.settings.automation }
  var accounts: [Subscription] { AgentToolchainConfiguration.current.accounts.map(\.subscription) }
  var isUsageOn: Bool { hub.usage?.isEnabled ?? false }
  var quotas: [Subscription: LaunchQuota] { hub.usage?.quotaFacts.mapValues(\.launchQuota) ?? [:] }

  func options(for record: AgentSessionRecord) -> [RotateToOption] {
    RotateToOption.options(
      current: record.subscription, sessionModel: record.model, accounts: accounts, quotas: quotas, isUsageOn: isUsageOn,
      models: limits.modelMapping, codexWritesEnabled: settings.codexWritesEnabled)
  }

  func accountName(_ subscription: Subscription) -> String {
    AccountName.of(subscription, among: accounts)
  }

  // MARK: Hand Off Now

  func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability {
    guard action == .handOffNow else { return .notBuiltYet }
    guard let agent = hub.agent(ofPane: pane), let record = hub.launcher?.rotationRecord(of: pane) else {
      return .unavailable("This pane runs no agent Corc launched.")
    }
    // The controller's own checks too, so the click and the confirm's answer re-check them (review-f5 S5).
    if let off = hub.offReason { return .unavailable(off) }
    if let reason = hub.liveAutomationUse(of: agent).reason { return .unavailable(reason) }
    let target = targetChoice(from: record.subscription, sessionModel: record.model).target
    let facts = FailoverAvailability.Facts(
      rotationRefusal: rotationRefusal(pane: pane), isMoveAsked: book.isAsked(agent.agentID),
      target: target, options: options(for: record), launchRefusal: target.flatMap { launchRefusal(pane: pane, to: $0) })
    return FailoverAvailability.refusal(facts).map(AutomationAvailability.unavailable) ?? .available
  }

  /// The last answer on whether `target`'s fresh session can start in `pane`'s folder, and a new check when it is due.
  private func launchRefusal(pane: UUID, to target: FailoverTarget) -> String? {
    guard let subject = checkedSubject(pane: pane, to: RotationTarget(account: target.subscription, model: target.model))
    else { return Self.missingSubject }
    if launchChecks.isDue(pane: pane, subject: subject, uptime: BoundedProcess.awakeUptime()) {
      let start = launchChecks.starting(pane: pane, subject: subject)
      launchChecks = start.checks
      if let ticket = start.ticket {
        let startedAt = BoundedProcess.awakeUptime()
        Task { await checkLaunch(pane: pane, expected: subject, ticket: ticket, startedAt: startedAt) }
      }
    }
    return launchChecks.offerRefusal(pane: pane, subject: subject)
  }

  private static let missingSubject = "This pane runs no agent Corc launched."
  private static let changedSubject = "This pane's agent or folder changed while Corc checked it."

  private func checkedSubject(pane: UUID, to target: RotationTarget) -> FailoverLaunchChecks.Subject? {
    guard let agent = hub.agent(ofPane: pane), let record = hub.launcher?.rotationRecord(of: pane),
      record.agent == agent, !record.launchDirectory.isEmpty
    else { return nil }
    return .init(agent: agent, folder: record.launchDirectory, target: target)
  }

  /// Why `target`'s fresh session can't start in `pane`'s folder now (the launcher's own check before a successor,
  /// `launchRefusal`), asked off the main actor: it reads config files and may run git. The answer is kept for the offer.
  func checkLaunch(pane: UUID, to target: RotationTarget) async -> String? {
    guard let expected = checkedSubject(pane: pane, to: target) else { return Self.missingSubject }
    return await checkLaunch(pane: pane, expected: expected, ticket: nil, startedAt: BoundedProcess.awakeUptime())
  }

  private func checkLaunch(
    pane: UUID, expected: FailoverLaunchChecks.Subject, ticket: FailoverLaunchChecks.ScheduledTicket?,
    startedAt: TimeInterval
  ) async -> String? {
    guard checkedSubject(pane: pane, to: expected.target) == expected, let launcher = hub.launcher else {
      if let ticket { launchChecks = launchChecks.abandonedScheduled(ticket) }
      return Self.changedSubject
    }
    let refusal = await Task.detached(priority: .userInitiated) {
      await launcher.launchRefusal(for: expected.target, replacing: expected.agent)
    }.value
    guard hub.launcher === launcher, checkedSubject(pane: pane, to: expected.target) == expected else {
      if let ticket { launchChecks = launchChecks.abandonedScheduled(ticket) }
      return Self.changedSubject
    }
    if let ticket {
      launchChecks = launchChecks.answeredScheduled(ticket, refusal: refusal, startedAt: startedAt)
    } else {
      launchChecks = launchChecks.answeredIndependent(pane: pane, subject: expected, refusal: refusal, startedAt: startedAt)
    }
    return refusal
  }

  /// Hand Off Now: the limit banner's or the near-limit offer's button. A move to the other vendor asks
  /// first (PF1).
  func handOffNow(pane: UUID) {
    guard availability(.handOffNow, pane: pane).isAvailable, let agent = hub.agent(ofPane: pane),
      let record = hub.launcher?.rotationRecord(of: pane),
      let target = targetChoice(from: record.subscription, sessionModel: record.model).target
    else { return }
    let state = hub.signals.snapshots[pane]?.state
    let move = FailoverMove(
      agent: agent.agentID, pane: pane, from: record.subscription, target: target,
      handoff: FailoverHandoff.origin(for: state), cause: cause(of: pane, state: state), isAutomatic: false,
      predecessorName: record.name)
    guard let subject = checkedSubject(pane: pane, to: move.rotationTarget) else { return }
    FailoverConfirm.ask(to: target.subscription.provider, from: record.subscription.provider, targetName: target.name) {
      [weak self] in
      guard let self, checkedSubject(pane: pane, to: move.rotationTarget) == subject,
        availability(.handOffNow, pane: pane).isAvailable else { return }
      askAfterLaunchCheck(move, expected: subject)
    }
  }

  /// `move`, once a fresh check says its target can start in the folder (headed-1107d F1): trust can change while the
  /// offer shows. Refused, nothing moves, and the offer shows the reason.
  private func askAfterLaunchCheck(_ move: FailoverMove, expected: FailoverLaunchChecks.Subject) {
    Task { [weak self] in
      guard let self, checkedSubject(pane: move.pane, to: move.rotationTarget) == expected,
        await checkLaunch(pane: move.pane, expected: expected, ticket: nil, startedAt: BoundedProcess.awakeUptime()) == nil,
        checkedSubject(pane: move.pane, to: move.rotationTarget) == expected
      else { return }
      ask(move)
    }
  }

  func perform(_ action: AutomationBannerAction, pane: UUID) {
    if action == .handOffNow { handOffNow(pane: pane) }
  }

  /// Why the pane's move is asked: its limit, the near-limit offer it shows, else the owner's own.
  private func cause(of pane: UUID, state: AgentInputState?) -> FailoverCause {
    if case .limitBlocked(let hit)? = state { return .limit(subject: accountName(hit.subscription), window: hit.window) }
    return offered[pane] ?? .owner
  }

  private func rotationRefusal(pane: UUID) -> String? {
    if case .unavailable(let reason) = rotation.availability(.rotateTo, pane: pane) { return reason }
    return nil
  }

  // MARK: Rotate To…

  /// Rotate To…: another model on the same account is F3's plain rotation; another account is a move
  /// (its identity banner and notification, I12). The sheet asked first for the other vendor (PF1).
  func rotate(pane: UUID, to target: RotationTarget) {
    guard let agent = hub.agent(ofPane: pane), let record = hub.launcher?.rotationRecord(of: pane), hub.offReason == nil,
      hub.liveAutomationUse(of: agent).reason == nil,
      FailoverTargets.providerRefusal(target.account.provider, codexWritesEnabled: settings.codexWritesEnabled) == nil
    else { return }
    let handoff = FailoverHandoff.origin(for: hub.signals.snapshots[pane]?.state)
    guard target.account != record.subscription else {
      rotation.rotate(pane: pane, to: target, reason: .owner, handoff: handoff)
      return
    }
    guard rotationRefusal(pane: pane) == nil else { return }
    let move = FailoverMove(
        agent: agent.agentID, pane: pane, from: record.subscription,
        target: FailoverTarget(
          subscription: target.account, name: accountName(target.account), model: target.model, reason: "Rotate To"),
        handoff: handoff, cause: .owner, isAutomatic: false, checksRoom: false, predecessorName: record.name)
    guard let subject = checkedSubject(pane: pane, to: move.rotationTarget) else { return }
    askAfterLaunchCheck(move, expected: subject)
  }

  /// Rotate To…'s accounts for `pane`, each with its reason (F5 #4).
  func rotateToOptions(pane: UUID) -> [RotateToOption] {
    guard hub.agent(ofPane: pane) != nil, let record = hub.launcher?.rotationRecord(of: pane) else { return [] }
    return options(for: record)
  }

  /// Rotate To…'s line on who writes the handoff (`FailoverHandoff`).
  func rotateToNote(pane: UUID) -> String {
    switch FailoverHandoff.origin(for: hub.signals.snapshots[pane]?.state) {
    case .agentWritten: "A fresh session takes over at the next pause, from a handoff this session writes."
    case .commandOSBuilt:
      "This session can't run a turn, so a fresh session takes over from a handoff Corc builds from the transcript."
    }
  }

  /// A move back History offers (§6): the account the latest move left, once it has room again, and why
  /// it can't run now (nil when it can). nil when there is none to offer.
  func moveBack(pane: UUID) -> (option: RotateToOption, isOtherVendor: Bool, refusal: String?)? {
    guard let agent = hub.agent(ofPane: pane), let record = hub.launcher?.rotationRecord(of: pane),
      let lineage = rotation.lineages[agent.agentID]?.lineage,
      let left = FailoverTargets.movedFrom(in: lineage), left != record.subscription,
      let option = options(for: record).first(where: { $0.subscription == left })
    else { return nil }
    let room = FailoverTargetPicker().choose(
      from: record.subscription, sessionModel: record.model, accounts: accounts, quotas: quotas, isUsageOn: isUsageOn,
      models: limits.modelMapping)
    guard room.assessments.first(where: { $0.subscription == left })?.isEligible == true else { return nil }
    let refusal = rotationRefusal(pane: pane) ?? option.unavailableReason.map { "\(option.name) \($0)." }
    return (option, left.provider != record.subscription.provider, refusal)
  }

  // MARK: The book

  /// Asks for `move`; false when another move of the agent is already asked, and this one was not taken.
  @discardableResult
  func ask(_ move: FailoverMove) -> Bool {
    guard !book.isAsked(move.agent) else { return false }
    book = book.asking(move)
    pump()
    return true
  }

  /// Starts each move whose turn came, after a fresh check of its target (A15).
  func pump() {
    for agent in book.nextInLine {
      guard let move = book.moves[agent] else { continue }
      guard hub.agent(ofPane: move.pane)?.agentID == agent, let record = hub.launcher?.rotationRecord(of: move.pane) else {
        book = book.withdrawing(agent)
        continue
      }
      let choice = targetChoice(from: record.subscription, sessionModel: record.model)
      let refusal = choice.assessments.first { $0.subscription == move.target.subscription }.map(\.refusal) ?? .excluded
      let observedAt = quotas[move.target.subscription]?.facts.observedAt
      let (next, answer) = book.starting(
        agent, refusal: refusal, usageObservedAt: observedAt, at: Date(), uptime: BoundedProcess.awakeUptime())
      book = next
      switch answer {
      case .start:
        readingsAsked.remove(move.target.subscription)
        begin(move)
      case .targetRefused(let refusal):
        fallBack(move, reason: "\(move.target.name): \(refusal.text)")
      case .waitForFreshUsage:
        // The next move needs a reading taken after the last one ended: ask for it once.
        if readingsAsked.insert(move.target.subscription).inserted { hub.usage?.requestReading(for: move.target.subscription) }
      case .waitBehind, .notQueued:
        break
      }
    }
    drainNotices()
  }

  /// A started move: the owner's through `rotate(to:…)`, an automatic one through the rotation's trigger.
  /// Sent `again` with a built handoff when its pane can no longer run a turn (MF2), or as Keep working's
  /// limit move (review-f5d S-a).
  func begin(_ move: FailoverMove, again: Bool = false) {
    guard let agent = hub.agent(ofPane: move.pane) else { return ended(move.agent, .stayed(FailoverRun.didNotStart)) }
    if move.isAutomatic {
      rotation.setUsagePressure(move.pressure, agent: agent)
      rotation.tickSoon()
      return
    }
    // The pane may have hit its limit since the click: who writes the handoff is decided now.
    let handoff = FailoverHandoff.origin(for: hub.signals.snapshots[move.pane]?.state)
    guard !rotation.rotate(pane: move.pane, to: move.rotationTarget, reason: move.cause.rotationReason, handoff: handoff)
    else { return }
    // The request sent before still waits in the coordinator: withdrawn, it never fires untracked
    // (review-f5d L3) — only it, never an owner's request sent since (round 3 LOW-2).
    if again { rotation.withdrawMove(of: move.agent, to: move.rotationTarget, reason: move.cause.rotationReason) }
    ended(move.agent, .stayed(rotationRefusal(pane: move.pane) ?? FailoverRun.didNotStart))
  }

  /// Stops a started move that is not running (review-f5 MF1, MF3) by its `stopSteps`: the owner's move
  /// withdrawn — only it (round 3 LOW-2); for an automatic one the trigger cleared and a run already granted
  /// interrupted (review-f5d S-c). Then it ends as stayed, and a limit move falls back to waiting.
  func stop(_ agent: AgentID, reason: String) {
    guard let move = book.moves[agent], book.runs[agent]?.isRunning == false else { return }
    for step in move.stopSteps {
      switch step {
      case .cancelRequest: rotation.withdrawMove(of: agent, to: move.rotationTarget, reason: move.rotationReason)
      case .clearTrigger: rotation.clearUsagePressure(agent)
      case .interruptRun: rotation.interruptRun(of: agent, reason: move.rotationReason)
      }
    }
    ended(agent, .stayed(reason))
  }

  /// A started move's end that is not a move: the session stays, and a limit move falls back to waiting.
  func ended(_ agent: AgentID, _ end: FailoverRun.End) {
    guard let move = book.moves[agent] else { return }
    switch end {
    case .stayed(let reason):
      book = book.finishing(agent, end: end, successorName: nil, at: Date())
      if move.isAutomatic { rotation.clearUsagePressure(agent) }
      fallBack(move, reason: reason)
      drainNotices()
    case .moved:
      break
    }
  }

  /// "If a handoff fails, the session falls back to waiting, and the banner says why" (§6).
  private func fallBack(_ move: FailoverMove, reason: String) {
    if case .limit = move.cause { limits.handOffFailed(pane: move.pane, reason: reason) }
  }

  func drainNotices() {
    let names = Dictionary(accounts.map { ($0, accountName($0)) }, uniquingKeysWith: { first, _ in first })
    let (next, notices) = book.drainingNotices(targetNames: names)
    book = next
    for notice in notices {
      AgentNotice.post(id: "failover-\(UUID())", title: notice.title, body: notice.body, about: .failover)
    }
  }

  // MARK: Statuses

  private func statusChanged(_ agent: AgentID, _ status: RotationStatus, previous: RotationStatus) {
    if status.phase.isRunning, !previous.phase.isRunning { noteRunStart(agent) }
    // Try Again on a hand-off that didn't finish runs that move again: its reason and its one notification (headed-1107d F3, F4).
    book = book.retrying(agent, status: status, at: Date(), uptime: BoundedProcess.awakeUptime())
    let (next, end) = book.noting(status, previous: previous, of: agent, at: Date(), uptime: BoundedProcess.awakeUptime())
    book = next
    if status.phase == .rotated, previous.phase != .rotated {
      afterRotation(agent, move: end == .moved ? book.moves[agent] : nil)
    }
    if let end, end != .moved { ended(agent, end) }
  }

  /// A rotation of `agent` began: the cell's name and account now are the identity banner's "was". Any
  /// earlier identity banner is over.
  private func noteRunStart(_ agent: AgentID) {
    rotation.identities[agent] = nil
    guard let active = rotation.agents[agent]?.activeGeneration,
      let pane = hub.signals.pane(of: AgentRef(agentID: agent, generation: active)),
      let record = hub.launcher?.rotationRecord(of: pane)
    else { return }
    runStarts[agent] = (record.name, record.subscription)
  }

  /// After any won cutover: the successor shows its limit state at once (review-f4 B10); a move to another
  /// account gets its identity banner (I12); F5's own move ends, and its batch notifies.
  private func afterRotation(_ agent: AgentID, move: FailoverMove?) {
    let start = runStarts.removeValue(forKey: agent)
    if move?.isAutomatic == true { rotation.clearUsagePressure(agent) }
    guard let registry = hub.registry else { return }
    Task {
      let active = await registry.lineage(of: agent, expectingHistory: true).lineage?.active
      let pane = active.flatMap { hub.signals.pane(of: AgentRef(agentID: agent, generation: $0.generation)) }
      if let pane { limits.refresh(pane: pane) }
      if let start, let active, active.start.account != start.account {
        rotation.identities[agent] = FailoverText.identityBanner(
          nowOn: accountName(active.start.account), was: start.name, reason: move?.cause.text ?? FailoverCause.owner.text)
        rotation.refreshDisplay(agent)
      }
      guard let move, book.moves[agent] == move else { return }
      // A journal read that failed doesn't undo the Done (review-f5 S9).
      let end = FailoverRun.confirmedEnd(activeAccount: active?.start.account, target: move.target.subscription)
      let successorName = pane.flatMap { hub.launcher?.rotationRecord(of: $0)?.name }
      // What the fresh session did not keep goes in the batch's line too (review-rq delta L5).
      let note = rotation.agents[agent]?.status.doneNote
      book = book.finishing(agent, end: end, successorName: successorName, at: Date(), note: note)
      pump()
    }
  }
}

// MARK: Keep working (LimitHandOffs)

extension FailoverService: LimitHandOffs {
  /// Whether an automatic move of `agent` may start now: `MoveBudget` from its lineage (A15, PF8, I16), then
  /// whether the rotation would run it at all. A hold is a refusal up front (review-f5 S1), so the limit
  /// banner keeps its Hand Off button and says why; a lineage still loading holds it until it loads, and
  /// Keep working then asks again (S3).
  func automaticMove(for agent: AgentRef) -> MoveAllowance {
    let budget = FailoverBudget.allowance(
      lineage: rotation.lineages[agent.agentID]?.lineage, dailyMoves: settings.usageMovesPerDay, now: Date())
    guard budget == .allowed, let pane = hub.signals.pane(of: agent), let hold = automaticHold(pane: pane, agent: agent)
    else { return budget }
    return .refused(.held(hold))
  }

  func targetChoice(from subscription: Subscription, sessionModel: String) -> FailoverTargetChoice {
    FailoverTargets.choose(
      from: subscription, sessionModel: sessionModel, accounts: accounts, quotas: quotas, isUsageOn: isUsageOn,
      models: limits.modelMapping, codexWritesEnabled: settings.codexWritesEnabled)
  }

  /// Keep working decided at a limit: an automatic move with a Corc-built handoff, through the
  /// rotation's own trigger. Refused at once, with the reason, when the rotation would never run it.
  func handOff(pane: UUID, to target: FailoverTarget) {
    guard let agent = hub.agent(ofPane: pane), let record = hub.launcher?.rotationRecord(of: pane),
      case .limitBlocked(let hit)? = hub.signals.snapshots[pane]?.state
    else { return limits.handOffFailed(pane: pane, reason: "the session isn't at its limit any more") }
    if let reason = automaticHold(pane: pane, agent: agent) {
      return limits.handOffFailed(pane: pane, reason: FailoverRun.reason(reason))
    }
    let move = FailoverMove(
      agent: agent.agentID, pane: pane, from: record.subscription, target: target, handoff: .commandOSBuilt,
      cause: .limit(subject: accountName(hit.subscription), window: hit.window), isAutomatic: true,
      predecessorName: record.name)
    guard !ask(move) else { return }
    // The session's own early handoff waits for its pause: it goes on as this limit move (review-f5d S-a).
    // Any other move keeps this one out, and the limit banner must not say "handing off" until the reset
    // (review-f5 MF1 c).
    if !takeOver(move) { limits.handOffFailed(pane: pane, reason: FailoverAvailability.alreadyAskedReason) }
  }

  /// review-f5d S-a: Keep working's `limitMove` takes over the session's own move that waits for its pause
  /// (`FailoverMoveBook.upgrading`): its end then reaches the limit banner. A started one is sent again as
  /// the limit move. False when there is none to take over.
  private func takeOver(_ limitMove: FailoverMove) -> Bool {
    guard let next = book.upgrading(to: limitMove, uptime: BoundedProcess.awakeUptime()) else { return false }
    book = next
    if book.runs[limitMove.agent] != nil, let move = book.moves[limitMove.agent] { begin(move, again: true) }
    return true
  }

  /// Why the rotation's own trigger would never move `agent` now; nil when it may. Rotation Off, Ask first
  /// (it waits for Rotate Now, which the limit banner hides) and Don't Rotate This Session hold every
  /// automatic rotation, usage moves included (lane-f5 default, corc4 ruling S1).
  func automaticHold(pane: UUID, agent: AgentRef) -> String? {
    if let reason = rotationRefusal(pane: pane) { return reason }
    if let reason = hub.liveAutomationUse(of: agent).reason { return reason }
    switch settings.rotation {
    case .off: return "Rotation is off in Settings ▸ Automation"
    case .ask: return "Rotation is set to Ask first in Settings ▸ Automation"
    case .automatic: break
    }
    if hub.isRotationOptedOut(agent.agentID) { return "Don't Rotate This Session is on" }
    return nil
  }
}
