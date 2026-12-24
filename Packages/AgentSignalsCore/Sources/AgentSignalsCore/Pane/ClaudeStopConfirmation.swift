import Foundation

/// Whether a Claude `Stop` ended its turn (V1l R1, delta 1). A Stop hook can refuse a `Stop`: an active `/goal`'s
/// judge, or any hook of the owner's that blocks. Then the SAME turn goes on — live, 5.1 s after the first `Stop`,
/// with the same prompt id, more tool hooks and a second `Stop` — and nothing in the first `Stop` says so
/// (`stop_hook_active` false). Read as a turn end, it would let Corc type into the running turn, a rotation
/// take its reply as the handoff, and a limit watch see a clean end. So `AgentPaneSignals` passes a Claude `Stop`
/// on only once its turn's end is confirmed: by the transcript's `turn_duration` (it lands only after the turn's
/// FINAL `Stop`, 80 ms after it live), by the next turn's start, or by the session's end. A Stop hook's
/// "Stop hook feedback:" record, or the turn's own work after the `Stop` (a tool, a dialog, a prompt with its id, a
/// failure), says the turn goes on: that `Stop` is dropped, and the next one waits in its place. Until then the
/// pane reads the turn as running (fail closed). Bounded: past `confirmSeconds` the `Stop` passes on as it always
/// did — and so it does when no `turn_duration` can come: at once with no transcript named, at the drain's end
/// with one not there (or lost). A Stop hook's feedback read after such a `Stop` passed on holds the pane until
/// the next clean turn end. A value type, fed in arrival order by `AgentPaneSignals`, Claude only.
struct ClaudeStopConfirmation: Sendable, Equatable {
  /// How long a `Stop` waits at most for word of its turn's end. Live: `turn_duration` 0.08 s after the final
  /// `Stop` (V1l), 0.2–0.5 s after the final record (C0); a goal's judge refused a `Stop` 1.54 s after it, and the
  /// turn's work went on 5.1 s after it (V1l R1) — so with no transcript word at all, the turn's own next hook
  /// still lands inside the wait. A slower Stop hook (one of the owner's own) delays `turn_duration` with it.
  static let confirmSeconds: TimeInterval = 10
  /// A transcript stamp keeps whole milliseconds; a hook line's, the helper's own clock reading. Word about a
  /// `Stop` is stamped after it — Claude writes it once every Stop hook, Corc's helper too, has exited — but
  /// may read up to this much before it.
  static let stampSlack: TimeInterval = 0.001

  /// A Claude `Stop` and the prompt id its hook line names.
  struct Stop: Sendable, Equatable {
    let signal: AgentSignal
    let promptID: String?
  }

  /// What reading a signal does to the `Stop` that waits.
  struct Step: Sendable, Equatable {
    /// A `Stop` whose turn's end the signal confirmed: pass it on before the signal.
    var confirmed: Stop?
    /// The signal is itself a `Stop`, now waiting: apply nothing yet.
    var isHeld = false
  }

  /// What a Stop hook's feedback record says.
  enum Feedback: Sendable, Equatable {
    /// It refused the `Stop` that waits: that one is dropped, and the turn runs on.
    case droppedWaitingStop
    /// It refused a `Stop` that already passed on unconfirmed (past the wait, or with no transcript to read): the
    /// turn went on after Corc read its end. The pane holds until the next clean turn end.
    case passedStopWentOn
    case none
  }

  /// The `Stop` waiting for word of its turn's end.
  private(set) var waiting: Stop?
  /// The last `Stop` passed on with no word of its turn's end: a feedback record read late may still name it.
  private var unconfirmed: Stop?

  /// Reads `signal` (with its hook line's prompt id, or its record's) before the pane applies it.
  /// `hasTranscript`: the hooks named a transcript to follow. With none, no word of a turn's end can come: a
  /// `Stop` applies at once, as it always did.
  mutating func reading(_ signal: AgentSignal, promptID: String?, source: PanePrompt.Source, hasTranscript: Bool) -> Step {
    var step = Step()
    if let stop = waiting {
      switch Self.tell(signal, promptID: promptID, source: source, about: stop) {
      case .turnGoesOn: waiting = nil
      case .turnEnded: step.confirmed = takeWaiting()
      case .nothing: break
      }
    }
    if case .turnEnded = signal.kind, hasTranscript {
      waiting = Stop(signal: signal, promptID: promptID)
      step.isHeld = true
    }
    return step
  }

  /// The transcript's `turn_duration` stamped `at`: the turn of the waiting `Stop` is over. One stamped before
  /// that `Stop` is an earlier turn's, read late; one with no stamp can't be placed. Neither says anything.
  mutating func readingTurnDuration(at: Date?) -> Stop? {
    guard let stop = waiting, let at, Self.isAtOrAfter(at, stop) else { return nil }
    return takeWaiting()
  }

  /// A Stop hook's feedback record of prompt `promptID`, stamped `at`: the `Stop` it refused is not its turn's
  /// end. Only one stamped at or after that `Stop` refused it: an earlier one, read late, refused an earlier
  /// `Stop` of the same turn.
  mutating func readingFeedback(promptID: String?, at: Date?) -> Feedback {
    guard let at else { return .none }
    if let stop = waiting, Self.isSameTurn(promptID, stop), Self.isAtOrAfter(at, stop) {
      waiting = nil
      return .droppedWaitingStop
    }
    if let stop = unconfirmed, Self.isSameTurn(promptID, stop), Self.isAtOrAfter(at, stop) {
      unconfirmed = nil
      return .passedStopWentOn
    }
    return .none
  }

  /// The waiting `Stop`, when it may wait no longer: past `confirmSeconds`, with no transcript the pane can read
  /// (no `turn_duration` can come), or with the CLI gone. It passes on unconfirmed.
  mutating func lapsed(now: Date, canReadTranscript: Bool, isExited: Bool) -> Stop? {
    guard let stop = waiting else { return nil }
    let isPast = now.timeIntervalSince(stop.signal.at) > Self.confirmSeconds
    guard isPast || !canReadTranscript || isExited else { return nil }
    waiting = nil
    unconfirmed = stop
    return stop
  }

  private mutating func takeWaiting() -> Stop? {
    defer { waiting = nil }
    return waiting
  }

  private enum Tell {
    case turnGoesOn
    case turnEnded
    case nothing
  }

  /// What `signal` says of the waiting `Stop`'s turn. The turn's own work after its `Stop` — a tool, a dialog, a
  /// compaction, a prompt or a notification with its id, a second `Stop`, a failure — says it goes on (a Stop hook
  /// refused that `Stop`). Another turn's start, a session start or end, an auto-resume says it is over. A record
  /// of another prompt stamped after the `Stop` is the next turn's; one stamped before it, an earlier turn's read
  /// late — as is a failure stamped before it, which is passed on after the `Stop`, as it was read before this
  /// wait. A hold that names no phase (an unknown signal, an idle notice, a limit report after the `Stop`) waits
  /// with it. A sub-agent's line says nothing of the pane's turn: its hooks run on whether that turn ended or not.
  /// Nor does Claude's notice of a permission prompt or a dialog: it carries no agent id, and with a `Stop`
  /// waiting no tool call of the pane's own is pending, so it is a sub-agent's prompt (review-H SHOULD 2: read
  /// as the turn's own it dropped the `Stop`, and the lead's turn end was never applied).
  private static func tell(_ signal: AgentSignal, promptID: String?, source: PanePrompt.Source, about stop: Stop) -> Tell {
    let isAfter = isAtOrAfter(signal.at, stop)
    switch signal.kind {
    case .turnEnded(let end):
      return isSameTurn(end.promptID ?? promptID, stop) ? .turnGoesOn : .turnEnded
    case .promptSubmitted(let id, _), .automaticPrompt(let id):
      return id != nil && id == stop.promptID ? .turnGoesOn : .turnEnded
    case .automaticPromptRecorded(let id):
      return id == stop.promptID || !isAfter ? .nothing : .turnEnded
    case .teammateTurnRecorded(let id):
      // A teammate's notice or message: Claude runs it under the running prompt's id with no hook (V1n delta 5), so
      // that `Stop`'s turn goes on into it. Read late, it is an earlier turn's; another prompt's, the next turn's.
      guard isAfter else { return .nothing }
      return isSameTurn(id, stop) ? .turnGoesOn : .turnEnded
    case .promptRecorded:
      return promptID == stop.promptID || !isAfter ? .nothing : .turnEnded
    case .toolStarted, .toolFinished, .permissionRequested, .compactionStarted, .compactionFinished:
      return isSameTurn(promptID, stop) ? .turnGoesOn : .turnEnded
    case .turnFailed:
      if source == .hook { return isSameTurn(promptID, stop) ? .turnGoesOn : .turnEnded }
      return isAfter ? .turnGoesOn : .turnEnded
    case .limitReported:
      return isAfter ? .nothing : .turnEnded
    case .sessionStarted(let start):
      return start == .compact ? .turnGoesOn : .turnEnded
    case .sessionEnded, .notice(.autoResume(.fired)):
      return .turnEnded
    case .notice, .unrecognized, .promptAbsorbed, .midTurnPrompt, .goalCommand, .turnStarted, .turnAborted, .subAgent,
      .screenDialogShown, .screenDialogGone:
      return .nothing
    }
  }

  /// A stamp at or after `stop`'s, within `stampSlack`.
  private static func isAtOrAfter(_ at: Date, _ stop: Stop) -> Bool {
    at >= stop.signal.at.addingTimeInterval(-stampSlack)
  }

  /// A signal of the waiting `Stop`'s turn: the same prompt id, or one side names none.
  private static func isSameTurn(_ promptID: String?, _ stop: Stop) -> Bool {
    guard let promptID, let own = stop.promptID else { return true }
    return promptID == own
  }
}
