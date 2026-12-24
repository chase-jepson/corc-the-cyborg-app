import Foundation

/// Which Claude turn each prompt signal of a pane belongs to, by prompt id. Claude gives a turn ONE prompt
/// id (V1j delta 2, on 2.1.295 and 2.1.296): the `UserPromptSubmit` that starts the turn gets a fresh one; a
/// `UserPromptSubmit` that comes while it runs — a prompt typed while busy, a background task's notification
/// (V1i N(b)) — carries the running turn's id, and so does the turn's `Stop`. The transcript user record of
/// the turn's own prompt has that id too; a prompt folded in mid-turn has none of its own (a
/// `queued_command`). A value type, fed in arrival order by `AgentPaneSignals`.
struct ClaudePromptTurns: Sendable, Equatable {
  /// What a prompt signal is.
  enum Reading: Sendable, Equatable {
    /// Apply it: a turn start, or any signal that is no prompt of a known turn.
    case apply(AgentSignal)
    /// A prompt that came while its turn ran: apply this `midTurnPrompt` instead.
    case midTurn(AgentSignal)
    /// The second report of a turn start already applied — its hook line after its transcript record, or the
    /// record after the line — or a duplicate: nothing to apply.
    case secondReport
    /// The transcript record of a prompt whose hook line looked typed says Claude started its turn (a cron
    /// or `/loop` fire, an auto-continuation; V1j delta 1). `startedAt`: when that line started it.
    /// `isOpen`: that turn still runs.
    case startedByClaude(AgentSignal, startedAt: Date, isOpen: Bool)
  }

  private struct Started: Sendable, Equatable {
    let id: String
    /// When its turn start was applied: its hook line's time, or its record's.
    let at: Date
    /// When the hook read it as a turn Claude started on its own; nil for a typed reading or a record.
    var automaticAt: Date?
    /// Its `UserPromptSubmit` line was read: another with its id came mid-turn.
    var isHookSeen: Bool
    /// The hook read a typed prompt, and no record has said otherwise yet.
    var isTypedReading: Bool
  }

  private struct OpenTurn: Sendable, Equatable {
    let id: String
    let at: Date
  }

  private var started: [Started] = []
  /// The turn running now, by its prompt id; nil between turns, or when its start had no id.
  private var open: OpenTurn?

  /// Reads `signal`, noting every turn start it applies.
  mutating func reading(_ signal: AgentSignal) -> Reading {
    switch signal.kind {
    case .promptSubmitted(let id?, let markers):
      return readingHook(id: id, at: signal.at, isAutomatic: false) {
        signal.with(kind: .midTurnPrompt(promptID: id, markers: markers, isAutomatic: false))
      } ?? .apply(signal)
    case .automaticPrompt(let id?):
      return readingHook(id: id, at: signal.at, isAutomatic: true) {
        signal.with(kind: .midTurnPrompt(promptID: id, markers: [], isAutomatic: true))
      } ?? .apply(signal)
    case .automaticPromptRecorded(let id):
      // A record with no prompt id can't be matched to a hook line: it never counts (review-cl1b LOW-2).
      guard let id else { return .secondReport }
      guard let index = started.lastIndex(where: { $0.id == id }) else {
        note(id, at: signal.at, automaticAt: nil, isHookSeen: false, isTypedReading: false)
        return .apply(signal)
      }
      guard started[index].isTypedReading else { return .secondReport }
      started[index].isTypedReading = false
      return .startedByClaude(signal, startedAt: started[index].at, isOpen: open?.id == id)
    default:
      return .apply(signal)
    }
  }

  /// A `UserPromptSubmit` with prompt id `id`: nil for a turn start (noted), else what it is. One whose id
  /// already started a turn by its hook line came while that turn ran; one that started by its record only
  /// is that turn's own line, read second. A line with a started id whose turn is over starts a turn
  /// again when it looks typed (fail closed: the pane holds), and is a duplicate when it is Claude's.
  private mutating func readingHook(id: String, at: Date, isAutomatic: Bool, midTurn: () -> AgentSignal) -> Reading? {
    if let index = started.lastIndex(where: { $0.id == id }) {
      if !started[index].isHookSeen {
        started[index].isHookSeen = true
        return .secondReport
      }
      if open?.id == id { return .midTurn(midTurn()) }
      if isAutomatic { return .secondReport }
    }
    note(id, at: at, automaticAt: isAutomatic ? at : nil, isHookSeen: true, isTypedReading: !isAutomatic)
    return nil
  }

  /// A turn start. A hook line's turn is the open one now; a record's only when no turn that started after
  /// it runs (a record read late, the next prompt's line read first).
  private mutating func note(_ id: String, at: Date, automaticAt: Date?, isHookSeen: Bool, isTypedReading: Bool) {
    started.append(Started(id: id, at: at, automaticAt: automaticAt, isHookSeen: isHookSeen, isTypedReading: isTypedReading))
    if started.count > AgentPaneSignals.promptProofLimit { started.removeFirst() }
    if isHookSeen || open.map({ at >= $0.at }) ?? true { open = OpenTurn(id: id, at: at) }
  }

  /// A turn ended, failed, or the session ended or restarted. `promptID`: the id its hook line names. A turn
  /// end of another turn (its id names one) or from before the open turn started (a record read late) leaves
  /// the open turn running.
  mutating func noting(_ signal: AgentSignal, promptID: String?) {
    guard let current = open else { return }
    switch signal.kind {
    case .turnEnded(let end):
      guard (end.promptID ?? promptID).map({ $0 == current.id }) ?? true, signal.at >= current.at else { return }
    case .turnFailed:
      guard promptID.map({ $0 == current.id }) ?? true, signal.at >= current.at else { return }
    case .sessionEnded:
      break
    case .sessionStarted(let source):
      guard source != .compact else { return }
    default:
      return
    }
    open = nil
  }

  /// When the hook read prompt `id` as a turn Claude started on its own — a whole `<task-notification>` —
  /// while no record has said otherwise; nil else.
  func automaticStart(of id: String) -> Date? {
    started.last { $0.id == id }?.automaticAt
  }

  /// Prompt `id`'s record says a person typed it: the hook's reading of it as Claude's is over. Once per prompt.
  mutating func notingPersonTyped(_ id: String) {
    guard let index = started.lastIndex(where: { $0.id == id }) else { return }
    started[index].automaticAt = nil
  }
}
