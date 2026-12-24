import Foundation
import XCTest

/// The App has no test target: pins of failover's glue (core-three F5). The decisions are
/// OrchestrationCore's (`FailoverMoveBook`, `FailoverRun`, `FailoverTargets`, `NearLimitOfferSlot`, tested
/// there, a move over fake CLIs on real PTYs included); these pin that the App wires them, moves only
/// through F3's rotation, never types, and keeps the review-f4 orderings (B3, B10). Comments are removed
/// before anything is matched, so a comment can neither trip a pin nor satisfy one.
final class FailoverWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App")

  private static let folder = "Sources/Orchestration/Failover"
  private static let service = "\(folder)/FailoverService.swift"
  private static let offers = "\(folder)/FailoverService+Offers.swift"
  private static let confirm = "\(folder)/FailoverConfirm.swift"
  private static let sheets = "\(folder)/FailoverSheets.swift"
  private static let limits = "Sources/Orchestration/LimitWatch/LimitWatchService.swift"
  private static let rotation = "Sources/Orchestration/Rotation/RotationService.swift"
  private static let rotationAgents = "Sources/Orchestration/Rotation/RotationService+Agents.swift"
  private static let rotationAgent = "Sources/Orchestration/Rotation/RotationAgent.swift"
  private static let controller = "Sources/Orchestration/Automation/AgentAutomationController.swift"
  private static let presenter = "Sources/Orchestration/Context/PaneAutomationPresenter.swift"
  private static let askReader = "Sources/Corc/Bubble/CorcAskSourcesReader.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.lowerBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  private static func position(of text: String, in code: String) throws -> String.Index {
    try XCTUnwrap(code.range(of: text), "no \(text)").lowerBound
  }

  /// Every failover file, with its code.
  private static func failoverSources() throws -> [(path: String, code: String)] {
    let names = try FileManager.default.contentsOfDirectory(atPath: app.appendingPathComponent(folder).path)
    return try names.filter { $0.hasSuffix(".swift") }.sorted().map { ("\(folder)/\($0)", try code("\(folder)/\($0)")) }
  }

  // MARK: Wiring

  /// ⟲ The failover is the limit watch's `handOffs` and hears every rotation status; the controller sends
  /// it Hand Off Now, its availability and Rotate To….
  func testTheServiceIsWiredToTheLimitWatchTheRotationAndTheController() throws {
    let start = try Self.body(after: "func start()", in: Self.code(Self.service))
    XCTAssertTrue(start.contains("limits.handOffs = self"))
    XCTAssertTrue(start.contains("rotation.onStatusChange = { [weak self] agent, status, previous in"))
    XCTAssertTrue(start.contains("RunLoop.main.add(timer, forMode: .common)"))
    let controller = try Self.code(Self.controller)
    XCTAssertTrue(controller.contains("case .handOffNow: return failover.availability(action, pane: pane)"))
    XCTAssertTrue(controller.contains("func handOffNow(pane: UUID) { failover.handOffNow(pane: pane) }"))
    XCTAssertTrue(controller.contains("func rotate(pane: UUID, to target: RotationTarget) { failover.rotate(pane: pane, to: target) }"))
    let statusChanged = try Self.body(after: "private func statusChanged(", in: Self.code(Self.rotationAgents))
    let hears = try Self.position(of: "onStatusChange?(agent, status, previous)", in: statusChanged)
    XCTAssertTrue(hears < (try Self.position(of: "refreshDisplay(agent)", in: statusChanged)), "before the banner is drawn")
    XCTAssertTrue(hears < (try Self.position(of: "if status.phase == .rotated", in: statusChanged)))
  }

  /// ⟲ review-f5 MF4: the rotation's own Done and failed notices stay quiet for failover's moves — asked
  /// before F5 hears the status, since F5 may end its move on it; F5's batch notification names them.
  func testTheRotationsNoticesStayQuietForFailoversMoves() throws {
    let statusChanged = try Self.body(after: "private func statusChanged(", in: Self.code(Self.rotationAgents))
    let asks = try Self.position(of: "let isFailovers = RotationNotices.isFailovers(", in: statusChanged)
    XCTAssertTrue(statusChanged.contains("reason: status.reason ?? previous.reason, isFailoverMove: isFailoverMove?(agent) ?? false)"))
    XCTAssertTrue(asks < (try Self.position(of: "onStatusChange?(agent, status, previous)", in: statusChanged)))
    XCTAssertTrue(statusChanged.contains("if !isFailovers,\n        let notice = RotationNotices.done("))
    XCTAssertTrue(statusChanged.contains("if !isFailovers, let rollback = status.lastRollback, previous.lastRollback == nil,"))
    XCTAssertTrue(statusChanged.contains("if let notice = pendingNotice(agent, status, isFailovers: isFailovers, name: name) {"))
    XCTAssertEqual(statusChanged.components(separatedBy: "AgentNotice.post(").count - 1, 3)
    let start = try Self.body(after: "func start()", in: Self.code(Self.service))
    XCTAssertTrue(start.contains("rotation.isFailoverMove = { [weak self] agent in self?.book.runs[agent] != nil }"))
  }

  // MARK: A1, the kickoff rule (§16 corc4)

  /// ⟲ Failover never types and never builds a kickoff of its own: an owner's move is F3's
  /// `rotate(pane:to:reason:handoff:)` with `FailoverHandoff`'s origin (CommandOS builds the handoff when
  /// the agent can't run a turn), an automatic one the rotation's own trigger. The successor's kickoff is
  /// S3's templates, F3's input collector — no second path.
  func testFailoverMovesOnlyThroughTheRotationAndNeverTypes() throws {
    for (path, code) in try Self.failoverSources() {
      for name in ["injector", "inject(", "PaneInjector", ".write(", "RotationTemplates", "CommandOSHandoffBuilder", "kickoff",
        "launchSuccessor", "launcher?.launch(", "SuccessorLaunchRequest"]
      {
        XCTAssertFalse(code.contains(name), "\(path) names \(name)")
      }
    }
    let service = try Self.code(Self.service)
    let begin = try Self.body(after: "func begin(_ move: FailoverMove, again: Bool = false)", in: service)
    XCTAssertTrue(begin.contains("rotation.setUsagePressure(move.pressure, agent: agent)"))
    XCTAssertTrue(begin.contains("let handoff = FailoverHandoff.origin(for: hub.signals.snapshots[move.pane]?.state)"))
    XCTAssertTrue(
      begin.contains(
        "rotation.rotate(pane: move.pane, to: move.rotationTarget, reason: move.cause.rotationReason, handoff: handoff)"))
    let handOff = try Self.body(after: "func handOff(pane: UUID, to target: FailoverTarget)", in: service)
    XCTAssertTrue(handOff.contains("handoff: .commandOSBuilt"))
    XCTAssertTrue(handOff.contains("isAutomatic: true"))
    let observe = try Self.body(after: "private func observe(_ pane: AutomationPane", in: Self.code(Self.rotation))
    XCTAssertTrue(
      observe.contains("usagePressure: usagePressure[agentID].flatMap { $0.agent == pane.agent ? $0.pressure : nil }, cliHelpers: cliHelpers, stopPhase: stopPhase)"),
      "a successor never inherits its predecessor's move")
  }

  // MARK: review-f5 MF1–MF3

  /// ⟲ MF1 (c), review-f5d S-a: Keep working's handoff takes over the session's own waiting early handoff —
  /// a started one is sent again as the limit move — and only a move it can't take over keeps it out: then
  /// it falls back at once, so the limit banner never says "handing off" until the reset.
  func testKeepWorkingTakesOverTheWaitingMoveOrFallsBack() throws {
    let service = try Self.code(Self.service)
    let ask = try Self.body(after: "func ask(_ move: FailoverMove) -> Bool", in: service)
    XCTAssertTrue(ask.contains("guard !book.isAsked(move.agent) else { return false }"))
    let handOff = try Self.body(after: "func handOff(pane: UUID, to target: FailoverTarget)", in: service)
    let asks = try Self.position(of: "guard !ask(move) else { return }", in: handOff)
    let fallsBack = try Self.position(
      of: "if !takeOver(move) { limits.handOffFailed(pane: pane, reason: FailoverAvailability.alreadyAskedReason) }", in: handOff)
    XCTAssertTrue(asks < fallsBack)
    let takeOver = try Self.body(after: "private func takeOver(_ limitMove: FailoverMove) -> Bool", in: service)
    XCTAssertTrue(
      takeOver.contains("guard let next = book.upgrading(to: limitMove, uptime: BoundedProcess.awakeUptime()) else { return false }"),
      "a new plan's clock (SF-1)")
    XCTAssertTrue(takeOver.contains("book = next"))
    XCTAssertTrue(
      takeOver.contains("if book.runs[limitMove.agent] != nil, let move = book.moves[limitMove.agent] { begin(move, again: true) }"))
  }

  /// ⟲ MF1 (a, b), MF3, review-f5d S-c: every tick stops a move that only waits for its pause once its pane
  /// left, its limit cleared, its account is no longer near the limit, or its 10 minutes ran out — by its
  /// `stopSteps`: the owner's move withdrawn — only that move's request and run, never a Rotate Now sent
  /// since, so no Cancel (round 3 LOW-2); for an automatic one the trigger cleared and a run already granted
  /// for it interrupted — only a run of the move's reason, checked in the coordinator (review-f5d L-a); then
  /// it ends and falls back.
  func testAWaitingMoveIsStoppedWhenItNoLongerApplies() throws {
    let offers = try Self.code(Self.offers)
    let tick = try Self.body(after: "func tick()", in: offers)
    XCTAssertTrue(tick.contains("if case .stayed(let reason) = end { stop(agent, reason: reason) }"))
    XCTAssertTrue(tick.contains("let (next, lapsed) = book.lapsed { [self] move in lapse(of: move) }"))
    XCTAssertTrue(tick.contains("for (agent, reason) in lapsed { stop(agent, reason: reason) }"))
    let lapse = try Self.body(after: "private func lapse(of move: FailoverMove) -> String?", in: offers)
    XCTAssertTrue(lapse.contains("if hub.agent(ofPane: move.pane)?.agentID != move.agent {"))
    XCTAssertTrue(lapse.contains("case .limit: return isBlocked(move.pane) ? nil : \"the session continued\""))
    XCTAssertTrue(lapse.contains("case .nearLimit: return isNearLimit(move) ? nil :"))
    let stop = try Self.body(after: "func stop(_ agent: AgentID, reason: String)", in: Self.code(Self.service))
    XCTAssertTrue(stop.contains("guard let move = book.moves[agent], book.runs[agent]?.isRunning == false else { return }"))
    XCTAssertTrue(stop.contains("for step in move.stopSteps {"))
    XCTAssertTrue(
      stop.contains("case .cancelRequest: rotation.withdrawMove(of: agent, to: move.rotationTarget, reason: move.rotationReason)"))
    XCTAssertFalse(stop.contains(".cancelRotation"), "Cancel drops any request (LOW-2)")
    XCTAssertTrue(stop.contains("case .clearTrigger: rotation.clearUsagePressure(agent)"))
    XCTAssertTrue(stop.contains("case .interruptRun: rotation.interruptRun(of: agent, reason: move.rotationReason)"))
    XCTAssertTrue(stop.contains("ended(agent, .stayed(reason))"))
    let interrupt = try Self.body(after: "func interruptRun(of agent: AgentID, reason: RotationReason)", in: Self.code(Self.rotation))
    XCTAssertTrue(interrupt.contains("agents[agent]?.send(.interrupt(.cancelled, ifRunning: reason))"), "the reason is the coordinator's check (L-a)")
    XCTAssertTrue(
      try Self.code(Self.rotationAgent).contains(
        "case .interrupt(let rollback, let reason): await coordinator.interruptWithoutWaiting(rollback, ifRunning: reason)"))
    let withdraw = try Self.body(
      after: "func withdrawMove(of agent: AgentID, to target: RotationTarget, reason: RotationReason)",
      in: Self.code(Self.rotation))
    XCTAssertEqual(withdraw.trimmingCharacters(in: .whitespacesAndNewlines), "agents[agent]?.send(.withdraw(target, reason))")
    XCTAssertTrue(
      try Self.code(Self.rotationAgent).contains(
        "case .withdraw(let target, let reason): await coordinator.withdraw(to: target, reason: reason)"))
  }

  /// ⟲ review-rot2 LOW-1: the agent's pipeline never waits for a run to end. F5's stop goes in with the
  /// coordinator's `interruptWithoutWaiting`: a run stopped by a Claude turn that only looked typed waits for
  /// that turn's record, which comes next in this pipeline. A stop that waited held the record until the run's
  /// wait ran out, and the owner was blamed ("You typed").
  func testTheRotationPipelineNeverWaitsForARun() throws {
    let pipeline = try Self.body(after: "pipeline = Task {", in: Self.code(Self.rotationAgent))
    XCTAssertTrue(pipeline.contains("await coordinator.interruptWithoutWaiting(rollback, ifRunning: reason)"))
    for waits in ["coordinator.interrupt(", "waitForRun(", "rollBackForRelaunch("] {
      XCTAssertFalse(pipeline.contains(waits), "the pipeline waits for a run: \(waits)")
    }
  }

  /// ⟲ MF2: a waiting agent-written move whose pane hit its limit or filled its context is sent again with a
  /// CommandOS-built handoff.
  func testAWaitingMoveAtALimitIsSentAgainWithABuiltHandoff() throws {
    let offers = try Self.code(Self.offers)
    XCTAssertTrue(try Self.body(after: "func tick()", in: offers).contains("rebuildBlocked()"))
    let rebuild = try Self.body(after: "private func rebuildBlocked()", in: offers)
    XCTAssertTrue(rebuild.contains("book.needingBuiltHandoff(state: { [self] move in hub.signals.snapshots[move.pane]?.state })"))
    XCTAssertTrue(rebuild.contains("book = book.rebuilding(agent, uptime: BoundedProcess.awakeUptime())"), "a new plan's clock (SF-1)")
    XCTAssertTrue(rebuild.contains("if let move = book.moves[agent] { begin(move, again: true) }"))
  }

  /// ⟲ review-f5d L3: an owner's move sent again (rebuilt at a limit, or taken over by Keep working) that the
  /// rotation refuses now withdraws the request it sent before, so that request never fires untracked; a
  /// first send has none to withdraw. Withdrawn, not cancelled: an owner's Rotate Now goes on (LOW-2).
  func testARefusedResendCancelsTheEarlierRequest() throws {
    let begin = try Self.body(after: "func begin(_ move: FailoverMove, again: Bool = false)", in: Self.code(Self.service))
    let cancels = try Self.position(
      of: "if again { rotation.withdrawMove(of: move.agent, to: move.rotationTarget, reason: move.cause.rotationReason) }",
      in: begin)
    let ends = try Self.position(of: "ended(move.agent, .stayed(rotationRefusal(pane: move.pane) ?? FailoverRun.didNotStart))", in: begin)
    XCTAssertTrue(cancels < ends, "cancelled before it ends")
    let refused = try Self.position(of: "guard !rotation.rotate(", in: begin)
    XCTAssertTrue(refused < cancels, "only when the rotation refused it")
    XCTAssertEqual(begin.components(separatedBy: "rotation.withdrawMove(").count - 1, 1)
    XCTAssertFalse(begin.contains(".cancelRotation"), "Cancel drops any request (LOW-2)")
    XCTAssertTrue(
      begin.contains("guard !rotation.rotate(pane: move.pane, to: move.rotationTarget, reason: move.cause.rotationReason, handoff: handoff)"),
      "the withdrawal names the move the rotation was sent")
  }

  // MARK: review-f5 S1–S9 and the surviving mutants

  /// ⟲ S1, S3, N1: Rotation Off, Ask first and the opt-out hold an automatic move up front — the limit
  /// banner keeps its Hand Off and says why — and Keep working's handoff checks them again before it asks.
  func testAutomaticMovesAreHeldUpFrontWithTheReason() throws {
    let service = try Self.code(Self.service)
    let hold = try Self.body(after: "func automaticHold(pane: UUID, agent: AgentRef) -> String?", in: service)
    XCTAssertTrue(hold.contains("if let reason = rotationRefusal(pane: pane) { return reason }"))
    XCTAssertTrue(hold.contains("case .off: return \"Rotation is off in Settings ▸ Automation\""))
    XCTAssertTrue(hold.contains("case .ask: return \"Rotation is set to Ask first in Settings ▸ Automation\""))
    XCTAssertTrue(hold.contains("if hub.isRotationOptedOut(agent.agentID) { return \"Don't Rotate This Session is on\" }"))
    let move = try Self.body(after: "func automaticMove(for agent: AgentRef) -> MoveAllowance", in: service)
    XCTAssertTrue(move.contains("let hold = automaticHold(pane: pane, agent: agent)"))
    XCTAssertTrue(move.contains("return .refused(.held(hold))"))
    let handOff = try Self.body(after: "func handOff(pane: UUID, to target: FailoverTarget)", in: service)
    XCTAssertTrue(handOff.contains("if let reason = automaticHold(pane: pane, agent: agent) {"))
    XCTAssertTrue(handOff.contains("return limits.handOffFailed(pane: pane, reason: FailoverRun.reason(reason))"))
  }

  /// ⟲ N6: a limit move that does not finish falls back to waiting, and the limit banner says why.
  func testALimitMoveThatFailsFallsBack() throws {
    let fallBack = try Self.body(after: "private func fallBack(_ move: FailoverMove, reason: String)", in: Self.code(Self.service))
    XCTAssertTrue(fallBack.contains("if case .limit = move.cause { limits.handOffFailed(pane: move.pane, reason: reason) }"))
  }

  /// ⟲ S5, review-anyver F1: Hand Off Now's availability — the click's and the confirm answer's re-check — includes
  /// the controller's own checks; Rotate To and the automatic usage move check them too, the pane's live gate (a
  /// changed contract) included.
  func testHandOffReChecksTheControllersChecks() throws {
    let service = try Self.code(Self.service)
    let availability = try Self.body(
      after: "func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability", in: service)
    XCTAssertTrue(availability.contains("if let off = hub.offReason { return .unavailable(off) }"))
    XCTAssertTrue(availability.contains("if let reason = hub.liveAutomationUse(of: agent).reason { return .unavailable(reason) }"))
    let handOffNow = try Self.body(after: "func handOffNow(pane: UUID)", in: service)
    XCTAssertTrue(handOffNow.contains("checkedSubject(pane: pane, to: move.rotationTarget) == subject,"))
    XCTAssertTrue(handOffNow.contains("availability(.handOffNow, pane: pane).isAvailable else { return }"))
    let rotate = try Self.body(after: "func rotate(pane: UUID, to target: RotationTarget)", in: service)
    XCTAssertTrue(rotate.contains("hub.offReason == nil"))
    XCTAssertTrue(rotate.contains("hub.liveAutomationUse(of: agent).reason == nil"))
    let automatic = try Self.body(after: "func automaticHold(pane: UUID, agent: AgentRef) -> String?", in: service)
    XCTAssertTrue(automatic.contains("if let reason = hub.liveAutomationUse(of: agent).reason { return reason }"))
    XCTAssertFalse(service.contains("hub.automationUse(of:"), "a route that skips the pane's live gate")
  }

  /// ⟲ S8, S9, review-f5d M1/M2: the deadlines run on the monotonic clock — the start's, each status's
  /// (the wait's clock starts on one) and the tick's — and a Done whose journal read failed is a move.
  func testTheDeadlinesUseTheMonotonicClockAndADoneIsAMove() throws {
    let service = try Self.code(Self.service)
    XCTAssertTrue(try Self.body(after: "func pump()", in: service).contains("uptime: BoundedProcess.awakeUptime())"))
    XCTAssertTrue(
      try Self.body(after: "private func statusChanged(", in: service)
        .contains("book.noting(status, previous: previous, of: agent, at: Date(), uptime: BoundedProcess.awakeUptime())"))
    XCTAssertTrue(
      try Self.body(after: "func tick()", in: Self.code(Self.offers)).contains("book.overdue(atUptime: BoundedProcess.awakeUptime())"))
    let after = try Self.body(after: "private func afterRotation(", in: service)
    XCTAssertTrue(after.contains("let end = FailoverRun.confirmedEnd(activeAccount: active?.start.account, target: move.target.subscription)"))
    XCTAssertTrue(after.contains("let note = rotation.agents[agent]?.status.doneNote"))
    XCTAssertTrue(after.contains("book = book.finishing(agent, end: end, successorName: successorName, at: Date(), note: note)"))
  }

  // MARK: PF1

  /// ⟲ A move to the other vendor asks first, in §6's words; the same vendor goes at once.
  func testAMoveToTheOtherVendorAsksFirst() throws {
    let handOffNow = try Self.body(after: "func handOffNow(pane: UUID)", in: Self.code(Self.service))
    XCTAssertTrue(
      handOffNow.contains(
        "FailoverConfirm.ask(to: target.subscription.provider, from: record.subscription.provider, targetName: target.name)"))
    XCTAssertEqual(handOffNow.components(separatedBy: "askAfterLaunchCheck(move, expected: subject)").count - 1, 1)
    let asks = try Self.position(of: "FailoverConfirm.ask(", in: handOffNow)
    XCTAssertTrue(asks < (try Self.position(of: "askAfterLaunchCheck(move, expected: subject)", in: handOffNow)), "no move before the answer")
    let confirm = try Self.body(after: "static func ask(", in: Self.code(Self.confirm))
    XCTAssertTrue(confirm.contains("guard provider != current else {\n      sink?(true)\n      go()\n      return\n    }"))
    XCTAssertTrue(confirm.contains("alert.informativeText = FailoverText.otherVendorConfirm(to: provider)"))
    XCTAssertTrue(confirm.contains("let isYes = response == .alertFirstButtonReturn"))
    XCTAssertTrue(confirm.contains("sink?(isYes)\n      if isYes { go() }"))
    let sheets = try Self.code(Self.sheets)
    XCTAssertTrue(sheets.contains("if picked.subscription.provider != current.subscription.provider {\n          isConfirming = true"))
    XCTAssertTrue(sheets.contains("Text(picked.map { FailoverText.otherVendorConfirm(to: $0.subscription.provider) } ?? \"\")"))
  }

  /// ⟲ headed-1107d F1: a target that can't start in the folder (the launcher's own check, off the main actor) turns
  /// Hand Off Now off with its reason before any confirm, the bubble offers no button the cell shows off, and a fresh
  /// check runs right before the move — Hand Off and Rotate To another account alike. Rotate To's sheet says it too.
  func testTheOfferAndTheMoveCheckThatTheTargetCanStartInTheFolder() throws {
    let service = try Self.code(Self.service)
    let availability = try Self.body(after: "func availability(_ action: AgentAutomationAction, pane: UUID)", in: service)
    XCTAssertTrue(availability.contains("launchRefusal: target.flatMap { launchRefusal(pane: pane, to: $0) })"))
    let refusal = try Self.body(after: "private func launchRefusal(pane: UUID, to target: FailoverTarget)", in: service)
    XCTAssertTrue(refusal.contains("guard let subject = checkedSubject(pane: pane, to: RotationTarget(account: target.subscription, model: target.model))"))
    XCTAssertTrue(refusal.contains("if launchChecks.isDue(pane: pane, subject: subject, uptime: BoundedProcess.awakeUptime()) {"))
    XCTAssertTrue(refusal.contains("let start = launchChecks.starting(pane: pane, subject: subject)"))
    XCTAssertTrue(refusal.contains("let startedAt = BoundedProcess.awakeUptime()"))
    XCTAssertTrue(refusal.contains("Task { await checkLaunch(pane: pane, expected: subject, ticket: ticket, startedAt: startedAt) }"))
    XCTAssertTrue(refusal.contains("return launchChecks.offerRefusal(pane: pane, subject: subject)"))
    let subject = try Self.body(after: "private func checkedSubject(pane: UUID, to target: RotationTarget)", in: service)
    XCTAssertTrue(subject.contains("record.agent == agent, !record.launchDirectory.isEmpty"))
    XCTAssertTrue(subject.contains("agent: agent, folder: record.launchDirectory, target: target"))
    let check = try Self.body(after: "func checkLaunch(pane: UUID, to target: RotationTarget) async -> String?", in: service)
    XCTAssertTrue(check.contains("guard let expected = checkedSubject(pane: pane, to: target) else { return Self.missingSubject }"))
    XCTAssertTrue(check.contains("return await checkLaunch(pane: pane, expected: expected, ticket: nil, startedAt: BoundedProcess.awakeUptime())"))
    let operation = try Self.body(after: "private func checkLaunch(\n    pane: UUID, expected:", in: service)
    XCTAssertTrue(operation.contains("await launcher.launchRefusal(for: expected.target, replacing: expected.agent)"))
    XCTAssertTrue(operation.contains("guard hub.launcher === launcher, checkedSubject(pane: pane, to: expected.target) == expected else"))
    XCTAssertTrue(operation.contains("launchChecks = launchChecks.abandonedScheduled(ticket)"))
    XCTAssertTrue(operation.contains("launchChecks = launchChecks.answeredScheduled(ticket, refusal: refusal, startedAt: startedAt)"))
    XCTAssertTrue(operation.contains("launchChecks = launchChecks.answeredIndependent(pane: pane, subject: expected, refusal: refusal, startedAt: startedAt)"))
    XCTAssertTrue(operation.contains("return refusal"), "a direct call returns its own answer")
    let askAfter = try Self.body(after: "private func askAfterLaunchCheck(_ move: FailoverMove, expected:", in: service)
    let checked = try Self.position(of: "await checkLaunch(pane: move.pane, expected: expected, ticket: nil, startedAt: BoundedProcess.awakeUptime()) == nil", in: askAfter)
    XCTAssertTrue(checked < (try Self.position(of: "ask(move)", in: askAfter)), "checked before the move is asked")
    XCTAssertTrue(askAfter.contains("checkedSubject(pane: move.pane, to: move.rotationTarget) == expected"))
    XCTAssertTrue(try Self.body(after: "func handOffNow(pane: UUID)", in: service).contains("checkedSubject(pane: pane, to: move.rotationTarget) == subject"))
    let rotate = try Self.body(after: "func rotate(pane: UUID, to target: RotationTarget)", in: service)
    XCTAssertTrue(rotate.contains("askAfterLaunchCheck(move, expected: subject)"))
    XCTAssertFalse(rotate.contains(" ask("), "a move to another account that skips the check")
    let sheets = try Self.code(Self.sheets)
    XCTAssertTrue(
      sheets.contains("launchRefusals[account] = await failover.checkLaunch(pane: sheet.pane, to: RotationTarget(account: account, model: model))"))
    XCTAssertTrue(try Self.body(after: "private func refusal(_ picked: RotateToOption?)", in: sheets).contains("return launchRefusals[picked.subscription]"))
    XCTAssertTrue(refusal.contains("let startedAt = BoundedProcess.awakeUptime()"), "the scheduled check is stamped before its Task")
    XCTAssertTrue(check.contains("startedAt: BoundedProcess.awakeUptime()"), "a direct check is stamped before suspension")
    // review-handoff F4: Rotate To checks again at the click, and a refusal keeps the sheet open with why.
    let sheetRotate = try Self.body(after: "private func rotate(to picked: RotateToOption?)", in: sheets)
    let recheck = try Self.position(
      of: "if !picked.isCurrent, let failover, let why = await failover.checkLaunch(pane: sheet.pane, to: target) {", in: sheetRotate)
    XCTAssertTrue(recheck < (try Self.position(of: "automation.rotate(pane: sheet.pane, to: target)", in: sheetRotate)))
    XCTAssertTrue(sheetRotate.contains("launchRefusals[picked.subscription] = why\n        return"))
  }

  /// ⟲ review-handoff2 L3: Rotate To's check at the click reads config files and may run git (seconds): Rotate is off while
  /// it runs, and a sheet closed before its answer (Cancel, or any other close) moves nothing.
  func testRotateToMovesNothingWhenTheSheetClosesBeforeTheCheckAnswers() throws {
    let sheets = try Self.code(Self.sheets)
    let rotate = try Self.body(after: "private func rotate(to picked: RotateToOption?)", in: sheets)
    XCTAssertTrue(rotate.contains("guard let picked, check == nil else { return }"), "a second click starts a second check")
    XCTAssertTrue(rotate.contains("check = Task {\n      defer { check = nil }"))
    let cancelled = try Self.position(of: "guard !Task.isCancelled else { return }", in: rotate)
    XCTAssertTrue(try Self.position(of: "await failover.checkLaunch(pane: sheet.pane, to: target)", in: rotate) < cancelled)
    XCTAssertTrue(cancelled < (try Self.position(of: "automation.rotate(pane: sheet.pane, to: target)", in: rotate)), "a closed sheet moves")
    XCTAssertTrue(try Self.body(after: "private func close()", in: sheets).contains("check?.cancel()\n    onDone()"))
    XCTAssertTrue(sheets.contains("title: \"Rotate To — \\(sheet.agentName)\", onDone: close, doneTitle: \"Cancel\","), "Cancel skips close")
    XCTAssertTrue(sheets.contains(".onDisappear { check?.cancel() }"))
    XCTAssertTrue(sheets.contains("|| refusal(picked) != nil || check != nil)"), "Rotate stays clickable while the check runs")
  }

  /// ⟲ Chase 11-07 ("Say why, in both"), review-handoff F2: while Hand Off can't run, the cell's banner words say why, and
  /// Corc's bubble hears only that Hand Off's reason — no other off button is dropped from it.
  func testAHandOffThatCantRunSaysWhyInTheBannerAndTheBubble() throws {
    let presenter = try Self.code(Self.presenter)
    let content = try Self.body(after: "func content(_ banner: PaneAutomationBanner, pane: UUID)", in: presenter)
    XCTAssertTrue(content.contains("let why = handOffRefusal(on: banner, pane: pane).flatMap { FailoverText.handOffCantRun(on: banner, why: $0) }"))
    XCTAssertTrue(content.contains("SessionCellBannerContent(text: [banner.text, why].compactMap { $0 }.joined(separator: \" \"),"))
    let refusal = try Self.body(after: "func handOffRefusal(on banner: PaneAutomationBanner, pane: UUID)", in: presenter)
    XCTAssertTrue(refusal.contains("return offReason(of: .handOffNow, pane: pane)"))
    let reader = try Self.code(Self.askReader)
    XCTAssertTrue(reader.contains("handOffRefusal: entries.lazy.compactMap { presenter.handOffRefusal(on: $0.banner, pane: pane.id) }.first)"))
    XCTAssertFalse(reader.contains("unavailableActions"), "the bubble drops off buttons other than Hand Off")
  }

  /// ⟲ headed-1107d F3, F4: a run Try Again started is offered to the book before the status is noted, so a hand-off
  /// that didn't finish and then ran keeps its reason and its one notification (`FailoverMoveBook.retrying`).
  func testATryAgainOfAHandOffIsThatMoveAgain() throws {
    let statusChanged = try Self.body(after: "private func statusChanged(", in: Self.code(Self.service))
    let retrying = try Self.position(
      of: "book = book.retrying(agent, status: status, at: Date(), uptime: BoundedProcess.awakeUptime())", in: statusChanged)
    XCTAssertTrue(retrying < (try Self.position(of: "book.noting(status, previous: previous, of: agent,", in: statusChanged)))
  }

  /// ⟲ review-f3 B9: Rotate To's model is picked from the names CommandOS knows for the account's
  /// provider — Claude's Settings presets, the account's Codex model list read off the main thread — with
  /// the session's own model picked; there is no free-text model field.
  func testRotateToPicksAKnownModel() throws {
    let sheets = try Self.code(Self.sheets)
    let sheet = try Self.body(after: "struct FailoverRotateToSheet: View", in: sheets)
    XCTAssertFalse(sheet.contains("TextField("), "a free-text field is back")
    XCTAssertTrue(sheet.contains("Picker(\"Model\", selection: $model) {"))
    XCTAssertTrue(sheet.contains("ForEach(modelNames(picked ?? current), id: \\.self)"))
    XCTAssertTrue(
      try Self.body(after: "private func modelNames(_ option: RotateToOption)", in: sheet)
        .contains("RotateToModels.names(current: option.model, known: knownModels[option.subscription] ?? [])"))
    let known = try Self.body(after: "private static func knownModels(for account: Subscription) async", in: sheet)
    XCTAssertTrue(known.contains("ClaudeModelPreset.allCases.map(\\.rawValue)"))
    XCTAssertTrue(known.contains("Task.detached(priority: .utility) { CodexModelCatalog.presets(codexHome: home) }"))
  }

  // MARK: review-f4 B3, B8, B10

  /// ⟲ B3, review-f5 S10: Keep working's handoff waits for the arbiter's limit hit — a rotation before its
  /// input lock rolls back first — and none starts past cutover (A16), whether it was decided in the hit's own
  /// update or a later one. The order is OrchestrationCore's `LimitHandOffOrder` (tested there): every handoff
  /// goes through it, after this update's hit is told to it.
  func testKeepWorkingsHandoffWaitsForTheLimitHit() throws {
    let carryOut = try Self.body(after: "private func carryOut(", in: Self.code(Self.limits))
    let hit = try Self.position(
      of: "handOffOrder.limitHit(pane) { await registry.arbiter(for: agent.agentID).limitHit() }", in: carryOut)
    let order = try Self.position(of: "if let target = effects.handOff {", in: carryOut)
    XCTAssertTrue(hit < order, "this update's hit is told before its handoff asks")
    let handOff = try Self.body(after: "if let target = effects.handOff {", in: carryOut)
    XCTAssertTrue(handOff.contains("handOffOrder.handOff(pane) { [weak self] in"))
    XCTAssertTrue(handOff.contains("self?.handOffs?.handOff(pane: pane, to: target)"))
    XCTAssertTrue(handOff.contains("} failed: { [weak self] reason in"))
    XCTAssertTrue(handOff.contains("self?.handOffFailed(pane: pane, reason: reason)"))
    XCTAssertEqual(
      carryOut.components(separatedBy: "handOffs?.handOff(").count - 1, 1, "a handoff that skips the order (S10)")
    XCTAssertFalse(carryOut.contains("else if let target = effects.handOff"), "a later update's handoff skips the hit (S10)")
    XCTAssertTrue(try Self.code(Self.limits).contains("private let handOffOrder = LimitHandOffOrder()"))
  }

  /// ⟲ B8: the near-limit offer goes on the `.limit` slot only through `NearLimitOfferSlot`'s owner rule,
  /// and clears only itself.
  func testTheOfferUsesTheSlotsOwnerRule() throws {
    let offers = try Self.code(Self.offers)
    let show = try Self.body(after: "private func show(_ offer: PreemptiveOffer", in: offers)
    XCTAssertTrue(show.contains("if case .publish(let shown) = slot.offering(banner, board: hub.board.state, pane: pane, at: now) {"))
    XCTAssertTrue(show.contains("guard slot.shown == banner else { return false }"), "the window is recorded only when it shows")
    let withdraw = try Self.body(after: "private func withdraw(_ slot: inout NearLimitOfferSlot", in: offers)
    XCTAssertTrue(withdraw.contains("if slot.withdrawing(board: hub.board.state, pane: pane, at: Date()) == .clear { hub.board.clear(.limit, pane: pane) }"))
    for (path, code) in try Self.failoverSources() {
      let publishes = code.components(separatedBy: "hub.board.publish(").count - 1
      let clears = code.components(separatedBy: "hub.board.clear(").count - 1
      XCTAssertEqual(publishes, path == Self.offers ? 1 : 0, path)
      XCTAssertEqual(clears, path == Self.offers ? 1 : 0, path)
    }
  }

  /// ⟲ B10: after every won cutover — a failover's or a rotation's — the successor's limit watch looks at
  /// it at once, not at its next signal.
  func testASuccessorShowsItsLimitStateAtOnce() throws {
    let service = try Self.code(Self.service)
    let statusChanged = try Self.body(after: "private func statusChanged(", in: service)
    XCTAssertTrue(statusChanged.contains("if status.phase == .rotated, previous.phase != .rotated {"))
    let after = try Self.body(after: "private func afterRotation(", in: service)
    XCTAssertTrue(after.contains("if let pane { limits.refresh(pane: pane) }"))
    let refresh = try Self.body(after: "func refresh(pane: UUID)", in: Self.code(Self.limits))
    XCTAssertEqual(refresh.trimmingCharacters(in: .whitespacesAndNewlines), "update(pane, agent: hub.agent(ofPane: pane), events: [])")
  }

  // MARK: A15, I12

  /// ⟲ Keep working's move budget comes from the agent's lineage and Settings' number (PF8), and every
  /// batch's notification goes out.
  func testTheBudgetAndTheBatchNotifications() throws {
    let service = try Self.code(Self.service)
    let budget = try Self.body(after: "func automaticMove(for agent: AgentRef) -> MoveAllowance", in: service)
    XCTAssertTrue(budget.contains("lineage: rotation.lineages[agent.agentID]?.lineage, dailyMoves: settings.usageMovesPerDay, now: Date())"))
    let drain = try Self.body(after: "func drainNotices()", in: service)
    XCTAssertTrue(
      drain.contains(
        "for notice in notices {\n      AgentNotice.post(id: \"failover-\\(UUID())\", title: notice.title, body: notice.body, about: .failover)\n    }"))
    let after = try Self.body(after: "private func afterRotation(", in: service)
    XCTAssertTrue(after.contains("rotation.identities[agent] = FailoverText.identityBanner("))
    XCTAssertTrue(after.contains("rotation.refreshDisplay(agent)"))
    let display = try Self.body(after: "func refreshDisplay(_ agent: AgentID)", in: Self.code(Self.rotationAgents))
    XCTAssertTrue(display.contains("RotationBanners.display(rotation.status, facts: facts, time: Self.clockTime, use: use)"), "a Codex wait over the toggle says nothing of a fresh session (A15), and a stop offers no Try Again")
    XCTAssertTrue(display.contains("let facts = bannerFacts(agent, pane: pane)"))
    XCTAssertTrue(display.contains("let use = hub.liveAutomationUse(of: AgentRef(agentID: agent, generation: rotation.activeGeneration))"))
    let facts = try Self.body(after: "private func bannerFacts(_ agent: AgentID, pane: UUID) -> RotationBannerFacts", in: Self.code(Self.rotationAgents))
    XCTAssertTrue(facts.contains("hasHandoff: handoffFile(of: agent) != nil, identity: identities[agent],"))
  }
}
