import Foundation
import SessionAllocation

/// One finished Claude turn, assembled from the transcript (S1 #2, A4). Emitted only at the turn's
/// `turn_duration` record: C0 saw the final assistant record land 0.08–0.10 s after `Stop` and
/// `turn_duration` 0.2–0.5 s after it, so reading at `Stop` time would miss the reply.
public struct ClaudeTurn: Sendable, Equatable {
  public let promptID: String?
  /// The prompt record that started the turn — a turn Claude started itself has one too (V1h V2, V1j);
  /// nil when no user record opened it.
  public let prompt: ClaudeUserPrompt?
  /// The final reply: the text of every record that belongs to the turn's last assistant message
  /// (one message can span several records).
  public let finalText: String
  /// Every assistant text of the turn, in order. Handoff markers can span records (advisory 6).
  public let turnText: String
  /// The newest usage sample of the turn.
  public let lastUsage: ClaudeUsage?
  public let endedAt: Date?
  /// How many prompts the turn took in while it ran (`queued_command`, V1i N(b)): its final reply may
  /// answer one of them, not the prompt that started it.
  public let absorbedInputs: Int
}

/// Folds transcript records into turns. A value type: `adding` returns the next assembler. A prompt
/// that never reaches `turn_duration` (an interrupted or killed turn) is dropped when the next prompt
/// starts; no turn is emitted for it.
public struct ClaudeTurnAssembler: Sendable, Equatable {
  private var pending: Pending?

  public init() {
    pending = nil
  }

  public func adding(_ record: ClaudeTranscriptRecord) -> (assembler: ClaudeTurnAssembler, turn: ClaudeTurn?) {
    var next = self
    switch record {
    case .userPrompt(let prompt), .teammateMessage(let prompt):
      next.pending = Pending(prompt: prompt)
    case .assistant(let assistant):
      var turn = next.pending ?? Pending(prompt: nil)
      turn.records.append(assistant)
      next.pending = turn
    case .queuedCommand:
      var turn = next.pending ?? Pending(prompt: nil)
      turn.absorbedInputs += 1
      next.pending = turn
    case .turnDuration(let at):
      guard let turn = next.pending else { return (next, nil) }
      next.pending = nil
      return (next, turn.finished(at: at))
    case .toolResult, .apiError, .compactBoundary, .compactSummary, .sidechain, .personCommand, .stopHookFeedback,
      .other, .malformed:
      break
    }
    return (next, nil)
  }

  private struct Pending: Sendable, Equatable {
    let prompt: ClaudeUserPrompt?
    var records: [ClaudeAssistantRecord] = []
    var absorbedInputs = 0

    func finished(at: Date?) -> ClaudeTurn {
      let lastID = records.last?.messageID
      let finalRecords = lastID.map { id in records.filter { $0.messageID == id } } ?? records.suffix(1)
      return ClaudeTurn(
        promptID: prompt?.promptID, prompt: prompt,
        finalText: finalRecords.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n"),
        turnText: records.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n"),
        lastUsage: records.last(where: { $0.usage != nil })?.usage, endedAt: at, absorbedInputs: absorbedInputs)
    }
  }
}

extension ClaudeTranscriptRecord {
  /// The lifecycle facts a transcript adds to the hooks: the prompt record (delivery confirmation,
  /// A11), a limit's window and reset time, and a main-chain "Prompt is too long" failure (either it
  /// or the `StopFailure` suffices, final #1). Turn start and end come from the hooks, not from here —
  /// but a turn Claude started itself (a background task's completion, a cron fire, an auto-continuation)
  /// has a record of its own, never a prompt, which stands in for its `UserPromptSubmit` when that line was
  /// lost (review-cl1b LOW-2) or looked typed (V1j delta 1), and a prompt folded into the running turn says
  /// so (V1i N(b)). Sidechain records never reach this: the parser skips them.
  public func signal(generation: UInt64, subscription: Subscription, receivedAt: Date) -> AgentSignal? {
    switch self {
    case .userPrompt(let prompt):
      guard prompt.isClaudeStarted else {
        return AgentSignal(generation: generation, at: prompt.at ?? receivedAt, kind: .promptRecorded(markers: prompt.markers))
      }
      // With no time of its own it can't be placed: read after its turn's `Stop`, the drain's time would
      // reopen that turn (review-cl1b LOW-a). It stands in for nothing then.
      guard let at = prompt.at else { return nil }
      return AgentSignal(generation: generation, at: at, kind: .automaticPromptRecorded(promptID: prompt.promptID))
    case .teammateMessage(let prompt):
      // A lead turn Claude started for a teammate, with no hook (V1n delta 5). With no time of its own it can't be
      // placed: the report hold's bound covers it (`AgentInputStateMachine.reportWaitSeconds`).
      guard let at = prompt.at else { return nil }
      return AgentSignal(generation: generation, at: at, kind: .teammateTurnRecorded(promptID: prompt.promptID))
    case .queuedCommand(let command):
      // With no time of its own it is stamped when it was read, and says so: nothing that goes by time takes it.
      return AgentSignal(
        generation: generation, at: command.at ?? receivedAt,
        kind: .promptAbsorbed(isAutomatic: command.isClaudeStarted, isStamped: command.at != nil))
    case .apiError(let error):
      let at = error.at ?? receivedAt
      switch error.kind {
      case .usageLimit(let window, let resetsAt):
        let hit = UsageLimitHit(subscription: subscription, window: window, resetsAt: resetsAt, observedAt: at)
        return AgentSignal(generation: generation, at: at, kind: .limitReported(hit))
      case .contextExhausted(let exhaustion):
        return AgentSignal(
          generation: generation, at: at,
          kind: .turnFailed(TurnFailure(error: error.error ?? "invalid_request", kind: .contextExhausted(exhaustion))))
      case .other:
        return nil
      }
    default:
      return nil
    }
  }
}

extension ClaudeTranscriptParser {
  /// The newest main-chain usage sample, read backward from the file end (resume, advisory 2).
  /// API-error records carry all-zero usage and are skipped.
  public static func lastUsage(
    inFileAt path: String, chunkBytes: Int = JSONLReverseScanner.defaultChunkBytes,
    maxScanBytes: Int = JSONLReverseScanner.defaultMaxScanBytes
  ) -> JSONLReverseScanner.Outcome<ClaudeAssistantRecord> {
    JSONLReverseScanner.lastMatch(inFileAt: path, chunkBytes: chunkBytes, maxScanBytes: maxScanBytes) { line in
      guard case .assistant(let record) = parse(line: line), record.usage != nil else { return nil }
      return record
    }
  }
}
