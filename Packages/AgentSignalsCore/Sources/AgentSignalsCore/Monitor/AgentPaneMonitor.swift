import Foundation

/// One watched agent pane's signals behind one lock (core-three I1b #1, review-i1b M1, M2, M5). The
/// fold is `AgentPaneSignals`; this type feeds it from every reader and keeps the stamps in order:
/// every stamp is taken under the lock, so a key recorded after a drain is stamped after it.
///
/// - the signals service's timer: `poll(now:)`, bounded reads, hands back everything found since the
///   last poll — the injector's drains included (M1);
/// - the injector: `drainForWrite`, every source read to its end; while the shared spool rolls it
///   waits, and if the roll does not finish in time it says so (M2), never a verdict on a stale state;
/// - the keystroke tap: `recordUserInput`, an Enter drains the spool first, bounded (B4);
/// - the CR: `writeEnter`, under the lock, only if nothing was typed since the decision (B8);
/// - a Codex pane's thread reads (`CodexThreadFiles`): a followed rollout's earlier records and Codex's
///   session index, read on the pane's own queue — never under this lock, which the main thread takes on
///   every key and verdict (review-cx9 MUST-B) — and set here when done.
public final class AgentPaneMonitor: @unchecked Sendable {
  /// The timer's drain reads at most this many chunks of each file, so the tap never waits long.
  public static let timerReadsPerFile = 2
  /// The tap's spool drain before an Enter, on the main thread: one chunk.
  public static let tapReadsPerFile = 1
  /// At most 16 timer-size reads after a child exit. Past this, exit is known but turn end is not.
  public static let exitDrainPollLimit = 16
  /// How long the injector's drain waits for a spool roll.
  public static let rollWaitSeconds: TimeInterval = 1
  static let rollPollSeconds: TimeInterval = 0.02
  /// What the injector's drain says when a roll did not finish in time.
  public static let undrainedReason = "Corc could not read this session's signals to the end (its signal file was being rolled)."

  public let paneID: UUID
  /// Distinguishes a new monitor under the same pane and generation, including in-flight polls.
  public let identity = UUID()
  public var configuration: AgentPaneSignals.Configuration { signalsConfiguration }
  public let spool: SharedSpool
  private let signalsConfiguration: AgentPaneSignals.Configuration
  private let source: any PaneOutputSource
  private let holds: PaneAutomationHolds
  private let clock: @Sendable () -> Date
  private let lock = NSLock()
  private var signals: AgentPaneSignals
  private var cursor: UInt64?
  private var finishedRolls: Int
  private var pending: [PaneSignalEvent] = []
  private var exitDrainPolls = 0
  private var exitReported = false
  /// The Codex thread reads, on their own queue.
  private let codexFiles: CodexThreadFiles
  /// Whether its "can't tell" has stood long enough to ask (Chase, 2026-11-03).
  private var codexSubAgentAsk = CodexSubAgentAskGate()
  /// A Codex pane: when the last paste began, and when its bytes were all in (`writeEnter(decidedAt:noOutputAfter:expectedFollow:_:)`).
  private var lastPaste: (began: Date, written: Date?)?
  /// How long the Mac has slept (`CodexSubAgentDoubt.sleptSeconds`), and what it read at the last look: a jump between two looks is a sleep.
  private let sleptSeconds: @Sendable () -> TimeInterval
  private var lastSlept: TimeInterval

  /// What a drain for a write found.
  public struct WriteDrain: Sendable {
    public let now: Date
    public let signals: AgentPaneSignals
    public let isRotationHold: Bool
    public let isInputLocked: Bool
    /// Why a source was not read to its end; nil when every one was.
    public let undrained: String?
    /// The owner's Rotate Anyway passed a sub-agent Corc can't tell has ended (`PaneAutomationHolds`, CX8).
    public let isSubAgentDoubtPassed: Bool
    /// This fresh session lost Plan mode, and it waits for the owner (`PaneAutomationHolds`, CX8).
    public let isPlanModeWait: Bool
  }

  public init(
    paneID: UUID, configuration: AgentPaneSignals.Configuration, source: any PaneOutputSource, spool: SharedSpool,
    holds: PaneAutomationHolds, clock: @escaping @Sendable () -> Date = Date.init,
    codexFiles: CodexThreadFiles = CodexThreadFiles(), sleptSeconds: @escaping @Sendable () -> TimeInterval = CodexSubAgentDoubt.sleptSeconds
  ) {
    self.paneID = paneID
    self.codexFiles = codexFiles
    self.signalsConfiguration = configuration
    self.source = source
    self.spool = spool
    self.holds = holds
    self.clock = clock
    self.sleptSeconds = sleptSeconds
    lastSlept = sleptSeconds()
    signals = AgentPaneSignals(configuration)
    finishedRolls = spool.state.finishedRolls
  }

  /// Corc has held this pane's messages for a while because it can't tell whether a sub-agent ended: worth asking the owner.
  public var isCodexSubAgentAskDue: Bool {
    lock.withLock { codexSubAgentAsk.isDue(at: clock()) }
  }

  /// Corc lets go of its doubt about a Codex sub-agent now (`CodexSubAgentDoubt`).
  public var isCodexSubAgentDoubtLetGo: Bool {
    lock.withLock {
      noteWakeFromSleep()
      return signals.machine.isCodexSubAgentDoubtLetGo(now: clock())
    }
  }

  /// A Codex pane: the Mac slept since the last look, so waking starts the 30 quiet minutes again (`CodexSubAgentDoubt`). Every read of the doubt comes through here first, so the first look after a wake can't let go. Lock held.
  private func noteWakeFromSleep() {
    guard isCodex else { return }
    let slept = sleptSeconds()
    if slept - lastSlept >= CodexSubAgentDoubt.sleepGap { signals = signals.notingWake(at: clock()) }
    lastSlept = slept
  }

  /// Now, on the clock every key and drain of this pane is stamped with: when a look at its screen begins.
  public func now() -> Date { clock() }

  // MARK: Drains

  /// The timer's drain: the output so far, the spool (unless a roll runs) and the CLI file, each at
  /// most `timerReadsPerFile` chunks. Returns the fold and every event found since the last poll. `readsCodexSubAgents`: Corc may type into this pane now. With it off the poll
  /// reads no sub-agent's file and asks nothing (#86): only typing needs them. With it on again the reads go on where they stopped, and a write's own drain always reads fresh.
  public func poll(readsCodexSubAgents: Bool = true) -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    let polled = lock.withLock { () -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) in
      _ = drainAll(maxReads: Self.timerReadsPerFile)
      if readsCodexSubAgents {
        // A doubt Corc let go of asks nothing. New activity starts its minute again.
        let now = clock()
        codexSubAgentAsk = codexSubAgentAsk.noting(signals.machine.isCodexSubAgentDoubtLetGo(now: now) ? .none : signals.codexThread.subAgentLiveness, at: now)
      } else {
        codexSubAgentAsk = CodexSubAgentAskGate()
        let forgotten = signals.codexThread.forgettingSubAgentFiles()
        if forgotten != signals.codexThread { signals = signals.withCodexThread(forgotten) }
      }
      let events = pending
      pending = []
      return (signals, events)
    }
    refreshCodexThreadName(polled.signals.codexThread)
    if readsCodexSubAgents { lookAtCodexSubAgents(polled.signals.codexThread) }
    return polled
  }

  /// The injector's drain: every source read to its end and `now` stamped, under the lock. While the
  /// spool rolls it waits up to `rollWaitSeconds`, then reports the spool undrained. What it finds goes
  /// to the next `poll` (M1).
  /// `readsThreadName`: a `/goal resume` limit continue's drain reads the thread's name again first (round D, D4): only that write stands on a cut row's drawn name
  /// telling a goal's limit note from a planted one. Every other write's drain reads none and waits on none (round E, MED-D).
  public func drainForWrite(
    waitingUpTo wait: TimeInterval = rollWaitSeconds, readsThreadName: Bool = false,
    sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
  ) async -> WriteDrain {
    let deadline = clock().addingTimeInterval(wait)
    while spool.state.isRolling, clock() < deadline {
      // A cancelled write stops waiting at once (N6); its drain reports the spool undrained.
      do { try await sleep(Self.rollPollSeconds) } catch { break }
    }
    await lookAtCodexSubAgentsForWrite()
    if readsThreadName { await readCodexThreadNameForWrite() }
    return lock.withLock {
      let isDrained = drainAll(maxReads: .max)
      let held = holds.holds(of: paneID)
      return WriteDrain(
        now: clock(), signals: signals, isRotationHold: held.isRotationHold, isInputLocked: held.isInputLocked,
        undrained: isDrained ? nil : Self.undrainedReason, isSubAgentDoubtPassed: holds.isSubAgentDoubtPassed(pane: paneID),
        isPlanModeWait: held.isPlanModeWait)
    }
  }

  /// A key, paste or drop (`isSubmitKey` false) or a typed Enter, from the keystroke tap, before the
  /// bytes reach the PTY. An Enter drains the spool first (one chunk, on the main thread), so a dialog's
  /// signal and a running turn are applied before it. Returns what that drain found. `isTextEdit`: it only
  /// typed or erased text (lane-rsafe). `isSendNow`: Claude's send-now chord, drained before as an Enter is
  /// (lane-sendnow). `isChordPrefix`: Ctrl-X, no typed key to the owner's proof (review-sendnow MUST-2). `codexLook`: a Codex
  /// pane's screen, read on the main thread right before this call (CX3): it is this key's look, and a look like any other.
  @discardableResult
  public func recordUserInput(
    isSubmitKey: Bool, isSendNow: Bool = false, isChordPrefix: Bool = false, isTextEdit: Bool = false,
    codexLook: CodexOverlayLook? = nil
  ) -> [PaneSignalEvent] {
    lock.withLock {
      var found: [PaneSignalEvent] = []
      if isSubmitKey || isSendNow {
        found = spool.reading { isRolling, rolls in
          guard !isRolling else { return [] }
          finishRolls(upTo: rolls)
          let step = signals.drainingSpool(now: clock(), maxReads: Self.tapReadsPerFile)
          signals = step.signals
          return step.events
        }
      }
      if let codexLook {
        let step = signals.notingCodexLook(codexLook, at: clock())
        signals = step.signals
        found += step.events
      }
      signals = signals.recordingUserInput(
        isSubmitKey: isSubmitKey, isSendNow: isSendNow, isChordPrefix: isChordPrefix, isTextEdit: isTextEdit,
        codexLook: codexLook, at: clock())
      // What a write drain found before this, then what this drain found: the services see them in
      // the order they happened (N3).
      let events = pending + found
      pending = []
      return events
    }
  }

  /// Input from before this monitor existed (the signals service kept it, B5), in order, with its own
  /// stamps. None of it counts as a text edit (lane-rsafe): fail closed.
  public func recordEarlyInput(_ inputs: [(isSubmitKey: Bool, at: Date)]) {
    lock.withLock {
      for input in inputs { signals = signals.recordingUserInput(isSubmitKey: input.isSubmitKey, at: input.at) }
    }
  }

  /// The output, the spool and the CLI file, then the process's exit; events kept for `poll`. False
  /// when the spool was not read (a roll runs). Lock held.
  private func drainAll(maxReads: Int) -> Bool {
    noteWakeFromSleep()
    feedOutput()
    let now = clock()
    // A write drain normally reads through the file. Once the child is reaped, even that path
    // takes only timer-size pieces; the rest is reconciled by later polls.
    let reads = source.exitedAt == nil ? maxReads : min(maxReads, Self.timerReadsPerFile)
    let preserveExitRollout = source.exitedAt != nil && isCodex
    let skipUnopenedExitRollout = preserveExitRollout && !signals.hasOpenedCodexRollout
    let isSpoolRead = spool.reading { isRolling, rolls -> Bool in
      guard !isRolling else { return false }
      finishRolls(upTo: rolls)
      let step = exitReported || skipUnopenedExitRollout
        ? signals.drainingSpool(now: now, maxReads: reads)
        : signals.draining(now: now, maxReads: reads, preservingCLIFile: preserveExitRollout)
      signals = step.signals
      pending += step.events
      return true
    }
    if !isSpoolRead, !exitReported, !skipUnopenedExitRollout {
      let step = signals.drainingCLIFile(now: now, maxReads: reads, preservingOriginalFile: preserveExitRollout)
      signals = step.signals
      pending += step.events
    }
    if let exit = source.exitedAt {
      // The input state reflects the real exit at once. The diagnostic waits until the bounded
      // reader catches up, since task_complete may still be behind its two chunks.
      signals = signals.notingExit(at: exit)
      if isCodex, !exitReported {
        exitDrainPolls += 1
        if let confirmed = source.confirmedExitAt {
          let read = signals.codexExitRolloutRead
          if read != .backlogged || exitDrainPolls >= Self.exitDrainPollLimit {
            let turn = read == .caughtUp ? signals.codexUnresolvedTurnLimitLines : nil
            pending.append(.processExited(CodexProcessExit(
              pane: paneID, monitorID: identity, generation: signalsConfiguration.generation, subscription: signalsConfiguration.subscription,
              at: confirmed, turnID: turn?.turnID, limitLines: turn?.lines ?? [])))
            exitReported = true
          }
        } else if exitDrainPolls >= Self.exitDrainPollLimit {
          // An unconfirmed end never yields an N3 event, and cannot keep tailing forever.
          exitReported = true
        }
      }
    }
    return isSpoolRead
  }

  /// Before a spool read, with the spool held for reading: every roll that finished since this monitor
  /// last read is finished here too (the old file's last lines, then the new file). Lock held.
  private func finishRolls(upTo rolls: Int) {
    guard rolls > finishedRolls else { return }
    let step = signals.finishingSpoolRoll(rolledTo: spool.rolledPath, now: clock())
    signals = step.signals
    pending += step.events
    finishedRolls = rolls
  }

  /// The pane's output since the last read, stamped with each frame's own time. Lock held.
  private func feedOutput() {
    let output = source.output(after: cursor)
    if output.missedFrames { signals = signals.notingMissedOutput(at: clock()) }
    for frame in output.frames {
      signals = signals.feedingOutput(frame.bytes, at: frame.at, sequence: frame.sequence)
      cursor = frame.sequence
    }
  }

  // MARK: The injector's marks

  /// Writes the CR under the lock, only if no user input was recorded at or after `decidedAt` (B8).
  /// `write` must be bounded: the tap waits for this lock.
  public func writeEnter(decidedAt: Date, _ write: () throws -> Void) rethrows -> Bool {
    try lock.withLock {
      if let typed = signals.machine.lastUserInputAt, typed >= decidedAt { return false }
      try write()
      return true
    }
  }

  /// What came of a CR gated on the pane's output (`writeEnter(decidedAt:noOutputAfter:expectedFollow:_:)`).
  public enum GatedEnter: Sendable, Equatable {
    case written
    /// The owner typed at or after the decision.
    case typed
    /// The PTY gave a frame after `mark`: the look before this byte is out of date.
    case outputMoved
    /// This write began on a known rollout and the monitor has followed a different one since.
    case followChanged
    /// Too late for `PaneInjectionRunner.codexEnterWindow`, and the look began too early for `codexEnterSettle`: look again in this many
    /// seconds.
    case tooSoonAfterThePaste(wait: TimeInterval)
  }

  /// Where a look at this pane's screen began, for a CR: the newest frame read then, and when.
  public struct OutputMark: Sendable, Equatable {
    public let sequence: UInt64?
    public let at: Date
  }

  /// A look is about to be taken at this pane's screen, for a CR: every frame so far goes to the fold, and this is where it began. A frame
  /// after the mark came after the look began (`writeEnter(decidedAt:noOutputAfter:expectedFollow:_:)`).
  public func outputMark() -> OutputMark {
    lock.withLock {
      feedOutput()
      return OutputMark(sequence: cursor, at: clock())
    }
  }

  /// A paste into this pane begins, before any hop on its way to the PTY.
  public func notePasteBegan() {
    lock.withLock { lastPaste = (clock(), nil) }
  }

  /// That paste's bytes are all in.
  public func notePasteWritten() {
    lock.withLock { lastPaste?.written = clock() }
  }

  /// Writes the CR under the lock, only if nothing was typed since the decision, the PTY gave no frame after `mark` — an overlay has to
  /// draw before anyone can see it, so a look older than this byte's last frame says nothing — and the moment is safe after the last
  /// paste (CX3, D5, review-cx3 M1). Stamped here, with the clock read right before the byte, so no hop or stall can fall between.
  public func writeEnter(
    decidedAt: Date, noOutputAfter mark: OutputMark, expectedFollow: Int? = nil, _ write: () throws -> Void
  ) rethrows -> GatedEnter {
    try lock.withLock {
      if let typed = signals.machine.lastUserInputAt, typed >= decidedAt { return .typed }
      if let expectedFollow, signals.codexThread.follow != expectedFollow { return .followChanged }
      guard source.output(after: mark.sequence).frames.isEmpty else { return .outputMoved }
      if let wait = pasteWait(now: clock(), lookBegan: mark.at) { return .tooSoonAfterThePaste(wait: wait) }
      try write()
      return .written
    }
  }

  /// Seconds until a CR may go, or nil when it may go now: inside the window from the last paste's start, where Codex still holds back
  /// a new exec or patch approval; or on a look that began once any approval it held back has drawn. Lock held.
  private func pasteWait(now: Date, lookBegan: Date) -> TimeInterval? {
    guard let lastPaste else { return nil }
    if now.timeIntervalSince(lastPaste.began) <= PaneInjectionRunner.codexEnterWindow { return nil }
    let settled = (lastPaste.written ?? now).addingTimeInterval(PaneInjectionRunner.codexEnterSettle)
    return lookBegan >= settled ? nil : max(0, settled.timeIntervalSince(now))
  }

  /// A look at this Codex pane's screen, from the signals service's watch: an overlay shown or gone goes to the fold, and its
  /// signal to the next `poll`.
  public func noteCodexLook(_ look: CodexOverlayLook) {
    lock.withLock {
      let step = signals.notingCodexLook(look, at: clock())
      signals = step.signals
      pending += step.events
    }
  }

  /// What Codex's screen reads as now, counting how long its input box has been out of sight (`CodexBoxWatch`).
  public func readingCodexScreen(_ reading: CodexScreenReading) -> CodexScreenReading {
    lock.withLock {
      let now = clock()
      signals = signals.notingCodexScreen(reading, at: now)
      return signals.codexBox.reading(reading, now: now)
    }
  }

  public func noteBytesWentIn() {
    lock.withLock { signals = signals.notingBytesWentIn() }
  }

  public func noteAutomationWrite(at time: Date) {
    lock.withLock { signals = signals.notingAutomationWrite(at: time) }
  }

  /// A look at the pane's input box (`AgentPaneSignals.notingBoxLook`).
  public func noteBoxLook(_ look: ClaudeBoxLook) {
    lock.withLock { signals = signals.notingBoxLook(look) }
  }

  public func noteWriteLeftInBox(_ kind: WriteKind, at time: Date) {
    lock.withLock { signals = signals.notingWriteLeftInBox(kind, at: time) }
  }

  public func openBreaker(at time: Date, reason: String) {
    lock.withLock { signals = signals.openingBreaker(at: time, reason: reason) }
  }

  public func watchRecord(_ id: UUID, markers: [String], since: Date) {
    lock.withLock { signals = signals.watchingRecord(id, markers: markers, since: since) }
  }

  public func endWatch(_ id: UUID) {
    lock.withLock { signals = signals.endingWatch(id) }
  }

  // MARK: State

  /// The fold and the holds as they stand, without a drain.
  public var current: (signals: AgentPaneSignals, isRotationHold: Bool, isInputLocked: Bool, isPlanModeWait: Bool) {
    let held = holds.holds(of: paneID)
    return lock.withLock {
      noteWakeFromSleep()
      return (signals, held.isRotationHold, held.isInputLocked, held.isPlanModeWait)
    }
  }

  /// A Codex pane: the App looks in its process tree for the rollout it writes — at first, and again
  /// whenever Codex switches threads (`CodexRolloutFinder`).
  public var isCodex: Bool { signalsConfiguration.subscription.provider == .codex }

  /// The rollout which can be pinned for a Codex write, once the pane has one.
  var knownCodexFollow: Int? {
    lock.withLock { signals.codexThread.hasConversation ? signals.codexThread.follow : nil }
  }

  /// The CLI file followed now; nil before one is found.
  public var cliFilePath: String? {
    lock.withLock { signals.cliFilePath }
  }

  /// Reaped process evidence, even while its bounded rollout drain is catching up.
  public var hasConfirmedExit: Bool { source.confirmedExitAt != nil }

  /// Follows `path` from now on — a Codex rollout from its first record stamped at or after
  /// `recordsFrom`, never before the launch (`AgentPaneSignals.followingCLIFile`).
  public func followCLIFile(_ path: String, recordsFrom: Date? = nil) {
    let (before, after) = lock.withLock { () -> (Int, CodexThreadWatch) in
      let before = signals.codexThread.follow
      // A reap may arrive after the finder's final process-identity check. Never replace the
      // rollout of an ended pane: its last verified bytes still need this monitor's drain.
      guard !isCodex || source.exitedAt == nil else { return (before, signals.codexThread) }
      signals = signals.followingCLIFile(path, recordsFrom: recordsFrom)
      return (before, signals.codexThread)
    }
    guard isCodex, after.follow != before else { return }
    let follow = after.follow
    codexFiles.scanHistory(of: path) { [weak self] found in
      self?.updateCodexThread { $0.withHistory(ofFollow: follow, found) }
    }
    // A resumed conversation's first line is older than the tail: its folder is read from the file itself (round D).
    codexFiles.readFolder(ofRolloutAt: path) { [weak self] cwd in
      self?.updateCodexThread { $0.withFolder(ofFollow: follow, cwd) }
    }
    refreshCodexThreadName(after)
  }

  // MARK: The Codex thread's reads

  /// Asks the pane's own queue for the name Codex's session index gives the followed thread now.
  private func refreshCodexThreadName(_ thread: CodexThreadWatch) {
    guard isCodex, let path = thread.followedPath else { return }
    let follow = thread.follow
    codexFiles.refreshName(ofRolloutAt: path) { [weak self] name in
      self?.updateCodexThread { $0.withName(ofFollow: follow, name) }
    }
  }

  /// Asks the pane's own queue to read on in each sub-agent's own rollout (M3): a stat per file, then what it gained, bounded per look.
  private func lookAtCodexSubAgents(_ thread: CodexThreadWatch) {
    guard isCodex, let path = thread.followedPath else { return }
    let refs = thread.subAgentThreads
    guard !refs.isEmpty else { return }
    codexFiles.lookAtSubAgents(refs, rollout: path) { [weak self] report in
      guard let self else { return }
      let now = clock()
      updateCodexThread { $0.withSubAgentFiles(report, at: now) }
    }
  }

  /// The same before a write's drain, and waited for: a sibling that restarted a finished sub-agent shows only in that sub-agent's file (M3).
  private func lookAtCodexSubAgentsForWrite() async {
    guard isCodex else { return }
    let thread = lock.withLock { signals.codexThread }
    let refs = thread.subAgentThreads
    guard let path = thread.followedPath, !refs.isEmpty else { return }
    let report = await codexFiles.lookAtSubAgentsNow(refs, rollout: path)
    let now = clock()
    updateCodexThread { $0.withSubAgentFiles(report, at: now) }
  }

  /// How long a write's drain waits for the thread's name (round D): far past a read of the session index's newest lines, short beside a write.
  static let nameReadSeconds: TimeInterval = 0.5

  /// The followed thread's name, read for a write and waited for (round D): the name a cut row's goal note leans on is the session index's now, not the last poll's.
  /// The name the watch holds stands only when this read finds the same; another name, none, a failed read or one past `nameReadSeconds` leave it unread until the
  /// next poll's refresh, so a row that draws a name holds. A write's read only ever adds holds.
  private func readCodexThreadNameForWrite() async {
    guard isCodex else { return }
    let thread = lock.withLock { signals.codexThread }
    guard let path = thread.followedPath else { return }
    let name = await codexFiles.readNameNow(ofRolloutAt: path, within: Self.nameReadSeconds)
    updateCodexThread { $0.confirmingName(ofFollow: thread.follow, name) }
  }

  /// Sets what a read found, under the lock: a value change, no I/O.
  private func updateCodexThread(_ change: (CodexThreadWatch) -> CodexThreadWatch) {
    lock.withLock { signals = signals.withCodexThread(change(signals.codexThread)) }
  }

  /// Waits for the Codex thread reads queued so far (tests).
  func waitForCodexThreadReads() {
    codexFiles.waitUntilIdle()
  }
}

#if DEBUG
extension AgentPaneMonitor {
  /// Debug ▸ Simulate on a Codex pane: `lines` take the place of rollout lines read from the CLI file
  /// (`AgentPaneSignals.foldingSimulatedRollout`). The events go to the next `poll`, as a real read's do.
  public func simulateRollout(_ lines: [Data]) {
    lock.withLock {
      let step = signals.foldingSimulatedRollout(lines, now: clock())
      signals = step.signals
      pending += step.events
    }
  }
}
#endif
