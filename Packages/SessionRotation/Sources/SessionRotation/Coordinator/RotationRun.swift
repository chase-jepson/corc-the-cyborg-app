import struct AgentSignalsCore.CodexPermissions
import enum AgentSignalsCore.CodexSubAgentDoubt
import enum AgentSignalsCore.HandoffMark
import enum AgentSignalsCore.InjectionHold
import struct AgentSignalsCore.SessionDependents
import enum AgentSignalsCore.UnsentInput
import AgentStateCore
import CryptoKit
import Foundation
import enum SessionAllocation.Provider
import struct SessionAllocation.Subscription

/// One rotation from its first step after the safe point to `rotated` or `rolledBack`.
struct RotationRun {
  let id = UUID()
  var plan: RotationPlan
  let predecessor: AgentRef
  let target: RotationTarget
  /// The predecessor's permission mode when the run began, for the successor to keep (Q119). The launch reads the
  /// newest one again (`launchSettings`).
  let permissionMode: String?
  let generationReason: GenerationReason
  let lease: AutomationLease
  let isForced: Bool
  /// Made before the lease is asked for, so an interrupt that comes with the grant is not lost.
  let interruption: RotationInterruption
  /// When the coordinator decided to start it: activity recorded before this is no news to it.
  let startedAt: Date
  /// When an automatic plan's start went in `RotationGuards`; nil for the owner's own.
  let automaticStartAt: Date?
  /// The predecessor's provider: only a Claude turn can look typed and be Claude's own (V1j delta 1).
  let predecessorProvider: Provider
  /// When the first Claude turn that looked typed came in this run: a "You typed" it fired is provisional
  /// until `ownTurnVerdict` answers (review-cl3b SHOULD-2).
  var ownTurnCheckSince: Date?
  /// What stopped the run, when a turn that looked typed may have: Claude's own turn (its record,
  /// `backgroundTaskTurnStarted`, within `RotationCoordinator.ownTurnRecordWait`), or the owner's input (a key
  /// before that record, or no record in time). The first answer wins: a key before the record is never undone,
  /// and one after it changes nothing.
  let ownTurnVerdict = OneShot<RotationRollback>()
  var phase: RotationPhase = .awaitingSafePoint
  var handoffNonce: String?
  /// When Corc began to build the handoff from the transcript: what the predecessor does after this is in
  /// no handoff (review-rot4).
  var handoffBuiltAt: Date?
  /// Distinct from the handoff nonce (A7).
  var readinessNonce: String?
  var isRequestTurnSeen = false
  /// The lineage holds this rotation (a `rolledBack` must close it).
  var isInLineage = false
  var isHeld = false
  var isInputLocked = false
  var successorGeneration: Generation?
  /// The predecessor was in Plan mode, which no launch can start a Codex session in (0.166.0), or it still waits after losing it: the successor gets no "Continue", and it waits for the owner.
  var leavesPlanModeBehind = false
  /// The status row said Plan mode at a look since this run began. A later look may not see it: the run's own banner moves the pane, and a look across that reads no row. So it stands, and it holds Continue whatever the request's record says: the owner may have just switched. Only the row latches (CX8j). A record is old once the owner leaves Plan with Shift-Tab, and the newest one says what's true (`launchSettings`).
  var hasSeenPlanRow = false
  /// The session this run moved the wait after Plan mode from, for a rollback to give it back. A key there takes that back (`activity`).
  var ownerWaitMovedFrom: OwnerWait?
  /// Whether the successor launches with the message tools, asked once per run (review-cx D2).
  var successorMessageTools: Bool?
  var successor: SuccessorHandle?
  /// A launch that came back under the wrong identity: whether its process was ended by its own
  /// identity (never by the ref it reported).
  var strayEnded: Bool?
  var isCutoverWon = false
  /// Chase clicked Cancel during the run, even after another reason stopped it: a rollback that goes back
  /// to the safe point then brings nothing back (review-cl1b on rot1 (d)).
  var isCancelled = false
  /// lane-mark15 L1c: the run waits at the switch, with the old pane's input locked, for what the CLI started for itself (`settleHelpers`, shown as `.cutover`). Cancel there
  /// keeps the handoff the agent wrote.
  var isWaitingAtTheSwitch = false
  /// The cutover write failed and the journal can't say whether it landed: end nothing (recovery
  /// decides at the next launch).
  var isOutcomeUnknown = false
  /// A byte of the handoff request went in, or may have, or a fresh session is in the journal: this try spent something. One that didn't is no start against the hourly cap on Codex (CX8g).
  var hasSpentAnything = false
  /// The request held while the pane's size still moved. It says nothing of the pane, so it counts toward no failure (CX8g).
  var isHeldAcrossResize = false
  /// The request stands in a Codex pane's box with no Enter: only the owner can take it out (CX8j). Claude's rollback is as before.
  var isRequestInTheBox = false
  /// The run's wait for the Stop phase ended because what it waited for ended (lane-mark12 item 8): the CLI prints as its Stop phase ends, so the request waits for the pane's
  /// quiet, and a held write there counts toward no retry hold and no hourly cap.
  var hasWaitedOutStopPhase = false
  /// The owner's toggle went off during this run (`typingWentOff`). It dropped his request, and a rollback that was already under way must not bring it back.
  var hasTypingGoneOff = false
  /// The context's reading as a percent when this run began, when this run is the 90 % mark running on its own, or an owner's request it stood in for
  /// (`RotationTriggerPolicy.stopsAtTheMark`); nil for every other run. The stopped note says it (lane-mark10 item 8). Such a run
  /// stops what ran when it began, as Rotate Anyway does, and waits for what started later (headed-89 U6).
  var markPercent: Int?
  /// What that run passes: what ran when it began, before it typed its handoff request. Retire stops them with the predecessor's process. Nothing joins it later.
  var stoppedProcesses: [ProtectedOperation] = []
  /// When this run's one wait ends (`lateWaitLimit`), from the first look that waited: for what started after a mark run's handoff request; nil before then. The wait for the
  /// CLI's own, with a `git` in their trees, has its own limit (`helperWaitLimit`, lane-mark14 L1).
  var lateWaitUntil: Date?
  /// When this run's looks first found each of the CLI's own processes, a hook or one from between turns, by pid and start time (lane-mark9 items 4 and 5): each one is waited for
  /// `helperWaitLimit` from then. Only what the newest look found is kept.
  var cliOwnSince: [ProtectedOperation.Identity: Date] = [:]
  /// When this run's first look found one of the CLI's own: its waits for them all stop `cliOwnRunWaitLimit` after it (lane-mark9 item 4). nil before then.
  var cliOwnWaitStarted: Date?
  /// Sub-agents Corc can't tell of that this run started past, after 30 quiet minutes (`CodexSubAgentDoubt`). The run's own handoff turn is activity and brings the doubt back, so this stands for the run, and only for it: more of them holds.
  var subAgentDoubtsLetGo = 0
  /// The names the fresh session's kickoff gave.
  var namesInKickoff: [String] = []
  /// The handoff the agent wrote for this run (lane-mark12 item 9): one that goes back for the CLI's own hook keeps it for the next run.
  var capturedHandoff: CapturedHandoff?
  /// What the newest look at the predecessor found: a process gone by then ended by itself, and no one is told Corc stopped it.
  var foundAtLastLook: [ProtectedOperation] = []
  /// What the newest look at the CLI's own found that Rotate Anyway passed (lane-mark14, headed-mark5's FIX): retire ends it with the old session, and the owner's line says so.
  var passedHelpersAtLastLook: [ProtectedOperation] = []
  /// What the run waits for now before its next step, as its banner names it (lane-mark7 item 3): the CLI's own before the handoff request, or before the launch. nil otherwise.
  var runWait: RotationRunWait?
  /// Display only. The request phase spans preparation, the actual handoff turn, and prelaunch.
  var handoffDisplay: RotationHandoffDisplay = .preparingRequest

  /// The journal command id of one step: the same step of the same run replays, never doubles.
  func commandID(_ step: String) -> UUID {
    Self.stableID("commandos|rotation|\(id.uuidString)|\(step)")
  }

  /// A UUID fixed by `seed`: the first 16 bytes of its SHA-256, stamped as a version-5 UUID.
  static func stableID(_ seed: String) -> UUID {
    let digest = SHA256.hash(data: Data(seed.utf8))
    var bytes = Array(digest.prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }
}

/// Ends a run early with the reason the pane shows.
struct RotationStop: Error {
  let reason: RotationRollback
}

extension RotationCoordinator {
  // MARK: The run

  func execute() async {
    do {
      let handoff = try await obtainHandoff()
      try await settleBeforeLaunch()
      let successor = try await spinUp(handoff)
      let conversation = try await awaitReady(successor)
      try await pauseAndCutOver(successor, conversation: conversation, status: handoff.status)
      await retire(successor, status: handoff.status)
    } catch let stop as RotationStop {
      await rollBack(stop.reason)
    } catch {
      await rollBack(.journal(Self.plainWords(error) ?? Self.unknownError))
    }
  }

  private func obtainHandoff() async throws -> CapturedHandoff {
    guard let current = run else { throw RotationStop(reason: .cancelled) }
    try checkInterruption()
    // A draft holds even a built handoff, which needs no prompt: nothing launches over it (CT-76).
    // `paused` asks again, as the last guard (review-f3a S1).
    if let unsent = try await lookForUnsentInput(in: current.predecessor) {
      throw RotationStop(reason: .stopped(by: unsent))
    }
    try checkInterruption()
    if let problem = Self.successorIdentityProblem(current.target) {
      throw RotationStop(reason: .invalidSuccessorIdentity(problem))
    }
    try await checkTypingOn(of: current.predecessor)
    if let refusal = await environment.launcher.launchRefusal(for: current.target, replacing: current.predecessor) {
      throw RotationStop(reason: .successorDidNotStart(refusal))
    }
    try await append([.rotationPhase(phase: RotationLineageNames.reasonPhase(current.plan.reason), successor: nil)], step: Self.firstStep)
    run?.isInLineage = true
    if current.plan.origin == .agentWritten {
      // lane-mark12 item 9: the handoff the last run took, when nothing happened in the session since its reply: no second handoff turn.
      if let kept = try await keptHandoffStillCurrent(for: current.predecessor) {
        run?.handoffNonce = kept.nonce
        run?.capturedHandoff = kept.handoff
        await environment.control.hold(current.predecessor)
        run?.isHeld = true
        try await settleDependents(of: current.predecessor)
        return try await save(kept.handoff)
      }
      if let captured = try await requestHandoff() {
        run?.capturedHandoff = captured
        // A goal starts the next turn 7 ms after the handoff turn ends (C0b2 R5): look before anything is
        // saved or launched, so a goal rollback costs the handoff turn only.
        try await settleTurn(of: current.predecessor, since: handoffMark())
        // The handoff turn's own end just listed the session's teammates and sub-agents again: one that
        // started in that turn stops the run before a launch is spent (review-install S1).
        try await settleDependents(of: current.predecessor)
        return try await save(captured)
      }
      // The request's own turn hit "Prompt is too long": the context is full, and a full context always asks
      // (Q115) — the banner offers Start Fresh Session, or /compact in the pane. No switch to a built handoff.
      throw RotationStop(reason: .contextFull)
    }
    let built = try await buildHandoff()
    // The same look as before the cutover, before anything is saved or launched (review-cl4 3e): a turn that
    // is already open costs no fresh session.
    try await settleTurn(of: current.predecessor, since: handoffMark())
    return try await save(built)
  }

  /// Types the handoff request and captures the final reply. nil: the request's own turn hit
  /// "Prompt is too long" (fold B).
  private func requestHandoff() async throws -> CapturedHandoff? {
    guard let predecessor = run?.predecessor else { throw RotationStop(reason: .cancelled) }
    try await enter(.requestingHandoff, events: [.rotationPhase(phase: RotationPhase.requestingHandoff.rawValue, successor: nil)])
    await environment.control.hold(predecessor)
    run?.isHeld = true
    // The one click on "Corc can't tell" (Chase, 2026-11-03: "Hold, one click sends"): only that doubt, for this request (CX8).
    // Or Corc let go of it, after 30 quiet minutes: the request's own turn must not bring that doubt back on it (Chase, 2026-11-05).
    if (episode.overriddenDependents?.unclearSubAgents ?? 0) > 0 || (run?.subAgentDoubtsLetGo ?? 0) > 0 { await environment.control.passSubAgentDoubt(predecessor) }
    // Never into Claude's Stop phase (lane-mark6 item 7, headed-mark H3): it would queue the request until the owner's Stop hooks end.
    let hasWaitedOutStopPhase = try await settleStopPhase(of: predecessor)
    run?.hasWaitedOutStopPhase = hasWaitedOutStopPhase
    let nonce = environment.makeNonce()
    run?.handoffNonce = nonce
    try checkInterruption()
    guard let lease = run?.lease else { throw RotationStop(reason: .cancelled) }
    let request = RotationTemplates.handoffRequest(nonce: nonce)
    var written = await environment.control.write(request, to: predecessor, lease: lease)
    if hasWaitedOutStopPhase { written = try await writtenOncePaneIsQuiet(written, request, to: predecessor, lease: lease) }
    if case .held = written {} else { run?.hasSpentAnything = true }
    switch written {
    case .recorded:
      heldRequestWrites = 0
      showHandoffDisplay(.writing)
    // The toggle can go off at the write itself, in its verdict or between the paste and the Enter: its own stop, not a held write that keeps the owner's request, nor a failure in the wrong words (CX8e).
    case .held(let reason):
      try checkInterruption()  // typing during the write is A9, not a held write
      try await checkTypingOn(of: predecessor)
      // Only a Codex look reads across a size change (CX8g). Claude's held write keeps its bound, however its pane just moved (CX8h).
      if let current = run, current.predecessorProvider == .codex {
        let acrossResize = await environment.control.isLookAcrossResize(predecessor)
        if run?.id == current.id { run?.isHeldAcrossResize = acrossResize }
      }
      throw RotationStop(reason: .heldAtWrite(reason))
    case .leftInTheBox:
      try checkInterruption()
      if await environment.control.isTypingOff(predecessor) { throw RotationStop(reason: .typingTurnedOffRequestInBox) }
      if run?.predecessorProvider == .codex { run?.isRequestInTheBox = true }
      throw RotationStop(reason: .inputNotConfirmed)
    case .uncertain:
      try checkInterruption()
      try await checkTypingOn(of: predecessor)
      throw RotationStop(reason: .inputNotConfirmed)
    }
    let turnEnds = environment.turnEnds
    let outcome = await waitFor(Self.handoffDeadline) { try await turnEnds.turnEnd(of: predecessor, .promptHolding(nonce)) }
    switch outcome {
    case .interrupted(let reason): throw RotationStop(reason: reason)
    case .deadline: throw RotationStop(reason: .noHandoff)
    case .failed, .value(.failed(.other)): throw RotationStop(reason: .turnFailed)
    case .value(.failed(.sessionEnded)): throw RotationStop(reason: .predecessorEnded)
    case .value(.failed(.usageLimit)): throw RotationStop(reason: .usageLimit)
    case .value(.failed(.contextFull)): return nil
    // The turn watch gives this answer for a successor's first turn only (A9 hears a prompt the request's
    // turn takes in). A reply that may answer another prompt is no handoff either way.
    case .value(.tookInAnotherPrompt): throw RotationStop(reason: .handoffNotReceived)
    // The agent went on after its handoff (review-rot4 MUST-1): that handoff is stale. Not a failed try — the
    // agent's own turn ran on, as a turn Claude starts by itself does: back to the safe point, and the second
    // such rollback in a row holds until Try Again. In its own words (Q121).
    case .value(.wentOnAfterItsReply): throw RotationStop(reason: .keptWorkingAfterHandoff)
    case .value(.finished(let reply)):
      guard let captured = HandoffCapture.extract(from: reply, nonce: nonce) else {
        throw RotationStop(reason: .handoffNotReceived)
      }
      showHandoffDisplay(.readyToLaunch)
      return captured
    }
  }

  /// The kept handoff (`keptHandoff`), taken once: when it is `predecessor`'s and its main chain did nothing since that handoff's reply. nil otherwise: the run asks for a new one.
  private func keptHandoffStillCurrent(for predecessor: AgentRef) async throws -> KeptHandoff? {
    guard let kept = keptHandoff else { return nil }
    keptHandoff = nil
    guard kept.predecessor == predecessor, case .settled = await environment.control.turnSettle(of: predecessor, since: .reply(nonce: kept.nonce)) else { return nil }
    try checkInterruption()
    return kept
  }

  /// The Corc-built handoff (fold B): nothing is typed into the predecessor.
  private func buildHandoff() async throws -> CapturedHandoff {
    guard let current = run else { throw RotationStop(reason: .cancelled) }
    if !current.isHeld {
      await environment.control.hold(current.predecessor)
      run?.isHeld = true
    }
    let collected: HandoffBuilderInput
    run?.handoffBuiltAt = environment.clock.now()
    do {
      collected = try await environment.collector.collect(for: current.predecessor)
    } catch {
      throw RotationStop(reason: .handoffNotBuilt(Self.plainWords(error) ?? ""))
    }
    let unconfirmed = await kickoffMessages(for: current)
    // A wait stands until the owner's key, and a built handoff asked the agent for nothing: nothing has answered it. So the handoff says `waiting`, the wait moves with it, and
    // no Continue goes, at a usage limit overnight as at a click (Chase's "Add a waiting status"). Only a handoff the agent wrote speaks for itself. Plan's wait has its own path.
    let isStillWaiting = ownerWait?.agent == current.predecessor && ownerWait?.isPlanMode == false
    let input = HandoffBuilderInput(
      entries: collected.entries, gitStatus: collected.gitStatus, diffStat: collected.diffStat,
      unconfirmed: unconfirmed, reason: collected.reason ?? Self.builtReason(current.plan.reason),
      messageTools: await successorHasMessageTools(), isWaitingForOwner: isStillWaiting)
    let text = CommandOSHandoffBuilder.build(input)
    return CapturedHandoff(text: text, status: HandoffCapture.status(of: text))
  }

  private func save(_ handoff: CapturedHandoff) async throws -> CapturedHandoff {
    guard let predecessor = run?.predecessor else { throw RotationStop(reason: .cancelled) }
    do {
      handoffFile = try await environment.archive.save(handoff.text, of: predecessor, kind: .handoff)
    } catch {
      throw RotationStop(reason: .handoffNotSaved(Self.plainWords(error) ?? ""))
    }
    try checkInterruption()
    return handoff
  }

  /// lane-mark6 item 7 (headed-mark H3 try 3): Claude runs its Stop hooks after a turn's reply, and Corc's own fires early among them, so the safe point comes while the owner's still run.
  /// Claude queues what is typed then ("Press up to edit queued messages"), and the run sat at "Writing a handoff…" for 6 minutes. So before it types the request, the run waits while
  /// anything the CLI started at the end of the agent's last turn still runs (`RotationSessionControl.stopPhaseProcesses`), a look every `helperLookPoll`, each one for its own 5 minutes
  /// within the run's 15 (`isCLIOwnWaitOver`, lane-mark9 item 4). The pane is not locked: the owner's key stops the run as always. One that still runs at its wait's end sends the run
  /// back to its banner, which names it as the CLI's, and nothing was typed. A look that can't read goes on only while no look found one, as in `settleHelpers`. With none, one look.
  /// While it waits, the banner says what for (lane-mark7 item 3): "Waiting for your CLI to finish node. Corc asks for a handoff after."
  ///
  /// Returns whether it waited for what then ended (lane-mark12 item 8): the CLI prints as its Stop phase ends, so the request waits for the pane's quiet then
  /// (`writtenOncePaneIsQuiet`).
  private func settleStopPhase(of predecessor: AgentRef) async throws -> Bool {
    let control = environment.control
    var lastFound: [ProtectedOperation] = []
    while true {
      let running: [ProtectedOperation]
      do {
        let found = try await boundedRead { await control.stopPhaseProcesses(of: predecessor) }
        running = found.filter { !episode.passes($0) }
        guard !running.isEmpty else {
          showRunWait(nil)
          return !lastFound.isEmpty
        }
        lastFound = running
      } catch let stop as RotationStop where stop.reason == .processesUnreadable {
        guard !lastFound.isEmpty else {
          showRunWait(nil)
          return false
        }
        running = lastFound
      }
      guard !isCLIOwnWaitOver(running, now: environment.clock.now()) else { throw RotationStop(reason: .cliHelpersStillRunning(running)) }
      showRunWait(RotationRunWait(step: .handoffRequest, processes: running))
      try await pause(Self.helperLookPoll)
    }
  }

  /// lane-mark12 item 8 (headed-mark3 N2, N5): the wait for the Stop phase ended because the hook ended, and Claude prints as it does. The injection guard's quiet rule held the
  /// request ("The session is still printing."), the run rolled back, and the retry typed it 1-2 s later: a rollback each slow Stop hook could spend toward the retry hold and the
  /// hourly cap. So a write the quiet rule alone held is tried again, every `stopPhaseQuietPoll`, until the pane is quiet, within `stopPhaseQuietLimit`, in the same run. Nothing is
  /// typed by a held write. Any other answer stands as it came.
  private func writtenOncePaneIsQuiet(
    _ first: RotationWriteOutcome, _ line: String, to predecessor: AgentRef, lease: AutomationLease
  ) async throws -> RotationWriteOutcome {
    var written = first
    let until = environment.clock.now().addingTimeInterval(Self.stopPhaseQuietLimit)
    while case .held(let reason) = written, reason == InjectionHold.recentOutput.text, environment.clock.now() < until {
      try await pause(Self.stopPhaseQuietPoll)
      try checkInterruption()
      written = await environment.control.write(line, to: predecessor, lease: lease)
    }
    return written
  }

  /// Shows what the run waits for now before its next step, or nil once it waits no more (lane-mark7 item 3). It publishes only a change: a run that never waits publishes as before.
  private func showRunWait(_ wait: RotationRunWait?) {
    guard run != nil, run?.runWait != wait else { return }
    run?.runWait = wait
    publish()
  }

  private func showHandoffDisplay(_ display: RotationHandoffDisplay) {
    guard run != nil, run?.handoffDisplay != display else { return }
    run?.handoffDisplay = display
    publish()
  }

  /// lane-mark6 item 1 (headed-mark H2): after the handoff turn, before anything is launched, the run waits for what the CLI started for itself (`settleHelpers`): the owner's Stop hooks
  /// run as that turn ends. So no fresh session starts, only to be ended again, while one of them runs. The pane takes input all the while: the owner's key ends the run, "You typed",
  /// and his draft stays. The pane says what the run waits for, with Cancel (lane-mark7 item 3): "Waiting for your CLI to finish node before the fresh session starts." When it
  /// waited, the looks before it come again: a turn or a teammate that started during the wait stops the run before a launch is spent. With none running it takes one look, and
  /// nothing else changes.
  private func settleBeforeLaunch() async throws {
    guard let predecessor = run?.predecessor else { throw RotationStop(reason: .cancelled) }
    try checkInterruption()
    guard try await settleHelpers(of: predecessor, shownAs: .launch) else { return }
    try checkInterruption()
    try await settleTurn(of: predecessor, since: handoffMark())
    try await settleDependents(of: predecessor)
    try checkInterruption()
  }

  private func spinUp(_ handoff: CapturedHandoff) async throws -> SuccessorHandle {
    guard let current = run, let lineage else { throw RotationStop(reason: .cancelled) }
    let launch = launchSettings(of: current, status: handoff.status)
    if let problem = Self.successorIdentityProblem(launch.target) {
      throw RotationStop(reason: .invalidSuccessorIdentity(problem))
    }
    // Before the generation goes in the journal: a try the toggle ended leaves no session in History, and none against the cap.
    try await checkTypingOn(of: current.predecessor)
    // At the mark, on a run that already named a process: the kickoff names what its own look still finds, also what started in the handoff turn, the one thing every fresh session reads. A run
    // that named none takes no extra look, so its looks are a plain rotation's (review-holds finding 2).
    // lane-mark15 item 3b (headed-mark6 R7b): so does a run whose episode passed the agent's work by Rotate Anyway: the fresh session is told what retire ends. lane-mark16 item 8
    // (review-mark6 R9 F9): only then; a pass of the CLI's own alone, which the kickoff never names, takes no look.
    var projectFolder: String?
    if (isMarkInForce && run?.stoppedProcesses.isEmpty == false) || hasPassedTheAgentsWork {
      // Read into a constant first: `run?.x = try await` holds `run` across the look, which reads it (an exclusivity crash).
      let names = try await kickoffNames(of: current.predecessor)
      run?.namesInKickoff = names
      // The words that name them keep the fresh session's check inside this project (headed-89 U8). Asked only then: every other kickoff asks nothing new.
      if !names.isEmpty { projectFolder = await environment.launcher.launchFolder(replacing: current.predecessor) }
    }
    launchNote = current.subAgentDoubtsLetGo > 0 ? [launch.note, CodexSubAgentDoubt.wentOn].compactMap { $0 }.joined(separator: " ") : launch.note
    run?.leavesPlanModeBehind = launch.leavesPlanModeBehind
    let generation = try lineage.nextGeneration()
    run?.hasSpentAnything = true
    let start = GenerationStart(
      generation: generation, reason: current.generationReason, account: launch.target.account,
      model: launch.target.model, conversation: nil)
    try await enter(.spinningUp, events: [
      .generationStarted(start), .rotationPhase(phase: RotationPhase.spinningUp.rawValue, successor: generation),
    ])
    run?.successorGeneration = generation
    let successorRef = AgentRef(agentID: agent, generation: generation)
    let readinessNonce = environment.makeNonce()
    run?.readinessNonce = readinessNonce
    let unconfirmed = await kickoffMessages(for: current)
    let kickoff = RotationTemplates.kickoff(
      handoff: handoff.text, readinessNonce: readinessNonce, unconfirmed: unconfirmed, handoffFile: handoffFile,
      messageTools: await successorHasMessageTools(), stoppedProcesses: run?.namesInKickoff ?? [], projectFolder: projectFolder)
    _ = try? await environment.archive.save(kickoff, of: successorRef, kind: .kickoff)
    let request = SuccessorLaunchRequest(
      successor: successorRef, predecessor: current.predecessor, target: launch.target, kickoff: kickoff,
      expectsMessageTools: await successorHasMessageTools(), permissionMode: launch.permissionMode,
      keepsName: current.plan.target == nil, effort: launch.effort, codexPermissions: launch.codexPermissions)
    let successor: SuccessorHandle
    // Activity that came during the awaits above (a goal turn, A9) stops the run before a launch is spent.
    try checkInterruption()
    try await checkTypingOn(of: current.predecessor)
    do {
      successor = try await environment.launcher.launch(request)
    } catch {
      // The launcher's own words when it has them; an enum's case name is no reason (corc4, F3).
      throw RotationStop(reason: .successorDidNotStart(Self.plainWords(error) ?? ""))
    }
    guard successor.agent == successorRef else {
      try await endStray(successor, as: generation)
      throw RotationStop(reason: .successorDidNotStart("it started as \(successor.agent), not \(successorRef)"))
    }
    run?.successor = successor
    if let process = successor.process, isHeldByAnotherGeneration(process, other: generation) {
      // Never recorded: launch recovery would end that process. The rollback ends the successor by its
      // own ref.
      throw RotationStop(reason: .successorDidNotStart("it reported another generation's process"))
    }
    let attach: [LineageChange] = [successor.process.map { .processAttached(generation, $0) }].compactMap { $0 }
    let bind: [LineageChange] = [successor.conversation.map { .conversationBound(generation, $0) }].compactMap { $0 }
    try await enter(.seeding, events: attach + bind + [.rotationPhase(phase: RotationPhase.seeding.rawValue, successor: generation)])
    try checkInterruption()
    return successor
  }

  /// A launch that reported another identity: the process it started belongs to `generation` whatever
  /// it says, so its identity goes in the journal (launch recovery can find it) and it ends by that
  /// identity — never by the reported ref, which may be the predecessor's.
  ///
  /// A process identity another generation already holds is no identity at all (it may be the live
  /// predecessor's): it is never recorded and never signalled. With no usable identity the hidden pane
  /// is discarded by its id instead (the launcher closes only a staged pane).
  private func endStray(_ stray: SuccessorHandle, as generation: Generation) async throws {
    guard let runID = run?.id else { return }
    let ended: Bool
    if let process = stray.process, !isHeldByAnotherGeneration(process, other: generation) {
      try? await append([.processAttached(generation, process)], step: "attachStray")
      ended = await environment.control.end(process: process)
    } else {
      ended = await environment.launcher.discard(stray.paneID)
    }
    if run?.id == runID { run?.strayEnded = ended }
  }

  /// Another generation of this agent already holds `process` (pid and start time).
  private func isHeldByAnotherGeneration(_ process: AgentProcessIdentity, other generation: Generation) -> Bool {
    lineage?.generations.contains { $0.generation != generation && $0.process == process } ?? false
  }

  /// The successor's first reply carries the readiness nonce, and it is bound to its conversation
  /// (A23). Returns that conversation. A first turn that took in another prompt confirms nothing, and no
  /// other reply is coming: it rolls back at once, not at the deadline (A9 never watches a successor).
  private func awaitReady(_ successor: SuccessorHandle) async throws -> ConversationID {
    guard let nonce = run?.readinessNonce else { throw RotationStop(reason: .cancelled) }
    let generation = successor.agent.generation
    try await enter(.awaitingReady, events: [.rotationPhase(phase: RotationPhase.awaitingReady.rawValue, successor: generation)])
    let turnEnds = environment.turnEnds
    let outcome = await waitFor(Self.readinessDeadline) { try await turnEnds.turnEnd(of: successor.agent, .first) }
    switch outcome {
    case .interrupted(let reason): throw RotationStop(reason: reason)
    case .value(.failed(.usageLimit)): throw RotationStop(reason: .usageLimit)
    case .value(.failed(.sessionEnded)): throw RotationStop(reason: .successorEnded)
    case .value(.tookInAnotherPrompt): throw RotationStop(reason: .successorTookInAnotherPrompt)
    case .deadline, .failed, .value(.failed), .value(.wentOnAfterItsReply):
      throw RotationStop(reason: .successorNotConfirmed)
    case .value(.finished(let reply)):
      guard HandoffCapture.confirmsReadiness(reply, nonce: nonce) else {
        throw RotationStop(reason: .successorNotConfirmed)
      }
    }
    if let known = successor.conversation { return known }
    guard let bound = await environment.launcher.boundConversation(of: successor) else {
      throw RotationStop(reason: .successorNotBound)
    }
    try await append([.conversationBound(generation, bound)], step: "bound")
    return bound
  }

  /// I7: the predecessor's input locks before the flip. I1: the cutover is one CAS on the lineage.
  /// I2: messages move only after it won. A draft still in the predecessor once it is locked rolls back
  /// (CT-76), whatever A9 saw: one typed after the answer to the agent's own dialog, say.
  private func pauseAndCutOver(_ successor: SuccessorHandle, conversation: ConversationID, status: HandoffStatus) async throws {
    guard let predecessor = run?.predecessor else { throw RotationStop(reason: .cancelled) }
    let generation = successor.agent.generation
    try await enter(.paused, events: [.rotationPhase(phase: RotationPhase.paused.rawValue, successor: generation)])
    await environment.control.lockInput(predecessor)
    run?.isInputLocked = true
    try checkInterruption()
    if let unsent = try await lookForUnsentInput(in: predecessor) { throw RotationStop(reason: .stopped(by: unsent)) }
    try checkInterruption()
    try await settleBackgroundProcesses(of: predecessor)
    try checkInterruption()
    // The last look, as close to the switch as it gets: a process born since the one above gets its own
    // wait (review-f3a S2). Still `paused`, so Cancel shows through every wait (review-f3a delta MF-2).
    try await settleBackgroundProcesses(of: predecessor)
    try checkInterruption()
    // What the CLI started for itself since the wait before the launch, like a Notification hook, still going: it ends before the switch if it can, within what is left of the
    // run's one wait for it, and Corc never ends one by its own choice: past that wait the run goes back (headed-89 U6, lane-mark4 item 1, lane-mark6 item 1). A run with none
    // takes one look. lane-mark15 L1c (headed-mark6 R2): with the input locked, the old pane says what the run waits for, with Cancel; live, a git a passed hook started during
    // spinningUp held the switch 2:31 behind the input lock's words alone.
    run?.isWaitingAtTheSwitch = true
    let hasWaitedAtTheSwitch = try await settleHelpers(of: predecessor, shownAs: .cutover)
    run?.isWaitingAtTheSwitch = false
    if hasWaitedAtTheSwitch {
      // Its wait took up to the run's one wait: the last look comes again, and the looks below follow it.
      try checkInterruption()
      try await settleBackgroundProcesses(of: predecessor)
    }
    try checkInterruption()
    // Its teammates, sub-agents and scheduled tasks, on a fresh drain: one that started since the run began —
    // in the handoff turn, say — was never passed, and retire would end it (review-install S1).
    try await settleDependents(of: predecessor)
    try checkInterruption()
    // And its own turn, before anything that can't be undone (C0b2 R5): whatever started it, an open turn
    // stops the run here — a built handoff asked the agent for nothing, and a turn can start after a written
    // handoff with no prompt for A9 to hear (review-install MUST-1, review-rot4). So does anything else its
    // main chain did since the handoff was taken: a turn that came and went left no turn open to see.
    try await settleTurn(of: predecessor, since: handoffMark())
    try checkInterruption()
    // At the mark, a process the run passed can start git after the last look, and retire would end that git with it. One more look, for git only, as late as a rollback can still come: Corc never
    // stops git (review-holds finding 5b).
    if try await settleGit(of: predecessor) {
      // Its wait took up to `gitWaitLimit`: the looks it follows come again. A teammate or sub-agent born during it, or a turn, stops the run as it did above (review-holds round 2).
      try checkInterruption()
      try await settleDependents(of: predecessor)
      try checkInterruption()
      try await settleTurn(of: predecessor, since: handoffMark())
    }
    try checkInterruption()
    // Messages move with the win (I2), so a fresh session that lost Plan mode holds them before it can win: retiring the predecessor takes seconds. Input that comes during this
    // await still rolls back, and the rollback ends the wait.
    // A handoff that says `waiting`, or whose status Corc couldn't read, moves here too, the one path: a key in the fresh pane, from the moment it can take one, ends it. It holds no message.
    if let wait = Self.ownerWait(on: successor.agent, leavesPlanModeBehind: run?.leavesPlanModeBehind == true, status: status) {
      run?.ownerWaitMovedFrom = ownerWait
      await setOwnerWait(wait)
    }
    // `cutover` writes no journal event: it only tells the arbiter and the pane the switch is under way.
    try await enter(.cutover, events: [])
    // The owner's toggle, as close to the switch as it gets: off now, the fresh session ends and nothing is lost but the handoff turn. Once the cutover won, Continue holds at its write.
    try await checkTypingOn(of: predecessor)
    // Input that came during any await here still rolls back (A9, review-f3a MF1).
    try checkInterruption()
    do {
      try await append([.cutoverWon(from: predecessor.generation, to: generation, conversation: conversation)], step: "cutover")
    } catch let stop as RotationStop where stop.reason.isJournalFailure {
      try await settleFailedCutover(stop, successor: generation)
    }
    // A win is what the journal says, never "the append did not throw" (a replay returns the journal's
    // own lineage).
    guard lineage?.activeGeneration == generation else { throw RotationStop(reason: .lostCutover) }
    run?.isCutoverWon = true
    // A new generation: fresh guards before any await, so a reading of the successor that comes while
    // it is adopted is kept (I16).
    guards = guards.recordingSuccess()
    await environment.messages.cutoverWon(agent: agent, from: predecessor.generation, to: generation)
  }

  /// The cutover write threw a journal error. It may have landed anyway: read the journal back. The
  /// successor is active → the cutover won. The predecessor still is → an ordinary rollback. The
  /// journal can't be read → nothing is ended either way, and launch recovery decides.
  private func settleFailedCutover(_ stop: RotationStop, successor generation: Generation) async throws {
    switch await environment.store.load(expectingHistory: true) {
    case .loaded(let loaded) where loaded.activeGeneration == generation:
      lineage = loaded
    case .loaded(let loaded):
      lineage = loaded
      throw stop
    case .empty, .unusable:
      run?.isOutcomeUnknown = true
      throw stop
    }
  }

  /// review-f3 B3, review-f3a S2: a process the predecessor started after the safe point — in its
  /// handoff turn, say — was never named, and retire would stop it. Look again: a process Rotate Anyway
  /// did not pass, seen in two looks `heldAfter` apart, sends the rotation back to the safe point, whose
  /// banner names it. While a look shows any, wait and look again, up to `processLookRounds` waits. A pid
  /// never seen in two looks holds nothing (N3's rule): a status-line run, or the children a watcher Rotate
  /// Anyway passed keeps starting. Naming those would send every run back for good (review-f3a delta MF-1).
  ///
  /// At the 90 % mark one that started after the handoff request is never stopped: the run waits for it instead (`holdOrWait`), and only a wait that runs out sends it back. What ran when the run
  /// began, and what that starts, passes (`unnamed`).
  private func settleBackgroundProcesses(of predecessor: AgentRef) async throws {
    var seen = unnamed(try await lookNoting(predecessor))
    var waits = 0
    while !seen.isEmpty, waits < Self.processLookRounds {
      try await pause(ProtectedOperation.heldAfter)
      let pids = Set(seen.compactMap(\.pid))
      let now = unnamed(try await lookNoting(predecessor))
      let held = now.filter { $0.pid.map(pids.contains) ?? false }
      if held.isEmpty { waits += 1 } else { try holdOrWait(held) }
      seen = now
    }
  }

  /// What the CLI started for itself that still runs (`RotationSessionControl.helpersInFlight`), whenever it was born: what it started outside the agent's turns, like the owner's
  /// Claude Stop hook at the handoff turn's end (headed-89 U6, lane-mark6 item 1). It is never the session's work, so no look names it as such, holds on it or passes it to be stopped.
  /// Retire would still end it with the old session, so the run waits for it to end: while one runs, it looks again every `helperLookPoll`. Returns whether it waited.
  ///
  /// lane-mark4 item 1: Corc ends none by its own choice. The run waits before the fresh session starts (`settleBeforeLaunch`) and again right before the switch, each one of them for
  /// `helperWaitLimit` (5 minutes) from the first look of the run that found it, by pid and start time, and all of them within `cliOwnRunWaitLimit` (15 minutes) from the first look
  /// that found one (lane-mark9 item 4: the owner's Stop hook runs at every turn's end, so a hook of 2 minutes had rolled back a run that shared one 5-minute budget across its
  /// handoff turn). This is apart from the run's one wait for late processes. A slow hook almost always ends inside it. One that still runs then sends the run back to its banner,
  /// which names it as the CLI's (`cliHelpersStillRunning`), and the rotation goes once it has ended. Rotate Anyway, the owner's own
  /// click, passes one: retire may end it then. Cancel works through the whole wait.
  ///
  /// Git (lane-mark3 item 8, lane-mark14 L1): Corc never stops git, and no click passes it. A `git` in the CLI's own trees is waited for as the tree it runs in is, by the same
  /// limits; one that outlives them sends the run back to the same banner, which names git with the rest ("Your CLI is still running Python, git."), and nothing ends. Before,
  /// it went back as the agent's work that started during the handoff: "Rotate Anyway stops it." did nothing, a floating ask offered to stop git, and the second such rollback
  /// held until Try Again, with a second handoff turn (headed-mark5 R5, R8b).
  ///
  /// A look that can't read in time (`lookAtHelpers`) goes on only while no look in this wait has found one (lane-mark4 item 6). Once one did, a look that can't read never lets it
  /// die (lane-mark6 item 2): the run keeps waiting on what the last look that could read found, each on its own wait, and goes back named with it at the end, ending nothing.
  ///
  /// `step`: the banner says what the wait is for while it waits (lane-mark7 item 3); nil keeps the banner the phase's own, as at the switch.
  private func settleHelpers(of predecessor: AgentRef, shownAs step: RotationRunWait.Step? = nil) async throws -> Bool {
    var hasWaited = false
    var lastFound: [ProtectedOperation] = []
    while true {
      let found: [ProtectedOperation]
      if let looked = try await lookAtHelpers(of: predecessor) {
        found = looked.filter { !episode.passes($0) }
        run?.passedHelpersAtLastLook = looked.filter(episode.passes)
        guard !found.isEmpty else {
          if step != nil { showRunWait(nil) }
          return hasWaited
        }
        lastFound = found
      } else {
        guard !lastFound.isEmpty else {
          if step != nil { showRunWait(nil) }
          return hasWaited
        }
        found = lastFound
      }
      // A hook, what the CLI started between turns (lane-mark9 item 2), and a `git` in their trees alike (lane-mark14 L1, headed-mark5 R5/R8b): waited for, then the run goes
      // back named, ending nothing. Such a `git` keeps its tree's class: it is never the agent's work that started during the handoff, which held until Try Again. Only Rotate
      // Anyway ends one, and never a `git`.
      if isCLIOwnWaitOver(found, now: environment.clock.now()) { throw RotationStop(reason: .cliHelpersStillRunning(found)) }
      if let step { showRunWait(RotationRunWait(step: step, processes: found)) }
      try await pause(Self.helperLookPoll)
      hasWaited = true
    }
  }

  /// `held` runs at two looks. A mark run in force waits for it while it runs, up to `lateWaitLimit` for the whole run, and never stops it: Corc stops only what it was told to, and a process
  /// that started after the handoff request is not that (headed-89 U6). Throws when it holds instead: the wait ran out, the mark no longer applies, or it is git. The run goes back to its
  /// banner, which names it, and the next run at the mark finds it from its start. The CLI's own hook never comes here: it is no background process (`settleHelpers`).
  private func holdOrWait(_ held: [ProtectedOperation]) throws {
    guard isMarkInForce, held.allSatisfy(\.isStoppedAtTheMark), environment.clock.now() < lateWaitDeadline() else {
      throw RotationStop(reason: .backgroundProcessesStarted(held))
    }
  }

  /// lane-mark9 item 4: notes `cliOwn`, the CLI's own processes a look found (a `git` in their trees among them, lane-mark14 L1), at `now`, and says whether the run's wait for them is over: one of them has been waited for
  /// `helperWaitLimit` since this run first found it, by pid and start time, or the run's waits for them reached `cliOwnRunWaitLimit` since its first look found one. Each hook of a
  /// chain gets its own 5 minutes; no chain holds a run past 15. A look that found none says nothing and keeps nothing.
  private func isCLIOwnWaitOver(_ cliOwn: [ProtectedOperation], now: Date) -> Bool {
    guard !cliOwn.isEmpty, run != nil else { return false }
    let started = run?.cliOwnWaitStarted ?? now
    let known = run?.cliOwnSince ?? [:]
    var since: [ProtectedOperation.Identity: Date] = [:]
    for operation in cliOwn { since[operation.identity] = known[operation.identity] ?? now }
    run?.cliOwnWaitStarted = started
    run?.cliOwnSince = since
    let longest = since.values.map { now.timeIntervalSince($0) }.max() ?? 0
    return longest >= Self.helperWaitLimit || now.timeIntervalSince(started) >= Self.cliOwnRunWaitLimit
  }

  /// The end of this run's one wait, fixed at the first look that waits: for what started late at the mark.
  private func lateWaitDeadline() -> Date {
    if let until = run?.lateWaitUntil { return until }
    let until = environment.clock.now().addingTimeInterval(Self.lateWaitLimit)
    run?.lateWaitUntil = until
    return until
  }

  /// This run still stops what holds it, as the mark does: a mark run, while the latest settings still run rotation on Automatic and the session isn't on Don't Rotate This Session (review-holds
  /// finding 3). Read at each look, so Off, Ask first or the opt-out set mid-run ends the pass at the next one: what the looks find holds again, and the run goes back to its banner, as below the mark.
  var isMarkInForce: Bool {
    guard run?.markPercent != nil, let latest = lastObservation else { return false }
    return latest.settings.mode == .automatic && !latest.isOptedOut
  }

  /// Rotate Anyway passed a process this episode that is not the CLI's own (lane-mark16 item 8): one the CLI's own hold named (`heldHelpers`) or the newest look lists as the
  /// CLI's (`cliHelpers`) is no work of the agent's. One that is neither any more (it ended) counts: the look then finds nothing, as before.
  private var hasPassedTheAgentsWork: Bool {
    let cliOwn = Set((episode.heldHelpers + (lastObservation?.cliHelpers ?? [])).map(\.identity))
    return !episode.overriddenProcesses.subtracting(cliOwn).isEmpty
  }

  /// What the kickoff names at the mark: what the run passed that its own look still finds (review-holds finding 2, probe P1: no word of one that ended by then). A look that can't read costs no
  /// rollback here, after a spent handoff turn: the kickoff names what the run has, and its words hold either way (`RotationTemplates.kickoff`). Any other stop still stops the run: git, Cancel, the
  /// settings.
  private func kickoffNames(of predecessor: AgentRef) async throws -> [String] {
    do {
      try await settleBackgroundProcesses(of: predecessor)
    } catch let stop as RotationStop where stop.reason == .processesUnreadable {
      return RotationTemplates.processNames(run?.stoppedProcesses ?? [])
    }
    let found = run?.foundAtLastLook ?? []
    return RotationTemplates.processNames(marked(run?.stoppedProcesses ?? [], passedWorkIn: found).filter(found.contains))
  }

  /// What the run passed at the mark (`marked`), then the agent's work Rotate Anyway passed that `found` lists (lane-mark15 item 3b, headed-mark6 R7b: the fresh session's own
  /// handoff said the agent's `sleep` "is still running", and nothing told it otherwise). `found` comes from the looks at the agent's work, so no process of the CLI's own is here.
  private func marked(_ marked: [ProtectedOperation], passedWorkIn found: [ProtectedOperation]) -> [ProtectedOperation] {
    marked + found.filter { episode.passes($0) && !marked.contains($0) }
  }

  /// The last look before the switch on a mark run that passed a process (review-holds finding 5b). Git that runs gets up to `gitWaitLimit` to end, looked at every `gitLookPoll`: git in
  /// the agent's work and in what the CLI started for itself (`lookForGit`). Git that still runs then sends the run back to its banner, which names it. Past the switch nothing rolls back,
  /// so this is the latest such look there can be. A look that can't read rolls back as every look at the cutover does: nothing is stopped unread. A run that passed nothing takes no
  /// extra look.
  ///
  /// What started after the handoff request and only this look finds is waited for too, never stopped, within the run's one wait (`holdOrWait`, headed-89 U6). It holds only once two looks
  /// `heldAfter` apart saw it, as at every other look (N3, lane-mark4 item 5): a short child caught once costs no rollback after the launch. It ends, or the run goes back to its banner. One
  /// born after this look ends with the old session's tree at retire, as it always did.
  ///
  /// Returns whether it waited: the looks before it then come again (review-holds round 2). Each look after a wait reads the settings, as every look of a mark run does: once the mark no longer
  /// applies, a passed process that still runs holds again, and the run goes back to its banner. With no wait, nothing else changes.
  private func settleGit(of predecessor: AgentRef) async throws -> Bool {
    guard run?.markPercent != nil, run?.stoppedProcesses.isEmpty == false else { return false }
    let deadline = environment.clock.now().addingTimeInterval(Self.gitWaitLimit)
    var hasWaited = false
    // A late process holds only once two looks `heldAfter` apart saw it, as at every other look (N3, lane-mark4 item 5): when each was first seen, kept while each look still sees it.
    var lateSince: [Int32: Date] = [:]
    var quietWaits = 0
    while true {
      // Noted: it is the last look, so the owner's line claims nothing that ended during the wait (review-holds round 3, R3-f). Only retire reads it after here: words, never what stops.
      let (work, ownGit) = try await lookForGit(predecessor)
      let found = work + ownGit.filter { !work.contains($0) }
      if hasWaited { try holdUnlessMarkInForce(work) }
      let now = environment.clock.now()
      let git = found.filter(\.isGit)
      let late = unnamed(found).filter { !$0.isGit }
      guard !git.isEmpty || !late.isEmpty else { return hasWaited }
      if !git.isEmpty, now >= deadline {
        // The agent's `git` goes back as its work does. One in the CLI's own trees keeps their class (lane-mark14 L1): back to the hold that waits for the CLI's own.
        let workGit = work.filter(\.isGit)
        throw RotationStop(reason: workGit.isEmpty ? .cliHelpersStillRunning(ownGit) : .backgroundProcessesStarted(workGit))
      }
      lateSince = Dictionary(late.compactMap { found in found.pid.map { ($0, lateSince[$0] ?? now) } }, uniquingKeysWith: { first, _ in first })
      let held = late.filter { found in
        guard let since = found.pid.flatMap({ lateSince[$0] }) else { return true }
        return now.timeIntervalSince(since) >= ProtectedOperation.heldAfter
      }
      if !held.isEmpty {
        try holdOrWait(held)
      } else if git.isEmpty {
        // Only what no two looks saw yet: as many waits as a settle takes, then it holds nothing.
        guard quietWaits < Self.processLookRounds else { return hasWaited }
        quietWaits += 1
      }
      try await pause(Self.gitLookPoll)
      hasWaited = true
    }
  }

  /// One look of `settleGit`: the agent's work (`lookNoting`), with every `git` in what the CLI started for itself (lane-mark6 item 4, review-mark F8): a hook's git born after the
  /// last look of the wait for the CLI's own would die at retire. Git holds on one sighting, as git always does. A look of either kind that can't read rolls back, as every look at the
  /// cutover does: nothing is stopped unread.
  private func lookForGit(_ predecessor: AgentRef) async throws -> (work: [ProtectedOperation], ownGit: [ProtectedOperation]) {
    let found = try await lookNoting(predecessor)
    let control = environment.control
    let ownGit = try await boundedRead { await control.helpersInFlight(of: predecessor) }.filter(\.isGit)
    return (found, ownGit)
  }

  /// A look during the wait for git, after Off, Ask first or the opt-out (`isMarkInForce`): what the run passed that still runs holds again, with any git of the agent's work, and the run goes
  /// back to its banner, as at the other looks (review-holds finding 3). A `git` in the CLI's own trees is the CLI's (lane-mark14 L1): the next run's wait for the CLI's own holds on it.
  private func holdUnlessMarkInForce(_ found: [ProtectedOperation]) throws {
    guard !isMarkInForce else { return }
    let passed = run?.stoppedProcesses ?? []
    guard found.contains(where: { passed.contains($0) }) else { return }
    throw RotationStop(reason: .backgroundProcessesStarted(found.filter { passed.contains($0) || $0.isGit }))
  }

  private func lookNoting(_ predecessor: AgentRef) async throws -> [ProtectedOperation] {
    let found = try await look(at: predecessor)
    run?.foundAtLastLook = found
    return found
  }

  /// "90" for a fraction of 0.9.
  static func percent(_ fraction: Double) -> Int {
    Int((fraction * 100).rounded())
  }

  /// When this run's handoff was taken: the turn end that answered the request, for a written one; the time
  /// Corc began to build it, for a built one (also one a full handoff turn switched to).
  private func handoffMark() -> HandoffMark {
    if run?.plan.origin == .agentWritten, let nonce = run?.handoffNonce { return .reply(nonce: nonce) }
    return .built(at: run?.handoffBuiltAt ?? run?.startedAt ?? environment.clock.now())
  }

  /// review-install S1: the last look at what would end with the predecessor's process. More teammates,
  /// sub-agents or scheduled tasks than Rotate Anyway passed this episode — any at all, when it passed none —
  /// send the run back to the banner that names them.
  private func settleDependents(of predecessor: AgentRef) async throws {
    let found = await environment.control.dependents(of: predecessor)
    let now = found.unclearSubAgents <= (run?.subAgentDoubtsLetGo ?? 0) ? found.withoutUnclear : found
    guard let held = episode.holding(now) else { return }
    throw RotationStop(reason: .dependentsStarted(held))
  }

  /// C0b2 R5: a Codex goal starts the predecessor's next turn on its own, 7 ms after a turn end — its
  /// handoff turn's included — and that turn's work is in no handoff. A look on a fresh drain: a turn end
  /// still settling is waited out on the rotation's clock (still `paused`, so Cancel works), then looked
  /// at again; a turn that runs rolls back to the safe point (`turnStartedOnItsOwn`). Up to
  /// `turnLookRounds` waits, each followed by a look; a turn end still settling at the last look rolls
  /// back the same way. A Claude turn Claude started for a finished background task (V1h V2), running at
  /// a look, rolls back the same way with its own reason (`backgroundTaskTurn`). Any other turn open in a
  /// Claude predecessor rolls back too, for every plan (`turnStillRunning`): a process whose turn runs is
  /// never retired, whatever said its context is full and whatever started that turn (review-install MUST-1,
  /// review-rot4). Chase's own prompt stops the run through A9 first, in its own words.
  ///
  /// `handoff`: when the run's handoff was taken. Anything a Claude predecessor's own main chain did after it
  /// — a turn that started with no prompt and ended again before the look, a `Stop` that still waits — makes
  /// that handoff stale, and its teammates die at the rotation: the run rolls back as an own turn in its own words
  /// (`keptWorkingAfterHandoff`, Q121: not a failure; the second in a row holds until Try Again, since each try
  /// costs a handoff turn).
  private func settleTurn(of predecessor: AgentRef, since handoff: HandoffMark) async throws {
    var waits = 0
    while true {
      switch await environment.control.turnSettle(of: predecessor, since: handoff) {
      case .settled:
        return
      case .activitySinceHandoff:
        throw RotationStop(reason: .keptWorkingAfterHandoff)
      case .turnRunning:
        // A Codex turn that runs here is a goal's; a Claude one is the session's own.
        throw RotationStop(reason: run?.predecessorProvider == .claude ? .turnStillRunning : .turnStartedOnItsOwn)
      case .backgroundTaskTurnRunning:
        throw RotationStop(reason: .backgroundTaskTurn)
      case .settling(let remaining):
        try checkInterruption()
        guard waits < Self.turnLookRounds else {
          throw RotationStop(reason: run?.predecessorProvider == .claude ? .turnStillRunning : .turnStartedOnItsOwn)
        }
        waits += 1
        try await pause(remaining)
      }
    }
  }

  /// One look at the predecessor's background processes, within `processReadDeadline`: a read that
  /// doesn't answer in time would hold the input lock for good, so it rolls back instead and nothing is
  /// stopped unread (review-f3a L6). The read itself finishes on its own.
  private func look(at predecessor: AgentRef) async throws -> [ProtectedOperation] {
    let control = environment.control
    return try await boundedRead { await control.backgroundProcesses(of: predecessor) }
  }

  /// One look at what the CLI started for itself that runs (`RotationSessionControl.helpersInFlight`), whenever it was born (lane-mark6 item 1), bounded as `look(at:)` is. nil when it
  /// can't read in time (review-holds round 4, R4a). Never a rollback on its own: this look is new on the plain path, and `settleHelpers` says what nil means. Cancel and the owner's
  /// input still stop the run.
  private func lookAtHelpers(of predecessor: AgentRef) async throws -> [ProtectedOperation]? {
    let control = environment.control
    do {
      return try await boundedRead { await control.helpersInFlight(of: predecessor) }
    } catch let stop as RotationStop where stop.reason == .processesUnreadable {
      return nil
    }
  }

  /// `read`, within `processReadDeadline`; one that doesn't answer in time rolls back, `processesUnreadable`.
  private func boundedRead(_ read: @escaping @Sendable () async -> [ProtectedOperation]) async throws -> [ProtectedOperation] {
    guard let interruption = run?.interruption else { throw RotationStop(reason: .cancelled) }
    let found = OneShot<[ProtectedOperation]>()
    Task { found.resolve(await read()) }
    let clock = environment.clock
    let deadline = clock.now().addingTimeInterval(Self.processReadDeadline)
    switch await race(deadline: deadline, clock: clock, interruption: interruption, { await found.wait() }) {
    case .value(let processes?): return processes
    case .interrupted(let reason): throw RotationStop(reason: reason)
    case .value(nil), .deadline, .failed: throw RotationStop(reason: .processesUnreadable)
    }
  }

  /// The processes Rotate Anyway did not pass this episode (by the pids its banner named), and this run at the mark did not. The mark's list passes an entry only while the mark is in force, its
  /// whole entry, name and pid, still matches, and the mark may stop it: a pid it passed that became `git` holds (review-holds finding 5, probe P2).
  private func unnamed(_ processes: [ProtectedOperation]) -> [ProtectedOperation] {
    let passed = passedAtTheMark(processes)
    return processes.filter { operation in
      guard operation.kind == .process else { return false }
      if episode.passes(operation) { return false }
      if let pid = operation.pid, passed.contains(pid) { return false }
      return true
    }
  }

  /// The pids a mark run in force passes in `processes`: each entry of its list that still matches, and what runs under one, through what this look finds. A build the run began with starts
  /// its compiler later, and that is the build's own work: it stops with it, and it isn't named. Waiting for it would send every run at the mark back while a build runs. Only what the mark may
  /// stop passes: git under a build still holds.
  private func passedAtTheMark(_ processes: [ProtectedOperation]) -> Set<Int32> {
    guard isMarkInForce else { return [] }
    let marked = run?.stoppedProcesses ?? []
    let jobs = Set(processes.filter { marked.contains($0) && $0.isStoppedAtTheMark }.compactMap(\.pid))
    guard !jobs.isEmpty else { return [] }
    let parents = Dictionary(processes.compactMap { found in found.pid.map { ($0, found.parent) } }, uniquingKeysWith: { first, _ in first })
    return Set(processes.filter(\.isStoppedAtTheMark).compactMap(\.pid).filter { pid in
      var current: Int32? = pid
      for _ in 0...processes.count {
        guard let step = current else { return false }
        if jobs.contains(step) { return true }
        current = parents[step] ?? nil
      }
      return false
    })
  }

  /// What `agent` holds unsent, read by a look that can see its box (CX8d). Corc's own banner changes the pane's height right before each look. The terminal has the new height at once, and the
  /// CLI redraws a moment later, so a look in between can't read the box: that says nothing yet. It looks again until the redraw, bounded (`lookRedrawWait`). "Can't read" never reads "empty": a
  /// real draft, one typed during the wait, or a box still unread when the wait runs out, stops the run. An ordinary rotation has nothing unsent, and never waits.
  private func lookForUnsentInput(in agent: AgentRef) async throws -> UnsentInput? {
    let control = environment.control
    let deadline = environment.clock.now().addingTimeInterval(Self.lookRedrawWait)
    var wasAcross = false
    while true {
      guard let unsent = await control.unsentInput(agent) else { return nil }
      let isAcross = await control.isLookAcrossResize(agent)
      // A "no" right after a "yes": that read may have come inside the window, so one more read stands on a terminal that held still.
      guard wasAcross || isAcross, environment.clock.now() < deadline else { return unsent }
      wasAcross = isAcross
      try await pause(Self.lookRedrawPoll)
    }
  }

  /// Waits `seconds` on the rotation's clock; an interruption ends the wait, and the run, at once.
  private func pause(_ seconds: TimeInterval) async throws {
    guard let interruption = run?.interruption else { throw RotationStop(reason: .cancelled) }
    let clock = environment.clock
    let until = clock.now().addingTimeInterval(seconds)
    if case .interrupted(let reason) = await race(deadline: until, clock: clock, interruption: interruption, {
      try await clock.sleep(until: until)
    }) {
      throw RotationStop(reason: reason)
    }
  }

  /// Past a won cutover nothing rolls back: the successor takes the cell, the predecessor ends by
  /// signal (A8). A predecessor that does not end stays in the journal for launch recovery (I8).
  private func retire(_ successor: SuccessorHandle, status: HandoffStatus) async {
    guard let current = run else { return }
    try? await enter(.retiring, events: [])
    switch await environment.launcher.adopt(successor, replacing: current.predecessor) {
    case .refused(let reason):
      await keepPredecessor(after: reason)
      return
    case .adopted(let warning):
      adoptWarning = warning
    }
    let outcome = await environment.control.retire(current.predecessor)
    // No `.retired` while a `git` subtree it left runs: launch recovery finds the old CLI gone and signals nothing (lane-mark13 item 1).
    if outcome.isEnded {
      try? await append([.retired(current.predecessor.generation)], step: "retired")
    }
    // What retire ended, not what the whole tree did (lane-mark14 item 5, review-mark5 F6): a `git` it left running drops only its own target from the note. An end that failed
    // otherwise claims nothing, as before. lane-mark15 item 3 (review-mark5 R8 F3): a process is named only when retire signalled it while it still ran; one that ended by
    // itself after the last look (a passed hook, during the launch) is not.
    let retired = outcome.isEndedButForGit ? stoppedByRetire(current).filter { process in
      guard let pid = process.pid else { return true }
      return !outcome.leftForGit.contains(pid) && (outcome.signalled?.contains(pid) ?? true)
    } : []
    // lane-mark16 (headed-mark7 R4): a hook Corc ended for the owner's click, at the click or once its `git` ended, is named the same way: the hold said Rotate Anyway "ends
    // Python with this session". Only one the end reached while it still ran (`hooksEndedForTheClick`). With item 5's counts: "Corc stopped Python (2)."
    let stopped = retired + hooksEndedForTheClick.filter { hook in !retired.contains { $0.identity == hook.identity } }
    if !stopped.isEmpty {
      stoppedNote = RotationTemplates.stoppedLine(
        percent: current.markPercent, names: RotationTemplates.processNames(stopped, limit: RotationTemplates.bannerNameLimit, isCounting: true))
    }
    // lane-mark15 item 1: the old CLI is held for a `git`, and ends once it does. One short sentence says so.
    if outcome.isOldSessionHeld {
      stoppedNote = [stoppedNote ?? RotationTemplates.heldLead(percent: current.markPercent), RotationTemplates.oldSessionWaitsForGit].joined(separator: " ")
    }
    record(.rotated)
    episode = .none
    keptHandoff = nil
    // The old session is gone: what the owner told Corc to end there went with it (lane-mark13 item 6).
    dropTheOwnersWord()
    lastObservation = nil
    waiting = nil
    heldRequestWrites = 0
    // The session that waited for the owner is gone, and this handoff, one the agent wrote, said it isn't waiting: each written handoff decides. A built one carried the wait (`buildHandoff`).
    // Plan's wait has moved on by now: nothing in a handoff can say Plan mode.
    if ownerWait?.agent == current.predecessor { await setOwnerWait(nil) }
    // A session the owner kept in Plan mode must not start editing because it rotated (Q119): nothing starts the work, and the pane says why.
    // A Cancel that landed during the switch came too late to stop it, and still says stop: no work starts here on its own.
    if status == .working, !current.leavesPlanModeBehind, run?.isCancelled != true { holdContinue(for: successor.agent) } else { dropContinue() }
    run = nil
    isRotatedShown = true
    // Published before the lease goes (review-kickoff LOW-1): an observation that lands while it does may hold a new
    // rotation (`waiting`), and this one's Done must still reach the App — its banner, its notice, F5's `.moved`.
    publish()
    await beforeLeaseRelease?()
    await environment.arbiter.release(current.lease)
    await writeContinue()
  }

  /// What retire stops: what the run passed at the mark, the agent's work Rotate Anyway passed (lane-mark15 item 3b), then what of the CLI's own Rotate Anyway passed (lane-mark14,
  /// headed-mark5 R3: a passed hook that retire ended got no line), each only while the last look still found it. One gone by then ended by itself. The kickoff never names the
  /// CLI's own: it names only the agent's work.
  private func stoppedByRetire(_ run: RotationRun) -> [ProtectedOperation] {
    let marked = marked(run.stoppedProcesses, passedWorkIn: run.foundAtLastLook).filter(run.foundAtLastLook.contains)
    let passed = run.passedHelpersAtLastLook.filter { episode.passes($0) && !marked.contains($0) }
    return marked + passed.reduce(into: [ProtectedOperation]()) { kept, next in if !kept.contains(next) { kept.append(next) } }
  }

  /// The cutover won but the successor could not take the cell: the predecessor is never ended, and it
  /// keeps its input lock and hold, so nothing is typed into either session. Automation turns off for
  /// the agent and says why; a restart lets launch recovery finish the handoff from the journal (I8).
  private func keepPredecessor(after reason: String) async {
    guard let current = run else { return }
    automationOff = Self.notAdoptedReason(reason)
    run = nil
    await environment.arbiter.release(current.lease)
    publish()
  }

  /// Before a won cutover: the successor ends by signal, the hold and the input lock lift, and the
  /// lineage records the rollback. The predecessor keeps its cell, conversation and messages (I5).
  private func rollBack(_ stopReason: RotationRollback) async {
    guard let current = run else { return }
    // Input that came during the step that failed is the real reason (A9).
    let held = current.isHeldAcrossResize || current.hasWaitedOutStopPhase ? stopReason : Self.boundedHold(stopReason, after: heldRequestWrites)
    let stopped = current.interruption.reason ?? held
    record(.rolledBack)
    launchNote = nil
    var successorEnded = current.strayEnded ?? true
    if let successor = current.successor, !current.isOutcomeUnknown {
      successorEnded = await environment.control.end(successor.agent)
    }
    if current.isOutcomeUnknown {
      // The cutover may have landed: the predecessor keeps its input lock and hold until a restart
      // lets launch recovery decide, so nothing typed into it is lost.
      automationOff = Self.lostTrackReason
    } else {
      // A wait this run moved goes back first, while the rotation hold still stands, so the session that stays takes no message in between (R2).
      if let successor = current.successor, ownerWait?.agent == successor.agent { await setOwnerWait(run?.ownerWaitMovedFrom) }
      if let ownerWait { launchNote = ownerWait.note }
      if current.isInputLocked { await environment.control.unlockInput(current.predecessor) }
      if current.isHeld { await environment.control.release(current.predecessor) }
    }
    // The run has stopped. A "You typed" from a turn that only looked typed waits for what that turn was before
    // anything is written that the pane or the guards show (review-cl3b SHOULD-2).
    let reason = stopped == .youTyped ? await ownTurnVerdict(of: current) : stopped
    // A journal that refused a write stays refused (`changedOutside` is sticky): no second append.
    if current.isInLineage, !reason.isJournalFailure {
      let retire: [LineageChange] = successorEnded ? current.successorGeneration.map { [.retired($0)] } ?? [] : []
      let rolledBack = LineageChange.rolledBack(
        from: current.predecessor.generation, successor: current.successorGeneration, reason: reason.lineageText)
      do {
        try await append([rolledBack] + retire, step: "rolledBack")
      } catch let stop as RotationStop where stop.reason.isJournalFailure {
        if case .journal(let detail) = stop.reason { automationOff = detail }
      } catch {
        await reloadAfterRefusal(error)
      }
    }
    if case .journal(let detail) = reason, !current.isOutcomeUnknown { automationOff = detail }
    // Read after the awaits above: Chase's Cancel or the toggle during them came too late to be the reason, but each wins over
    // a try that would come back by itself: to the safe point, or to wait at Corc's own text in the box (review-echo F1, L1). Nothing comes back, and the try counts toward nothing.
    let isDroppedBack = (run?.isCancelled == true || run?.hasTypingGoneOff == true) && (reason.goesBackToTheSafePoint || current.isRequestInTheBox)
    // lane-mark12 item 8: a write held right after the Stop phase ended, past the wait for the pane's quiet, says only that the CLI was still at its hooks' end. It counts toward no
    // retry hold and no hourly cap: a slow Stop hook plus one other hiccup must not stall the night.
    var isHeldAtTheStopPhasesEnd = false
    if current.hasWaitedOutStopPhase, case .heldAtWrite = reason { isHeldAtTheStopPhasesEnd = true }
    // lane-mark14 L1 (headed-mark5 R8b): a run that went back for git alone in the CLI's own trees holds as git always does, and goes on by itself once it ends, with the handoff
    // already written: no try is spent, so none counts toward the hold for Try Again (live, the second such rollback paused the overnight run).
    var isForGitAlone = false
    var isForTheCLIsOwn = false
    if case .cliHelpersStillRunning(let helpers) = reason {
      isForTheCLIsOwn = true
      isForGitAlone = helpers.allSatisfy(\.isGit)
    }
    // lane-mark15 item 2 (review-mark5 R8 F2): the agent's own `git` during the handoff (`settleGit`'s look, a late look's hold) holds as git too, as L1's does: a late set of
    // git alone counts toward no retry hold, so it never becomes "Background processes keep starting… Click Try Again", it keeps the written handoff, and the run goes on by
    // itself once git ends. A set with other late work keeps the rule for that work.
    if case .backgroundProcessesStarted(let processes) = reason, !processes.isEmpty, processes.allSatisfy(\.isGit) { isForGitAlone = true }
    if !isDroppedBack, !isHeldAtTheStopPhasesEnd, !isForGitAlone { guards = guards.recordingRollback(reason) }
    if isHeldAtTheStopPhasesEnd { guards = guards.forgettingStart(at: current.automaticStartAt) }
    // lane-mark12 item 9: a run that went back for the CLI's own hook, or for git alone, after the agent wrote its handoff keeps it for the next run; any other rollback drops one.
    if isForTheCLIsOwn || isForGitAlone, !isDroppedBack, current.plan.origin == .agentWritten, let handoff = current.capturedHandoff, let nonce = current.handoffNonce {
      keptHandoff = KeptHandoff(predecessor: current.predecessor, nonce: nonce, handoff: handoff)
    } else {
      keptHandoff = nil
    }
    // lane-mark15 L1c: Cancel while the run waited at the switch, input locked, for what the CLI started for itself keeps the handoff the agent wrote, for the owner's next try.
    if case .cancelled = reason, current.isWaitingAtTheSwitch, current.plan.origin == .agentWritten, let handoff = current.capturedHandoff, let nonce = current.handoffNonce {
      keptHandoff = KeptHandoff(predecessor: current.predecessor, nonce: nonce, handoff: handoff, isFromCancel: true)
    }
    // lane-mark13 item 6: the hooks the owner told Corc to end stay told while a run goes back for the CLI's own hook, or for git alone; any other rollback drops them.
    if isForTheCLIsOwn || isForGitAlone, !isDroppedBack {} else { dropTheOwnersWord() }
    // A Codex try that typed nothing and launched nothing is no start: a look across Corc's own banner cost a narrow pane its whole hourly cap (CX8f). A real failure keeps its count, as Claude's does.
    if current.predecessorProvider == .codex, !current.hasSpentAnything, !reason.countsAsFailure {
      guards = guards.forgettingStart(at: current.automaticStartAt)
    }
    switch reason {
    case _ where isDroppedBack:
      // The toggle's rule: nothing of it stays, so with the toggle back the policy decides from a clean episode (`typingWentOff`). Cancel's own hold on the episode stands.
      if run?.isCancelled != true { episode = .none }
      waiting = nil
    case .heldAtWrite(let why):
      // Nothing was typed: back to waiting for a safe point, with the reason on the pane.
      if !current.isHeldAcrossResize, !current.hasWaitedOutStopPhase { heldRequestWrites += 1 }
      if current.plan.initiator == .owner, request == nil { request = current.plan }
      waiting = (.awaitingSafePoint, current.plan, .notAtPrompt(why), current.isForced)
    case .backgroundProcessesStarted(let processes):
      // Back to the safe point, whose banner names them: Rotate Anyway asks again (B3). The run tries again by
      // itself once they are gone or passed, and each try costs a handoff turn and a fresh session: the second
      // such rollback in a row holds until Try Again, as an own turn's does below (lane-proc R1; headed QA
      // 2026-10-11: a process born in every handoff turn sent Chase's own rotation round with no end).
      if current.plan.initiator == .owner, request == nil { request = current.plan }
      if let hold = guards.retryHold {
        waiting = (.pending, current.plan, hold, current.isForced)
      } else {
        waiting = (.awaitingSafePoint, current.plan, .backgroundProcesses(processes), current.isForced)
      }
    case .cliHelpersStillRunning(let helpers):
      // The CLI's own hook outlived the run's wait for it, and Corc ends none by its own choice (lane-mark4 item 1): back to the safe point, which holds while it still runs and names
      // it as the CLI's. Rotate Anyway passes it. Counted with the rollbacks the run retries by itself, so a hook that outlives every wait holds until Try Again.
      if current.plan.initiator == .owner, request == nil { request = current.plan }
      episode = episode.holding(helpers: helpers)
      if let hold = guards.retryHold {
        waiting = (.pending, current.plan, hold, current.isForced)
      } else {
        waiting = (.awaitingSafePoint, current.plan, .cliHelpersRunning(helpers), current.isForced)
      }
    case .turnStartedOnItsOwn, .backgroundTaskTurn, .keptWorkingAfterHandoff, .turnStillRunning:
      // The predecessor keeps working on its own — a Codex goal (C0b2 R5), or Claude on a finished background
      // task's results (V1h V2; a Monitor starts a turn for every event) or a scheduled turn (a cron or `/loop`
      // fire, an auto-continuation: V1j), or its own turn still runs at a look (`turnStillRunning`): back to
      // the safe point, which waits until it stops. Not a held write: work that runs a while never turns into a failure. The second such
      // rollback in a row, of either kind, holds until Try Again (`RotationGuards.retryHold`): each try
      // costs a handoff turn. In every move, also one the agent can't run a turn in: a full session's turns
      // start and fail at once, and each such try costs a fresh session (b6's ruling of 2026-10-11).
      if current.plan.initiator == .owner, request == nil { request = current.plan }
      if let hold = guards.retryHold {
        waiting = (.pending, current.plan, hold, current.isForced)
      } else {
        waiting = (.awaitingSafePoint, current.plan, .notAtPrompt(reason.description), current.isForced)
      }
    case .typingTurnedOff, .typingTurnedOffRequestInBox:
      // The owner's toggle ended it: not a try against the cap, and nothing of it stays. An owner's request is dropped, and he can click again: kept, it fired hours later, at any percent, past Rotation Off
      // and his own typing, and it undid a Cancel (review-cx8d). An automatic run gets no special path: when the toggle is back the policy decides from a clean episode, with its full notice. A real failure keeps its count (`recordingStart`).
      guards = guards.forgettingStart(at: current.automaticStartAt)
      request = nil
      episode = .none
      waiting = nil
    case .dependentsStarted(let dependents):
      // Back to the banner that names them: Rotate Anyway asks again. Counted as the processes above: once
      // they are passed or gone, the second such rollback in a row holds at the policy (lane-proc R1).
      if current.plan.initiator == .owner, request == nil { request = current.plan }
      waiting = (.pending, current.plan, .subAgentsRunning(dependents), current.isForced)
    case .inputNotConfirmed where current.isRequestInTheBox && guards.consecutiveFailures < (lastObservation?.settings ?? RotationTrigger()).failuresBeforePause:
      // The next thing the pane says is what to do, with no Try Again to find first (CX8j, live: the clear words came only after a click). The owner's own request stands, so "the rotation goes on" is true.
      // Up to the bound an automatic plan has, which `default` below takes: its failure's words show, and only a click goes on (review-echo L2: else 9 writes, 9 failures, 1 click, if the box reads empty after each).
      if current.plan.initiator == .owner, request == nil {
        request = current.plan
        isRequestKeptForTheBox = true
      }
      waiting = (.awaitingSafePoint, current.plan, .idleHold(InjectionHold.ownWriteInBox(.handoffRequest).text), current.isForced)
    default:
      if case .writeHeld = reason { heldRequestWrites = 0 }
      waiting = nil
    }
    lastRollback = reason
    stoppedPlan = reason.isTypingStop ? nil : current.plan
    run = nil
    await environment.arbiter.release(current.lease)
    publish()
  }

  /// review-cl3b SHOULD-2 (V1j delta 1): a Claude cron or `/loop` fire, or an auto-continuation, looks typed at
  /// its `UserPromptSubmit`; its transcript record, which says Claude started it, lands about 0.1 s later. A
  /// "You typed" that such a line fired, with no key in this run, is provisional: it stays "You typed" when a key
  /// comes before the record, or no record comes within `ownTurnRecordWait`. A record in time makes it Claude's
  /// own turn (`backgroundTaskTurn`): back to the safe point, counted toward the own-turn hold, no Try Again. A
  /// "You typed" from a key is never provisional.
  private func ownTurnVerdict(of current: RotationRun) async -> RotationRollback {
    guard let since = current.ownTurnCheckSince else { return .youTyped }
    let verdict = current.ownTurnVerdict
    let clock = environment.clock
    let lapse = Task {
      try? await clock.sleep(until: since.addingTimeInterval(Self.ownTurnRecordWait))
      verdict.resolve(.youTyped)
    }
    defer { lapse.cancel() }
    return await verdict.wait() ?? .youTyped
  }

  // MARK: Helpers

  private func waitFor(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> TurnEnd) async
    -> RaceOutcome<TurnEnd>
  {
    guard let interruption = run?.interruption else { return .interrupted(.cancelled) }
    let deadline = environment.clock.now().addingTimeInterval(seconds)
    return await race(deadline: deadline, clock: environment.clock, interruption: interruption, operation)
  }

  /// The toggle first, before anything a launch with it off would say (CX8d).
  private func checkTypingOn(of agent: AgentRef) async throws {
    if await environment.control.isTypingOff(agent) { throw RotationStop(reason: .typingTurnedOff) }
  }

  private func checkInterruption() throws {
    if let reason = run?.interruption.reason { throw RotationStop(reason: reason) }
  }

  /// Records `phase` (and its lineage events), tells the arbiter, and publishes.
  private func enter(_ phase: RotationPhase, events: [LineageChange]) async throws {
    if !events.isEmpty { try await append(events, step: phase.rawValue) }
    guard let lease = run?.lease else { return }
    run?.phase = phase
    record(phase)
    await environment.arbiter.noteRotationPhase(phase, lease: lease)
    publish()
  }

  func record(_ phase: RotationPhase) {
    phaseHistory.append(phase)
  }

  /// Why the journal would refuse the successor's identity, nil when it takes it. Asked of
  /// AgentStateCore's own fold — a first launch on an empty lineage — so the name rule (no leading `-`
  /// or `/`; `[` `]` allowed for `opus[1m]`) lives in one place. A conversation id can't hold a bad
  /// name at all (`ConversationID` refuses one), so only the model is asked about.
  /// What the successor launches with (Q119), read again when it launches (review-rq MUST-1): Claude fires no hook
  /// when the owner changes the mode (Shift+Tab), so the one known when the run began can be old, and the handoff
  /// request's own prompt names the true one. So the newest observation of the predecessor wins — its mode, and its
  /// model when the owner named no target (back on the model it started on: that one). A built handoff runs no turn:
  /// its newest is the last one the session named.
  ///
  /// Bypass permissions carries only to the same account (Chase's ruling of 2026-10-15): Claude shows its bypass
  /// warning — "Yes, I accept" / "No, exit" — to a session that starts in that mode unless the account has accepted
  /// it (`skipDangerousModePermissionPrompt` in its settings), and a hidden fresh session would wait there. The
  /// predecessor runs in that mode on its account, so that account has accepted it. Another account may not have,
  /// and an account the journal can't name fails closed: the fresh session starts in the owner's default mode, and
  /// `note` says so. A built handoff ran no turn, so a bypass it read may be stale (Shift+Tab fires no hook): it
  /// does not carry either (corc's safe default of 2026-10-15, pending Chase). Other modes narrow or match, and
  /// carry from a built handoff as read.
  func launchSettings(of current: RotationRun, status: HandoffStatus) -> (
    target: RotationTarget, permissionMode: String?, note: String?, effort: String?, codexPermissions: CodexPermissions?, leavesPlanModeBehind: Bool
  ) {
    var target = current.target
    var mode = current.permissionMode
    var effort: String?
    var permissions: CodexPermissions?
    // A session that still waits has not got Plan mode back, and its own turns ran in default mode: only the wait says so (R2). The row says it as it stands. Past those the newest word wins, and that's the newest record: the request's own turn, on a written handoff (CX8j, live: Plan on the record before the run, Shift-Tab out, the request's turn in default).
    var isPlanMode = waitingAfterPlanMode != nil || current.hasSeenPlanRow
    if let newest = lastObservation, newest.agent == current.predecessor {
      permissions = newest.carried.codexPermissions
      isPlanMode = isPlanMode || newest.carried.isPlanMode
      if current.plan.target == nil, let start = lineage?.record(of: current.predecessor.generation)?.start {
        target = RotationTarget(account: target.account, model: newest.carried.model ?? start.model)
        effort = newest.carried.effort
      }
      mode = newest.carried.permissionMode ?? mode
    }
    let account = lineage?.record(of: current.predecessor.generation)?.start.account
    let carried = Self.carriedMode(mode, origin: current.plan.origin, predecessorAccount: account, target: target)
    let codex = Self.carriedCodexPermissions(permissions, origin: current.plan.origin, predecessorAccount: account, target: target)
    let note = [carried.note, codex.note, Self.ownerWaitNote(leavesPlanModeBehind: isPlanMode, status: status)].compactMap { $0 }.joined(separator: " ")
    return (target, carried.mode, note.isEmpty ? nil : note, effort, codex.permissions, isPlanMode)
  }

  /// What of a Codex session's permission mode a fresh session keeps (Q119; CX8's review, F5), and what the Done banner says of the rest. Exact words only
  /// (`CodexPermissions`). Full access goes by the bypass rule of `carriedMode`, and for its own reason: `/permissions` writes no record until the next turn, so a built handoff's may be
  /// stale, and it is the widest mode there is. `never` goes with it, and with a profile the session changed to: each falls to the account's default, and on one whose default is full access, `never`
  /// alone would be full access with no asks (R4). So do a sandbox the session changed to that has no word, and no sandbox word on a move to another account. A profile the config picks comes back from the
  /// config on its own account, so it keeps its `never`. A move to another provider carries none.
  public static func carriedCodexPermissions(
    _ permissions: CodexPermissions?, origin: HandoffOrigin, predecessorAccount: Subscription?, target: RotationTarget
  ) -> (permissions: CodexPermissions?, note: String?) {
    guard let permissions, target.account.provider == .codex else { return (nil, nil) }
    var sandbox = permissions.sandboxMode
    var approval = permissions.approvalPolicy
    var notes: [String] = []
    var fallsToDefault = permissions.sandboxMode == nil && predecessorAccount != target.account
    if sandbox == CodexPermissions.fullAccess {
      if origin == .commandOSBuilt {
        notes.append(fullAccessNotConfirmed)
      } else if predecessorAccount == nil {
        notes.append(fullAccessAccountUnknown)
      } else if predecessorAccount != target.account {
        notes.append(fullAccessNotCarried)
      }
      if !notes.isEmpty {
        sandbox = nil
        fallsToDefault = true
      }
    }
    for left in permissions.leftBehind {
      switch left {
      case .approval: notes.append(codexApprovalNotCarried)
      case .sandbox:
        notes.append(codexSandboxNotCarried)
        fallsToDefault = true
      case .sandboxDetails: notes.append(codexSandboxDetailsNotCarried)
      case .namedProfile:
        notes.append(codexProfileNotCarried)
        fallsToDefault = true
      }
    }
    if fallsToDefault, approval == CodexPermissions.noAsks {
      approval = nil
      notes.append(codexApprovalNotCarried)
    }
    return (CodexPermissions(approvalPolicy: approval, sandboxMode: sandbox), notes.isEmpty ? nil : notes.joined(separator: " "))
  }

  /// The bypass rule of `launchSettings`, pure: every mode but bypass carries as read; bypass carries only from a
  /// written handoff to the same, known account — else none, with the note that says why (only for a Claude target).
  static func carriedMode(
    _ mode: String?, origin: HandoffOrigin, predecessorAccount: Subscription?, target: RotationTarget
  ) -> (mode: String?, note: String?) {
    guard mode == bypassPermissionsMode else { return (mode, nil) }
    let isClaude = target.account.provider == .claude
    if origin == .commandOSBuilt { return (nil, isClaude ? bypassNotConfirmed : nil) }
    guard let predecessorAccount else { return (nil, isClaude ? bypassAccountUnknown : nil) }
    guard predecessorAccount == target.account else { return (nil, isClaude ? bypassNotCarried : nil) }
    return (mode, nil)
  }

  /// Claude's word for the mode that skips every permission check.
  static let bypassPermissionsMode = "bypassPermissions"

  /// The Done banner's note when bypass permissions did not carry over (provisional words, Q119 / 2026-10-15).
  static let bypassNotCarried =
    "Bypass permissions didn't carry over to the other account: the fresh session started in your default permission mode."
  /// The same after a built handoff (corc's default of 2026-10-15; provisional words).
  static let bypassNotConfirmed =
    "Bypass permissions didn't carry over: Corc built this handoff without a turn, so it couldn't confirm your current mode."
  /// The same when the journal can't name the session's account (provisional words).
  static let bypassAccountUnknown =
    "Bypass permissions didn't carry over: Corc couldn't tell which account accepted it, so the fresh session started in your default permission mode."

  /// The Done banner's notes for a Codex session's permission mode (provisional words, Q119; after Claude's above).
  static let fullAccessNotCarried =
    "Full access didn't carry over to the other account: the fresh session started with your default sandbox."
  static let fullAccessNotConfirmed =
    "Full access didn't carry over: Corc built this handoff without a turn, so it couldn't confirm your current mode."
  static let fullAccessAccountUnknown =
    "Full access didn't carry over: Corc couldn't tell which account had it, so the fresh session started with your default sandbox."
  static let codexApprovalNotCarried = "Codex's approval setting didn't carry over: the fresh session started with your default approvals."
  static let codexSandboxNotCarried = "Codex's sandbox setting didn't carry over: the fresh session started with your default sandbox."
  static let codexSandboxDetailsNotCarried =
    "Extra sandbox settings, like writable folders, didn't carry over: the fresh session has only what your Codex settings give it."

  static let codexProfileNotCarried = "Your named permission profile didn't carry over: the fresh session started with your default permissions."
  /// No launch flag or setting starts a Codex session in Plan mode (0.166.0: `initial_collaboration_mask` takes the default; `rows/r05-plan.py`).
  static let planModeNotCarried = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."
  /// The same on a handoff that said `done`: there was no work to start.
  static let planModeNotCarriedNoWorkLeft = "Plan mode didn't carry over. Set it again with /plan, or tell this session what to do."
  /// A handoff that said `waiting` (Chase's ruling, 2026-11-04).
  static let waitingForOwner = "This session is waiting for you, so Corc didn't start the work. Tell it what to do."
  /// A handoff that said `blocked` (Chase's ruling, 2026-11-12, CT-266): something outside stops the agent. Its Done banner stands until the owner's key, like `waiting`.
  static let blockedForOwner = "This session is blocked, so Corc didn't start the work. Check what stopped it, then tell it what to do."
  /// A handoff whose status Corc can't read: nobody can say work should start, and with no word an idle pane is a stop no one explains (CX8e).
  static let statusNotRead = "Corc couldn't read this handoff's status, so it didn't start the work. Tell this session what to do."

  /// What the banner says of a fresh session that waits for the owner; nil when it doesn't. Plan's wait wins over the handoff's word.
  static func ownerWaitNote(leavesPlanModeBehind: Bool, status: HandoffStatus) -> String? {
    if leavesPlanModeBehind { return status == .done ? planModeNotCarriedNoWorkLeft : planModeNotCarried }
    switch status {
    case .waiting: return waitingForOwner
    case .unknown: return statusNotRead
    case .blocked: return blockedForOwner
    case .working, .done: return nil
    }
  }

  /// The wait a fresh session starts in; nil when it doesn't.
  static func ownerWait(on agent: AgentRef, leavesPlanModeBehind: Bool, status: HandoffStatus) -> OwnerWait? {
    ownerWaitNote(leavesPlanModeBehind: leavesPlanModeBehind, status: status).map { OwnerWait(agent: agent, isPlanMode: leavesPlanModeBehind, note: $0) }
  }

  static func successorIdentityProblem(_ target: RotationTarget) -> String? {
    let start = GenerationStart(
      generation: .first, reason: .launch, account: target.account, model: target.model, conversation: nil)
    let probe = LineageEvent(at: Date(timeIntervalSince1970: 0), change: .generationStarted(start))
    guard (try? AgentLineage.empty.applying(probe)) == nil else { return nil }
    return "the model name \u{201C}\(target.model.prefix(80))\u{201D} can't be passed to the CLI"
  }

  static let lostTrackReason = "Corc lost track of this rotation — restart Corc to finish it."

  /// Waits between looks at the predecessor's processes, at most, in one settle (S2).
  static let processLookRounds = 3
  /// Waits for the predecessor's turn end to settle, at most, at the last look (C0b2 R5).
  static let turnLookRounds = 3
  /// How long one look at the predecessor's processes may take (L6).
  static let processReadDeadline: TimeInterval = 5
  /// How long the handoff request waits for the pane's quiet after the Stop phase ended (lane-mark12 item 8): Claude's print at its hooks' end took about a second (headed-mark3 N2),
  /// against the injection guard's 1 s quiet rule.
  static let stopPhaseQuietLimit: TimeInterval = 5
  /// How often it tries again meanwhile. A held write types nothing.
  static let stopPhaseQuietPoll: TimeInterval = 0.25
  /// How long the mark's last look waits for git to end, and how often it looks meanwhile (`settleGit`).
  static let gitWaitLimit: TimeInterval = 10
  static let gitLookPoll: TimeInterval = 1
  /// How long a run at the mark waits, in all, for what started after its handoff request (`holdOrWait`). A `git` in the CLI's own trees waits as they do (lane-mark14 L1).
  static let lateWaitLimit: TimeInterval = 60
  /// How long a run waits for one of the CLI's own processes to end before it goes back to its banner (`settleHelpers`, lane-mark4 item 1): from the first look of the run that found
  /// that one, by pid and start time (lane-mark9 item 4), apart from `lateWaitLimit`.
  static let helperWaitLimit: TimeInterval = 5 * 60
  /// How long a run's waits for the CLI's own may take in all, from its first look that found one (lane-mark9 item 4): a chain of hooks, each inside its own 5 minutes, still sends
  /// the run back named at this, ending nothing.
  static let cliOwnRunWaitLimit: TimeInterval = 15 * 60
  /// How often the wait for the CLI's own helpers looks again (`settleHelpers`).
  static let helperLookPoll: TimeInterval = 1
  /// The longest a look waits for a CLI's redraw after a size change (`ViewFacts.redrawSeconds`, the measure is there), and how often it reads again meanwhile.
  static let lookRedrawWait: TimeInterval = 1.5
  static let lookRedrawPoll: TimeInterval = 0.05

  /// The journal reason for an error with no words of its own.
  static let unknownError = "an error Corc can't describe stopped the rotation."

  /// An error in plain words for the pane (review-f3 B6): a `LocalizedError`'s own words, AgentStateCore's
  /// plain descriptions, or the system's; never an enum's case name. nil when it has no words of its own
  /// — a `description` alone is no promise of plain words.
  static func plainWords(_ error: any Error) -> String? {
    if let words = (error as? LocalizedError)?.errorDescription, !words.isEmpty { return words }
    switch error {
    case let error as JournalError: return error.description
    case let error as LineageError: return error.description
    case let error as AgentDataError: return error.description
    case let error as AgentIdentityError: return error.description
    default: break
    }
    let system = error as NSError
    guard system.domain == NSCocoaErrorDomain || system.domain == NSPOSIXErrorDomain else { return nil }
    return system.localizedDescription
  }

  static func notAdoptedReason(_ reason: String) -> String {
    "The fresh session couldn't take this session's place (\(reason)) — restart Corc to finish the handoff."
  }

  /// The third held write in a row stops re-queuing and counts as a failure (#5).
  static func boundedHold(_ reason: RotationRollback, after heldWrites: Int) -> RotationRollback {
    guard case .heldAtWrite(let why) = reason, heldWrites + 1 >= heldWriteLimit else { return reason }
    return .writeHeld(why)
  }

  static func builtReason(_ reason: RotationReason) -> String {
    switch reason {
    case .usageLimit: "The session hit its usage limit."
    default: "The session's context is full."
    }
  }
}

/// A fresh session that got no "Continue" and waits for the owner's own key there. Plan mode didn't carry to it, so its messages hold too: a typed write would start a turn in default mode. Or its
/// handoff said `waiting` (Chase's ruling, 2026-11-04): an agent told to wait keeps that rule from its handoff, and a sender's message is a real input it should see, so they go in.
struct OwnerWait: Sendable, Equatable {
  let agent: AgentRef
  let isPlanMode: Bool
  /// What its banner says.
  let note: String
}

extension RotationRollback {
  /// The lineage's reason text: one plain line.
  var lineageText: String {
    String(description.replacingOccurrences(of: "\n", with: " ").prefix(500))
  }
}

extension RotationRollback {
  /// The run goes back to the safe point and tries again: a held write, processes born during the run, a
  /// turn the agent started on its own.
  var goesBackToTheSafePoint: Bool {
    switch self {
    case .heldAtWrite, .backgroundProcessesStarted, .cliHelpersStillRunning, .turnStartedOnItsOwn, .backgroundTaskTurn, .keptWorkingAfterHandoff,
      .turnStillRunning, .dependentsStarted:
      true
    default: false
    }
  }

  /// What the owner left unsent stops the run in its own words (lane-cx3 S3).
  static func stopped(by unsent: UnsentInput) -> RotationRollback {
    switch unsent {
    case .draft: .unsentDraft
    case .unseenEnter: .unseenEnter
    }
  }

  var isJournalFailure: Bool {
    if case .journal = self { return true }
    return false
  }
}

extension LineageError {
  /// The fold refused the event: another change came first.
  var isRefusal: Bool {
    if case .inconsistent = self { return true }
    return false
  }
}
