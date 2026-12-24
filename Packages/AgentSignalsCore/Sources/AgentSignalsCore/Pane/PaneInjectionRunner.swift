import Foundation
import SessionAllocation

/// One automation write into a pane (§3.5): its kind (the verdict's rules differ per kind) and its bytes.
public struct AutomationWrite: Sendable, Equatable {
  public let id: UUID
  public let kind: WriteKind
  public let injection: PromptInjection
  /// A `limitContinue`'s way past the limit's hold (CX5); nil for every other write.
  public let limitContinue: LimitContinueClearance?

  public init(id: UUID = UUID(), kind: WriteKind, injection: PromptInjection) {
    self.init(id: id, kind: kind, injection: injection, limitContinue: nil)
  }

  init(id: UUID = UUID(), kind: WriteKind, injection: PromptInjection, limitContinue: LimitContinueClearance?) {
    self.id = id
    self.kind = kind
    self.injection = injection
    self.limitContinue = limitContinue
  }

  /// A limit's one write (CX5). Its bytes come from its clearance, so what goes in and what the verdict cleared are one. Nil when `nonce` makes no line.
  public static func limitContinue(id: UUID = UUID(), _ clearance: LimitContinueClearance, nonce: String) -> AutomationWrite? {
    clearance.resume.line(nonce: nonce).map {
      AutomationWrite(id: id, kind: .limitContinue, injection: PromptInjection(line: $0), limitContinue: clearance)
    }
  }
}

/// What came of one automation write.
public enum AutomationWriteOutcome: Sendable, Equatable {
  /// Nothing reached the pane; the reason is the hold (or the failed write-ahead record).
  case notWritten(String)
  /// The CR went in and the agent recorded the prompt with every marker of the write (A11).
  case recorded(at: Date)
  /// Bytes went in, but the write is not confirmed: no echo, the CR withheld, or no record within 5 s.
  /// The pane's breaker is open: no automatic write until its next clean turn end (§3.4). `look`: when the
  /// screen rule held it, what its last look showed (`ScreenLook`); nil for every other reason.
  case uncertain(String, enterSent: Bool, look: ScreenLook? = nil)

  public var wroteBytes: Bool {
    if case .notWritten = self { return false }
    return true
  }
}

/// The caller's durable record of a write (§3.5, I11): "typing" before the first byte, the outcome
/// after. The message ledger (F2) and the rotation journal (F3) conform.
public protocol AutomationWriteAhead: Sendable {
  /// Called after the pane looked ready and before the first byte. A throw stops the write: nothing
  /// is typed.
  func typing(_ write: AutomationWrite) async throws
  /// Called once, after the last byte and the record check (or after a write that never started).
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async
}

/// A pane as it stood right after a drain: what every verdict and guard is made on.
public struct InjectionPaneState: Sendable {
  /// Stamped under the pane's lock, after the drain: user input recorded later is stamped later.
  public let now: Date
  public let signals: AgentPaneSignals
  /// The facts outside the signal stream: the version gate, rotation hold, input lock, arbiter grant.
  /// Its terminal is `signals.terminal`.
  public let context: VerdictContext
  /// Why a source could not be drained to its end (a spool roll that did not finish in time, review-i1b
  /// M2); nil when every source was. An undrained state never allows a byte (A4 addendum).
  public let undrained: String?
  /// What the pane's terminal shows, read right before the drain (so the drained signals are never older
  /// than the look); nil when the pane has no view. A message's echo in a Claude pane is read from it alone
  /// (`ScreenEcho`): the output's bytes are not the screen.
  public let screen: PaneScreen?

  public init(
    now: Date, signals: AgentPaneSignals, context: VerdictContext, undrained: String? = nil, screen: PaneScreen? = nil
  ) {
    self.now = now
    self.signals = signals
    self.context = context
    self.undrained = undrained
    self.screen = screen
  }

  /// A Codex pane changed size a moment ago, and what its screen reads says nothing yet (`CodexScreenDoubt.sizeSettling`). Never true of a Claude pane.
  var isSizeSettling: Bool { context.codexScreen == .cannotTell(.sizeSettling) }

  /// The same state, its verdict standing on `look` at Claude's input box (`VerdictContext.claudeBox`).
  func seeing(_ look: ClaudeBoxLook?) -> InjectionPaneState {
    InjectionPaneState(now: now, signals: signals, context: context.seeing(look), undrained: undrained, screen: screen)
  }
}

/// The pane's last look before the CR stopped it, with nothing written (`InjectionPane.writeEnter`, CX3, D5).
public struct EnterHeldBack: Error, Sendable, Equatable {
  public enum Next: Sendable, Equatable {
    /// An overlay shows: it won't pass by itself. The write ends with this reason.
    case stop
    /// What the look saw may pass in a moment: a frame came, or the view was still taking frames. A bounded number of tries.
    case tryAgain
    /// Between `PaneInjectionRunner.codexEnterWindow` and `codexEnterSettle`: decide again this many seconds on, on a new look.
    case lookAgain(after: TimeInterval)
  }

  public let reason: String
  public let next: Next

  public init(reason: String, next: Next) {
    self.reason = reason
    self.next = next
  }
}

/// One agent pane as the injector drives it (core-three I1b #3). The App conforms over the pane's PTY
/// and its signals; the tests over a fake CLI.
public protocol InjectionPane: Sendable {
  /// Drains `signals.jsonl`, the CLI file and the PTY output so far, under the pane's lock, and
  /// returns the state with `now` stamped under the same lock.
  func drain() async -> InjectionPaneState
  /// Writes bytes into the pane's PTY, past the keystroke tap. A throw means some may have gone in.
  func write(_ bytes: Data) async throws
  /// Writes the CR, under the same lock the keystroke tap stamps under, only if no user input was
  /// recorded at or after `decidedAt` (the drain `EnterGuard` decided on, review-i1b B8). False:
  /// nothing was written. `EnterHeldBack`: nothing was written. Any other throw means it may have gone in.
  func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool
  /// Right before each write: the owner's prompt proof never counts what comes before it.
  func noteAutomationWrite(at time: Date) async
  /// A write ended with some of its bytes in, or perhaps in: never one that stopped before its first byte (A4, CX6).
  func noteBytesWentIn() async
  func openBreaker(at time: Date, reason: String) async
  /// A write ended with its text in the box and no Enter (CX8g).
  func noteWriteLeftInBox(_ kind: WriteKind, at time: Date) async
  func watchRecord(_ id: UUID, markers: [String], since: Date) async
  func endWatch(_ id: UUID) async
}

extension InjectionPane {
  /// A pane that keeps no such record.
  public func noteWriteLeftInBox(_ kind: WriteKind, at time: Date) async {}
}

/// The one automation write path (core-three §3.5, I17, I18, A3, A4 addendum). Before the first byte
/// and again before the CR it drains the pane to EOF and decides on that state:
///
/// 1. the verdict before the paste (§3.4: a positive at-prompt signal; `limitBlocked` and every other
///    failed turn hold every write kind, but for A1's one exception, `WriteKind.limitContinue`; a permission
///    prompt holds) — or nothing is written;
/// 2. the caller's "typing" record, then write 1a: the line's bracketed paste;
/// 3. write 1b, the body's paste, only from `BodyGuard`, after the line's echo showed;
/// 4. write 2, the CR, `enterDelay` after the last paste, only from `EnterGuard`, written under the
///    keystroke tap's lock only if the user typed nothing since that decision. Both guards read the echo
///    of a message from the pane's screen, and of every other write — or with no screen — from its output
///    (`EchoCheck`). The screen is looked at first and the pane drained after it, so a hook line that lands
///    during the look is in the state the guard decides on. Between that drain and the CR lie the decision
///    and two short hops to the pane's lock: the owner's keys in that gap stop the CR; a change the CLI
///    draws by itself in it is not seen. A Codex pane closes more of that gap, since an approval can show there
///    (a sub-agent's, with the main thread at its prompt) and a CR answers it (CX3, D5): the CR comes within
///    `codexEnterWindow` of the last paste's start, so Codex's own 1 s delay holds an exec or patch approval back, or
///    else on a look that began `codexEnterSettle` after the paste, when one it held back has drawn; one last look reads
///    the screen right before the byte; and no frame may have come since that look began
///    (`MonitorInjectionPane.writeEnter`, `AgentPaneMonitor.writeEnter`, `EnterHeldBack`);
/// 5. the agent's own record of the prompt, within `PromptRecordCheck.confirmationWindow`.
///
/// Any miss after the first byte → no further byte, the breaker opens, the write is `uncertain`.
public struct PaneInjectionRunner: Sendable {
  /// How often a wait re-drains the pane.
  public static let pollInterval: TimeInterval = 0.05
  /// How long a paste's echo may take to show before the write is given up.
  public static let echoTimeout: TimeInterval = 3
  /// How long after its last paste began a Codex pane may get the CR on Codex's own word. Codex shows an exec, patch or permissions
  /// approval only after its input box has been idle for 1 s (`APPROVAL_PROMPT_TYPING_IDLE_DELAY`, `bottom_pane/mod.rs:243`, measured on
  /// 0.164 in `docs/evidence/codex-approval-cx3-2026-11-02.md`): one that comes after the paste waits, so the CR reaches the input box.
  /// `PromptInjection.enterDelay` is 0.4 s.
  public static let codexEnterWindow: TimeInterval = 0.8
  /// Past that window, how long after the paste's bytes went in a look must begin for the CR: an approval Codex held back has drawn by
  /// then (1 s, and room for its frame), and the look reads it. Between the two no CR goes: a held-back approval may come up under it.
  /// A slow echo or a stall costs a moment's wait, never the message (review-cx3 M4).
  public static let codexEnterSettle: TimeInterval = 1.2
  /// How many more times a Codex CR is decided on a fresh drain after a look that went out of date.
  public static let codexEnterRetries = 3
  /// The longest a write waits for a pane's size to settle before its first byte: the window twice, for a size that changed again. Past it the hold stands, in its own words (CX8g).
  public static let sizeSettleWait: TimeInterval = 2 * ViewFacts.redrawSeconds

  /// Sleeps (or, in tests, moves a fake clock). Throws when the wait is cancelled.
  public let sleep: @Sendable (TimeInterval) async throws -> Void
  #if DEBUG
  /// Debug builds with `--commandos-debug-pty-tap` only: told of each look of the paste rule and of a
  /// screen hold (`PtyTap`). Nil writes nothing; no decision reads it.
  public var lookTap: PtyTap?
  #endif

  public init(sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
    self.sleep = sleep
  }

  public func run(
    _ write: AutomationWrite, into pane: some InjectionPane, writeAhead: some AutomationWriteAhead
  ) async -> AutomationWriteOutcome {
    // A first look, so no durable record is made for a pane that is plainly not ready.
    let first = await drainPastSizeChange(of: pane, for: write.kind)
    if let hold = Self.hold(write, in: first, checkpoint: .beforePaste) { return .notWritten(hold) }
    do {
      try await writeAhead.typing(write)
    } catch {
      let outcome = AutomationWriteOutcome.notWritten("Corc couldn't record the write before typing it (\(error)).")
      await writeAhead.finished(write, outcome: outcome)
      return outcome
    }
    let outcome = await type(write, into: pane)
    await writeAhead.finished(write, outcome: outcome)
    return outcome
  }

  private func type(_ original: AutomationWrite, into pane: some InjectionPane) async -> AutomationWriteOutcome {
    // Write 1a, on a state drained right before it.
    let state = await drainPastSizeChange(of: pane, for: original.kind)
    if let hold = Self.hold(original, in: state, checkpoint: .beforePaste) { return .notWritten(hold) }
    let startedAt = state.now
    let mark = state.signals.terminal.mark
    // The look before the first byte: the input box as it stands now (`ScreenEcho.Before`).
    let boxBefore = state.screen.map(ScreenEcho.before(on:))
    let separated = Self.separatedFromDraft(original, machine: state.signals.machine, box: boxBefore, now: state.now)
    let write = Self.bodyOnItsOwnLine(separated, provider: state.signals.machine.provider)
    await pane.watchRecord(write.id, markers: write.injection.recordMarkers, since: startedAt)
    let lineStart = LineStart(
      startedAt: startedAt, mark: mark, screen: state.screen, box: boxBefore, look: state.context.claudeBox)
    let outcome = await typeAll(write, into: pane, from: lineStart)
    await pane.endWatch(write.id)
    // Past this point the first byte went in, or perhaps did: every way out of `typeAll` wrote or tried to.
    await pane.noteBytesWentIn()
    if case .uncertain(_, enterSent: false, _) = outcome { await pane.noteWriteLeftInBox(write.kind, at: startedAt) }
    return outcome
  }

  /// Deliver Now over the owner's draft: the message starts on its own line, inside the same paste (a bare
  /// Return would send the draft alone). Every other write, and a Deliver Now with no draft, is unchanged.
  static func separatedFromDraft(
    _ write: AutomationWrite, machine: AgentInputStateMachine, box: ScreenEcho.Before?, now: Date
  ) -> AutomationWrite {
    guard write.kind == .deliverNow, machine.hasOwnerDraft(now: now) || box == .notEmpty else { return write }
    return AutomationWrite(id: write.id, kind: write.kind, injection: write.injection.startingOnItsOwnLine())
  }

  /// A Codex recipient: the body's start line begins on its own line, inside its paste. Claude is unchanged.
  static func bodyOnItsOwnLine(_ write: AutomationWrite, provider: Provider) -> AutomationWrite {
    guard provider == .codex else { return write }
    return AutomationWrite(id: write.id, kind: write.kind, injection: write.injection.startingBodyOnItsOwnLine())
  }

  /// A drain that says something: while a Codex pane's size settles, drain again, up to `sizeSettleWait` (CX8g). Every kind of write comes through here. A size still moving when the wait runs out
  /// returns as it is, and its hold stands. Nothing is typed meanwhile, and a key or a signal that came is in the last drain.
  ///
  /// The window can close before the redraw's last frame is quiet: the window is 1.5 s and the quiet rule 1 s, so a frame later than 0.5 s after the change reads "still printing" with the window gone, and that counted as a try (CX8h). So once the size changed inside this wait, the quiet rule alone waits too, on the same bound.
  func drainPastSizeChange(of pane: some InjectionPane, for kind: WriteKind) async -> InjectionPaneState {
    var state = await pane.drain()
    let deadline = state.now.addingTimeInterval(Self.sizeSettleWait)
    var didSizeChange = state.isSizeSettling
    while state.now < deadline, state.isSizeSettling || (didSizeChange && Self.isOnlyStillPrinting(state, kind)) {
      do { try await sleep(Self.pollInterval) } catch { return state }
      state = await pane.drain()
      didSizeChange = didSizeChange || state.isSizeSettling
    }
    return state
  }

  /// The quiet rule is all that holds this write.
  private static func isOnlyStillPrinting(_ state: InjectionPaneState, _ kind: WriteKind) -> Bool {
    state.signals.machine.injectionVerdict(for: kind, checkpoint: .beforePaste, now: state.now, context: state.context).holds == [.recentOutput]
  }

  /// The pane right before write 1a: what each guard and the record of a held write compare against.
  private struct LineStart {
    let startedAt: Date
    let mark: TerminalModeTracker.Mark
    /// The look right before write 1a, and the input box it showed (`ScreenEcho.Before`).
    let screen: PaneScreen?
    let box: ScreenEcho.Before?
    /// The look at Claude's input box the first byte was decided on (`VerdictContext.claudeBox`). Every later check
    /// of this write stands on it: from that byte on the box holds the write, never empty again, and what may come
    /// into it since — a key, a signal — stops the write by itself (`PasteChecks`).
    let look: ClaudeBoxLook?
  }

  private func typeAll(
    _ write: AutomationWrite, into pane: some InjectionPane, from before: LineStart
  ) async -> AutomationWriteOutcome {
    let (startedAt, mark, boxBefore) = (before.startedAt, before.mark, before.box)
    if let failure = await send(write.injection.lineWrite, into: pane, at: startedAt, what: "the pasted line") {
      return await give(up: failure, enterSent: false, pane: pane)
    }
    // Write 1b: only after the line's echo.
    let afterLine = await pane.drain()
    let body = await awaitGuard(
      write, .line, pane: pane, startedAt: startedAt, checkpoint: .beforeBody, from: afterLine, seeing: before.look
    ) { state in
      BodyGuard.decide(
        machine: state.signals.machine, kind: write.kind, injection: write.injection, lineStartedAt: startedAt,
        lineMark: mark, now: state.now, context: state.context, screen: state.screen, boxBefore: boxBefore)
    } isWithheld: { decision in
      if case .withhold = decision { return true }
      return false
    } isEchoPending: { state in
      Self.isEchoPending(.line, of: write, state: state, mark: mark, boxBefore: boxBefore)
    }
    if let reason = body.state.undrained { return await give(up: reason, enterSent: false, pane: pane) }
    switch body.decision {
    case .withhold(let reason):
      let look = Self.look(for: reason, .line, of: write, after: body, before: before)
      return await give(up: reason, enterSent: false, pane: pane) {
        look?.after(hold: $0, of: write, lastLookAt: body.state.now)
      }
    case .sendBody(let bytes):
      if let failure = await send(bytes, into: pane, at: body.state.now, what: "the pasted message") {
        return await give(up: failure, enterSent: false, pane: pane)
      }
    case .noBody:
      break
    }
    // Write 2: the CR, a moment after the last paste, only from `EnterGuard`.
    do {
      try await sleep(PromptInjection.enterDelay)
    } catch {
      return await give(up: Self.cancelled, enterSent: false, pane: pane)
    }
    var retries = Self.codexEnterRetries
    var settleWaits = Self.codexEnterRetries
    while true {
      // The drain right before the CR (A4 addendum): a dialog that showed since the paste is seen first.
      let beforeEnter = await pane.drain()
      let enter = await awaitGuard(
        write, .whole, pane: pane, startedAt: startedAt, checkpoint: .beforeEnter, from: beforeEnter, seeing: before.look
      ) { state in
        EnterGuard.decide(
          machine: state.signals.machine, kind: write.kind, injection: write.injection, pasteStartedAt: startedAt,
          pasteMark: mark, now: state.now, context: state.context, screen: state.screen, boxBefore: boxBefore)
      } isWithheld: { decision in
        !decision.isSend
      } isEchoPending: { state in
        Self.isEchoPending(.whole, of: write, state: state, mark: mark, boxBefore: boxBefore)
      }
      let carriageReturn: Data
      switch enter.decision {
      case .sendEnter(let bytes): carriageReturn = bytes
      case .withhold(let reason):
        let look = Self.look(for: reason, .whole, of: write, after: enter, before: before, lineWait: body.wait)
        return await give(up: reason, enterSent: false, pane: pane) {
          look?.after(hold: $0, of: write, lastLookAt: enter.state.now)
        }
      }
      if let reason = enter.state.undrained { return await give(up: reason, enterSent: false, pane: pane) }
      await pane.noteAutomationWrite(at: enter.state.now)
      var pause = Self.pollInterval
      do {
        guard try await pane.writeEnter(carriageReturn, decidedAt: enter.state.now) else {
          return await give(up: Self.typedBeforeTheEnter, enterSent: false, pane: pane)
        }
        return await awaitRecord(write, pane: pane, enterAt: enter.state.now)
      } catch let held as EnterHeldBack {
        switch held.next {
        case .stop:
          return await give(up: held.reason, enterSent: false, pane: pane)
        case .tryAgain:
          guard retries > 0 else { return await give(up: held.reason, enterSent: false, pane: pane) }
          retries -= 1
        case .lookAgain(let seconds):
          // One wait, as a rule: the next look begins past the settle. A clock stepped back is what makes more.
          guard settleWaits > 0 else { return await give(up: held.reason, enterSent: false, pane: pane) }
          settleWaits -= 1
          pause = min(max(seconds, Self.pollInterval), Self.codexEnterSettle)
        }
      } catch {
        return await give(up: WithholdReason.writeFailed("the Enter", error), enterSent: true, pane: pane)
      }
      do {
        try await sleep(pause)
      } catch {
        return await give(up: Self.cancelled, enterSent: false, pane: pane)
      }
    }
  }

  /// Decides on `initial`, then re-drains until the guard decides for good: a withhold only because
  /// the echo has not shown yet is waited out, up to `echoTimeout`. `wait`: every state decided on, read
  /// for `part` (`WaitTally`, for the record of a held write only). Each state's verdict stands on `look`, the
  /// first byte's look at Claude's input box (`LineStart.look`).
  private func awaitGuard<Decision: Sendable>(
    _ write: AutomationWrite, _ part: ScreenEcho.Part, pane: some InjectionPane, startedAt: Date,
    checkpoint: VerdictCheckpoint, from initial: InjectionPaneState, seeing look: ClaudeBoxLook?,
    decide: (InjectionPaneState) -> Decision, isWithheld: (Decision) -> Bool, isEchoPending: (InjectionPaneState) -> Bool
  ) async -> (decision: Decision, state: InjectionPaneState, wait: WaitTally) {
    var state = initial.seeing(look)
    var wait = WaitTally()
    let deadline = state.now.addingTimeInterval(Self.echoTimeout)
    while true {
      wait = wait.adding(state, part, of: write)
      #if DEBUG
      if let lookTap, let screen = state.screen {
        let look = ScreenEcho.look(part, of: write.injection, on: screen, takesTextBefore: write.kind == .deliverNow)
        lookTap.record(.look("wait", part, look, screen: screen))
      }
      #endif
      let decision = decide(state)
      // A size change while the write is in the box says nothing either: it waits, up to the deadline (CX8g).
      let isFinal = !isWithheld(decision) || state.now >= deadline
        || !state.isSizeSettling && (!isEchoPending(state) || Self.hold(write, in: state, checkpoint: checkpoint, since: startedAt) != nil)
      if isFinal { return (decision, state, wait) }
      do { try await sleep(Self.pollInterval) } catch { return (decision, state, wait) }
      state = await pane.drain().seeing(look)
    }
  }

  /// The record of a write the screen rule held (`ScreenLook`): only for a screen reason, from the last
  /// state the guard decided on (`lineWait`: the line's wait, for the Enter's record).
  private static func look<Decision>(
    for reason: String, _ part: ScreenEcho.Part, of write: AutomationWrite,
    after wait: (decision: Decision, state: InjectionPaneState, wait: WaitTally), before: LineStart,
    lineWait: WaitTally? = nil
  ) -> ScreenLook? {
    guard WithholdCode.of(reason).isScreenRule else { return nil }
    return ScreenLook.of(
      part, of: write, state: wait.state, wait: wait.wait, startedAt: before.startedAt, mark: before.mark,
      before: before.screen, boxBefore: before.box, lineWait: lineWait)
  }

  /// After the CR: the agent's own record of the prompt, with every marker, within the window.
  private func awaitRecord(
    _ write: AutomationWrite, pane: some InjectionPane, enterAt: Date
  ) async -> AutomationWriteOutcome {
    while true {
      let state = await pane.drain()
      if let recordedAt = state.signals.recordedAt(write.id) { return .recorded(at: recordedAt) }
      guard state.now.timeIntervalSince(enterAt) < PromptRecordCheck.confirmationWindow else {
        return await give(up: Self.unconfirmed, enterSent: true, pane: pane)
      }
      do {
        try await sleep(Self.pollInterval)
      } catch {
        return await give(up: Self.unconfirmed, enterSent: true, pane: pane)
      }
    }
  }

  private func send(_ bytes: Data, into pane: some InjectionPane, at time: Date, what: String) async -> String? {
    await pane.noteAutomationWrite(at: time)
    do {
      try await pane.write(bytes)
      return nil
    } catch {
      return WithholdReason.writeFailed(what, error)
    }
  }

  /// Opens the breaker on a fresh drain. `record`: the screen rule's record of the hold, given that drain
  /// (its own look, right after the hold).
  private func give(
    up reason: String, enterSent: Bool, pane: some InjectionPane,
    record: (InjectionPaneState) -> ScreenLook? = { _ in nil }
  ) async -> AutomationWriteOutcome {
    let state = await pane.drain()
    await pane.openBreaker(at: state.now, reason: reason)
    let look = record(state)
    #if DEBUG
    if let lookTap, let look { Self.tap(lookTap, hold: reason, look: look, after: state) }
    #endif
    return .uncertain(reason, enterSent: enterSent, look: look)
  }

  #if DEBUG
  /// The give-up's own look, then the hold, into `tap`.
  private static func tap(_ tap: PtyTap, hold reason: String, look: ScreenLook, after state: InjectionPaneState) {
    if let screen = state.screen, let seen = look.afterHold?.seen {
      tap.record(.look("afterHold", look.part, seen, screen: screen))
    }
    var hold = PtyTapRecord.now("hold")
    hold.code = WithholdCode.of(reason).rawValue
    hold.part = look.part == .line ? "line" : "whole"
    tap.record(hold)
  }
  #endif

  static let unconfirmed = WithholdReason.notRecorded
  static let typedBeforeTheEnter = WithholdReason.ownerTyped
  static let cancelled = WithholdReason.stopped

  /// The verdict's hold, if any, and (after the first byte) a new signal or user input since it began.
  static func hold(
    _ write: AutomationWrite, in state: InjectionPaneState, checkpoint: VerdictCheckpoint, since: Date? = nil
  ) -> String? {
    if let undrained = state.undrained { return undrained }
    if let since {
      return PasteChecks.problem(
        machine: state.signals.machine, kind: write.kind, checkpoint: checkpoint, since: since, now: state.now,
        context: state.context)
    }
    let verdict = state.signals.machine.injectionVerdict(
      for: write.kind, checkpoint: checkpoint, now: state.now, context: state.context)
    return verdict.isAllowed ? nil : verdict.reason
  }

  /// The echo may still come: it does not show yet, and Corc can still see what the pane shows.
  private static func isEchoPending(
    _ part: ScreenEcho.Part, of write: AutomationWrite, state: InjectionPaneState, mark: TerminalModeTracker.Mark,
    boxBefore: ScreenEcho.Before?
  ) -> Bool {
    let missing = EchoCheck.problem(
      part, of: write.injection, kind: write.kind, provider: state.signals.provider, since: mark,
      terminal: state.context.terminal, screen: state.screen, boxBefore: boxBefore, reading: state.context.codexScreen)
    return missing != nil && missing != PasteChecks.cannotSee
  }
}
