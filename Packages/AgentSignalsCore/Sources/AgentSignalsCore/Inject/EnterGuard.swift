import Foundation
import SessionAllocation

/// Hands out write 1b (the body paste) of a `PromptInjection` (§3.5, review #2). It passes only when,
/// on a freshly drained state, the verdict still allows (the line's own echo is expected, so the
/// quiet rule is skipped; paste mode must be on), the line's echo shows (`EchoCheck`: on the pane's
/// screen; in its output since write 1a began for a pane with no screen), no lifecycle signal arrived
/// since, and the user typed nothing since. A miss after write 1a leaves the line in the prompt: the caller marks the write
/// uncertain and opens the breaker.
public enum BodyGuard {
  public enum Decision: Sendable, Equatable {
    /// Write 1b: these bytes, now.
    case sendBody(Data)
    /// The write has no body: go on to `EnterGuard`.
    case noBody
    case withhold(String)
  }

  /// - Parameters:
  ///   - lineStartedAt: when write 1a began (after the spool was drained under the write lock).
  ///   - lineMark: the terminal mark taken right before write 1a.
  ///   - screen: the pane's screen, read right before this state's drain; nil when the pane has none.
  ///   - boxBefore: the input box as the screen showed it right before write 1a; nil when the pane had no
  ///     screen then.
  public static func decide(
    machine: AgentInputStateMachine, kind: WriteKind, injection: PromptInjection, lineStartedAt: Date,
    lineMark: TerminalModeTracker.Mark, now: Date, context: VerdictContext, screen: PaneScreen? = nil,
    boxBefore: ScreenEcho.Before? = nil
  ) -> Decision {
    guard let bodyWrite = injection.bodyWrite else { return .noBody }
    if let problem = PasteChecks.problem(
      machine: machine, kind: kind, checkpoint: .beforeBody, since: lineStartedAt, now: now, context: context)
    {
      return .withhold(problem)
    }
    if let missing = EchoCheck.problem(
      .line, of: injection, kind: kind, provider: machine.provider, since: lineMark, terminal: context.terminal,
      screen: screen, boxBefore: boxBefore)
    {
      return .withhold(missing)
    }
    return .sendBody(bodyWrite)
  }
}

/// Hands out write 2 (the CR) of a `PromptInjection` (§3.5, A3, I17, S1 #8). It passes only when, on
/// a freshly drained state, the verdict is still allowed, the echo of every paste shows (`EchoCheck`: on
/// the pane's screen, the input box holding the write, nothing else, and the caret; for a pane with no
/// screen, in the output since write 1a began, the line's marker and then, after the last place it shows,
/// the body's placeholder — the pane's own CLI's — or nonce), no lifecycle signal arrived since write 1a
/// began, and the user typed nothing since. Any miss → no CR; the caller marks the write uncertain and opens the breaker. A CR after a
/// swallowed paste would submit Claude's own prompt suggestion, and a CR into a dialog answers it (C0:
/// Enter approves a permission prompt; C0b: Codex's too).
public enum EnterGuard {
  public enum Decision: Sendable, Equatable {
    /// Write 2: these bytes (one CR), now. The only way to get a CR (I17 by type).
    case sendEnter(Data)
    case withhold(String)

    public var isSend: Bool {
      if case .sendEnter = self { return true }
      return false
    }
  }

  /// - Parameters:
  ///   - pasteStartedAt: when write 1a began (after the spool was drained under the write lock).
  ///   - pasteMark: the terminal mark taken right before write 1a.
  ///   - screen: the pane's screen, read right before this state's drain; nil when the pane has none.
  ///   - boxBefore: the input box as the screen showed it right before write 1a; nil when the pane had no
  ///     screen then.
  public static func decide(
    machine: AgentInputStateMachine, kind: WriteKind, injection: PromptInjection, pasteStartedAt: Date,
    pasteMark: TerminalModeTracker.Mark, now: Date, context: VerdictContext, screen: PaneScreen? = nil,
    boxBefore: ScreenEcho.Before? = nil
  ) -> Decision {
    if let problem = PasteChecks.problem(
      machine: machine, kind: kind, checkpoint: .beforeEnter, since: pasteStartedAt, now: now, context: context)
    {
      return .withhold(problem)
    }
    if let missing = EchoCheck.problem(
      .whole, of: injection, kind: kind, provider: machine.provider, since: pasteMark, terminal: context.terminal,
      screen: screen, boxBefore: boxBefore, reading: context.codexScreen)
    {
      return .withhold(missing)
    }
    return .sendEnter(PromptInjection.carriageReturn)
  }
}

/// Whether a write's pastes show in the pane, for both guards. One rule speaks, never both:
///
/// - A message (`.message`, `.deliverNow`) into a Claude pane with a screen: the screen alone
///   (`ScreenEcho`). The input box, at Claude's plain prompt, must hold the write and nothing else — and
///   must have been seen empty right before write 1a, unless the write takes the owner's text with it
///   (Deliver Now). The output's bytes are not asked: Claude draws by cell diff and they have holes.
/// - Every other write (the rotation's handoff request, "Continue": one line, no body), a pane with no
///   screen (it has no view), and a Codex pane: the output since the mark (`PasteEcho`), exactly as before
///   — the line's marker, then the body's placeholder or nonce. A long one-line request never fits Claude's
///   capped box whole in a short pane; a screen rule for those kinds is a later lane (b6 ruling).
/// - A Codex pane's body also shows on the screen's own proof (CX8j): Codex draws by cell diff too, and a body's
///   paste redraws rows the line's paste held, so its nonce's bytes can have holes (live, 1 of 5 messages: the
///   text stayed in the box overnight). Bytes or rows: the rows must hold this write, on a look that reads as main
///   (`CodexScreenReader.boxHoldsOwnWrite`). A `/side` or a sub-agent never passes this way.
///
/// Each rule has its own reasons (`WithholdReason`), so the caller's record says which one spoke.
enum EchoCheck {
  /// Nil when `part` of the write shows; else why not. `reading`: what a Codex pane's screen reads, on this write's own look.
  static func problem(
    _ part: ScreenEcho.Part, of injection: PromptInjection, kind: WriteKind, provider: Provider,
    since mark: TerminalModeTracker.Mark, terminal: TerminalModeTracker, screen: PaneScreen?,
    boxBefore: ScreenEcho.Before?, reading: CodexScreenReading? = nil
  ) -> String? {
    // A goal's resume names no marker, and the status row's own note holds its words: only the box can say (CX5).
    if injection.line == .goalResume {
      guard let screen else { return PasteChecks.cannotSee }
      return CodexLimitShapes.holdsGoalResume(screen) ? nil : WithholdReason.goalResumeNotInTheBox
    }
    guard provider == .claude, kind == .message || kind == .deliverNow, let screen else {
      guard let shown = terminal.visibleText(since: mark) else { return PasteChecks.cannotSee }
      guard PasteEcho.lineShown(injection, in: shown) else { return WithholdReason.outputLineMissing }
      guard part == .line || PasteEcho.bodyShown(injection, provider: provider, in: shown)
        || codexBoxHolds(injection, kind: kind, screen: screen, reading: reading)
      else {
        return WithholdReason.outputBodyMissing
      }
      return nil
    }
    let takesTextBefore = kind == .deliverNow
    let look = ScreenEcho.look(part, of: injection, on: screen, takesTextBefore: takesTextBefore)
    switch look.reading {
    case .ours:
      // What a box holds that was not seen empty is not the write alone, whatever it shows now.
      if takesTextBefore { return nil }
      switch boxBefore {
      case .empty: return nil
      case .notEmpty: return WithholdReason.screenNotEmptyBefore
      case .notSeen, nil: return WithholdReason.screenNotSeenBefore
      }
    case .lineOnly: return WithholdReason.screenBodyMissing
    case .notOnlyOurs: return WithholdReason.screenNotOnlyOurs
    case .notWhole(let columns, let rows):
      let isSmall = columns < ScreenEcho.provenColumns || rows < ScreenEcho.provenRows
      return isSmall ? WithholdReason.screenNotWholeSmallPane : WithholdReason.screenNotWhole
    case .otherMode: return WithholdReason.screenOtherMode
    case .notAlternate: return WithholdReason.screenNotAlternate
    case .notShown:
      // The caret inside the whole write has its own words; every other check keeps the line's.
      return look.unseen == .caretInsideText ? WithholdReason.screenCaretInside : WithholdReason.screenLineMissing
    }
  }

  /// A Codex pane's rows hold this whole write, on a look that reads as main. A first byte goes only on a main reading, and a key since stops the write by itself (`PasteChecks`). A Claude pane has no reading, so it never comes here.
  private static func codexBoxHolds(_ injection: PromptInjection, kind: WriteKind, screen: PaneScreen?, reading: CodexScreenReading?) -> Bool {
    guard reading == .mainConversation, let screen, let body = injection.bodyWrite else { return false }
    let text = MonitorInjectionPane.drawn(ofPaste: injection.lineWrite) + MonitorInjectionPane.drawn(ofPaste: body)
    return CodexScreenReader.boxHoldsOwnWrite(screen, text: text, takesTextBefore: kind == .deliverNow)
  }
}

/// The checks both guards share: the verdict again, no new signal and no user input since write 1a.
enum PasteChecks {
  static let cannotSee = WithholdReason.cannotSee

  static func problem(
    machine: AgentInputStateMachine, kind: WriteKind, checkpoint: VerdictCheckpoint, since: Date, now: Date,
    context: VerdictContext
  ) -> String? {
    let verdict = machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: now, context: context)
    guard verdict.isAllowed else { return verdict.reason }
    if let signal = machine.recentSignals.first(where: { $0.at >= since && !isBenign($0.kind) }) {
      return WithholdReason.sessionChanged(describe(signal.kind))
    }
    if let input = machine.lastUserInputAt, input >= since {
      return WithholdReason.ownerTyped
    }
    return nil
  }

  /// Signals that say nothing about the input box: the idle notice, a sign-in notice and a sub-agent's hook line
  /// (the machine keeps none of those; its permission prompt holds through the verdict). Nor does a record of
  /// a prompt folded into a running turn with no time of its own: stamped when it was read, it can't say it
  /// came after the paste began (review-cl1b final INFO). A prompt that goes in during the paste shows
  /// through its own `UserPromptSubmit`.
  private static func isBenign(_ kind: AgentSignal.Kind) -> Bool {
    switch kind {
    case .notice(.idlePrompt), .notice(.authSuccess), .promptAbsorbed(_, isStamped: false), .subAgent: true
    default: false
    }
  }

  private static func describe(_ kind: AgentSignal.Kind) -> String {
    switch kind {
    case .sessionStarted: "a session start"
    case .promptSubmitted, .promptRecorded: "a prompt went in"
    case .automaticPrompt: "a background task started a turn"
    case .automaticPromptRecorded: "Claude started a turn on its own"
    case .teammateTurnRecorded: "a teammate's message started a turn"
    case .promptAbsorbed, .midTurnPrompt: "a prompt went into the running turn"
    case .goalCommand: "a /goal went in"
    case .turnStarted: "a turn started"
    case .turnAborted: "a turn was interrupted"
    case .toolStarted, .toolFinished: "a tool ran"
    case .permissionRequested, .screenDialogShown: "a permission prompt"
    case .screenDialogGone: "a permission prompt closed"
    case .notice: "a notice"
    case .compactionStarted, .compactionFinished: "a compaction"
    case .turnEnded: "a turn ended"
    case .turnFailed: "a turn failed"
    case .limitReported: "a usage limit"
    case .sessionEnded: "the session ended"
    case .unrecognized: "an unknown signal"
    case .subAgent: "a sub-agent's signal"
    }
  }
}
