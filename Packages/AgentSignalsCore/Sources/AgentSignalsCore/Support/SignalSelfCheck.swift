import Foundation
import SessionAllocation

/// The no-spend self-check of one generation's own signals (§3.11, A17, S1 #9). It watches the session's hook names
/// and fields, the status-line shape, transcript or rollout record types, and says whether they still match what
/// C0 and the re-checks saw. Since Chase's 2026-10-23 ruling it no longer only informs: a `.failed` result — positive
/// evidence that the CLI changed what Corc reads — holds every write on that pane (`AgentPaneSignals.writeGate`),
/// and a reading is exact only once the check saw what an exact reading rests on, with no finding
/// (`exactReadCaveat`). A Claude pane's `.pending` holds nothing: the verdict's own live rules still apply. A Codex pane's
/// holds once a turn was seen or its one first write went (`AgentPaneSignals.writeGate`, A4): unknown rollout types parse
/// to `.other` with no note, so what a renamed record leaves unseen must hold.
public struct SignalSelfCheck: Sendable, Equatable {
  public let provider: Provider
  public let expectsStatusLine: Bool
  private var seen: Set<Requirement> = []
  private var findings: [String] = []
  /// What the check saw that Corc works around, each once, oldest first: no finding, so it holds nothing and never fails the check (lane-mark10 item 5). A Claude tool line with no
  /// `tool_use_id` pairs by count.
  public private(set) var notes: [String] = []
  /// This generation's rollouts have said something of a turn.
  public private(set) var hasSeenCodexTurn = false

  enum Requirement: String, Sendable, CaseIterable {
    case sessionStart = "a SessionStart hook"
    case promptSubmit = "a UserPromptSubmit hook"
    case stop = "a Stop hook"
    case statusLine = "a status-line update with a window"
    /// Claude's `current_usage` counts (`StatusLineSample.contextTokens`): the full-context rule reads them, and the
    /// helper's own field check doesn't cover them.
    case statusLineTokens = "a status-line update with its token counts"
    case turnDuration = "a transcript turn end"
    case usage = "a transcript usage sample"
    case codexTurnStarted = "a Codex turn start"
    case codexTurnCompleted = "a Codex turn end"
    /// Any count: the record still reads by its name. A limit hit on a session's first turn writes its only count with a null
    /// `info` (CX5's fixtures, sessions G, F, R), and that pane must still take its limit's "continue".
    case codexTokenCount = "a Codex token count"
    /// What a reading rests on (`exactReadRequirements`). A count whose `info` lacks a field Corc reads is a finding.
    case codexTokenWindow = "a Codex token count with a window"
  }

  public init(provider: Provider, expectsStatusLine: Bool = true) {
    self.provider = provider
    self.expectsStatusLine = expectsStatusLine
  }

  public func observing(_ hook: ClaudeHookEvent) -> SignalSelfCheck {
    var next = self
    switch hook.kind {
    case .unknown(let name): next.note("Claude sent a hook event Corc does not know: \(name).")
    case .unreadable: next.note("Corc could not read Claude's \(hook.name) hook data.")
    // Only the pane's own hooks count as seen: a line with an agent id is a sub-agent's.
    case .sessionStart where hook.agentID == nil: next.seen.insert(.sessionStart)
    case .userPromptSubmit where hook.agentID == nil, .automaticPromptSubmit where hook.agentID == nil:
      next.seen.insert(.promptSubmit)
    case .stop where hook.agentID == nil: next.seen.insert(.stop)
    default: break
    }
    for field in hook.missingFields {
      next.note("Claude's \(hook.name) hook data has no \(field).")
    }
    if Self.pairedEvents.contains(hook.name), hook.toolUseID == nil, !next.notes.contains(Self.noToolUseIDNote) { next.notes.append(Self.noToolUseIDNote) }
    return next
  }

  /// Claude's tool-call lines, which pair by their `tool_use_id`.
  static let pairedEvents: Set<String> = ["PreToolUse", "PostToolUse"]
  /// The note a tool line with no `tool_use_id` leaves: its call pairs by count, as an older helper's lines do, and a call still open runs to its turn's end.
  public static let noToolUseIDNote = "Claude's tool-call hook data had no tool_use_id: Corc pairs its tool calls by count."

  public func observing(_ sample: StatusLineSample) -> SignalSelfCheck {
    var next = self
    if sample.isUnreadable { next.note("Corc could not read Claude's status-line data.") }
    for field in sample.missingFields {
      next.note("Claude's status-line data has no \(field).")
    }
    if sample.windowTokens != nil { next.seen.insert(.statusLine) }
    if sample.contextTokens != nil { next.seen.insert(.statusLineTokens) }
    return next
  }

  public func observing(_ record: ClaudeTranscriptRecord) -> SignalSelfCheck {
    var next = self
    switch record {
    case .turnDuration: next.seen.insert(.turnDuration)
    case .assistant(let assistant) where assistant.usage != nil: next.seen.insert(.usage)
    case .malformed(let reason): next.note("Claude's transcript: \(reason)")
    default: break
    }
    return next
  }

  public func observing(_ line: CodexRolloutLine) -> SignalSelfCheck {
    var next = self
    switch line.record {
    case .turnStarted: next.seen.insert(.codexTurnStarted)
    case .turnCompleted: next.seen.insert(.codexTurnCompleted)
    case .tokenCount(let count):
      next.seen.insert(.codexTokenCount)
      if count.windowTokens != nil, count.lastTotalTokens != nil { next.seen.insert(.codexTokenWindow) }
    case .malformed(let reason): next.note("Codex's rollout: \(reason)")
    default: break
    }
    if line.record.saysATurnRan { next.hasSeenCodexTurn = true }
    for missing in line.missingFields {
      next.note("Codex's \(missing.record) record has no \(missing.field).")
    }
    return next
  }

  /// What a rollout's turn records broke of their shape (`CodexTurnShape`).
  func noting(_ finding: String) -> SignalSelfCheck {
    var next = self
    next.note(finding)
    return next
  }

  public var result: SelfCheckResult {
    guard findings.isEmpty else { return .failed(findings) }
    let waiting = required.filter { !seen.contains($0) }.map(\.rawValue)
    return waiting.isEmpty ? .passed : .pending(waiting)
  }

  /// What an exact reading rests on (lane-anyver, corc's P4 (b)), the turn end first. Claude: the main chain's `Stop`
  /// (the clean turn end the full-context rule counts from), a status line with its window (the helper checks its
  /// percent's field), and one with its token counts. Not the whole `.passed`: it also waits for a transcript
  /// `turn_duration`, which Claude skips while a teammate lives (2.1.296): a team lead would read `~` all session.
  /// Codex (CX6): a turn's end and a token count with its window, which is what the reading is.
  private var exactReadRequirements: [Requirement] {
    switch provider {
    case .claude: [.stop, .statusLine, .statusLineTokens]
    case .codex: [.codexTurnCompleted, .codexTokenWindow]
    }
  }

  /// Why a reading of this generation can't be exact; nil once the check saw every `exactReadRequirements` item with no
  /// finding. A finding wins, and stays for the generation. Once the turn end came, the caveat names what is still
  /// missing (review-anyver LOW-3).
  public var exactReadCaveat: ContextReading.Caveat? {
    guard findings.isEmpty else { return .signalsChanged }
    let requirements = exactReadRequirements
    let missing = requirements.filter { !seen.contains($0) }
    guard !missing.isEmpty else { return nil }
    guard seen.contains(requirements[0]) else { return .signalsUnconfirmed(waitingFor: nil) }
    return .signalsUnconfirmed(waitingFor: missing.map(\.rawValue).joined(separator: " and "))
  }

  private var required: [Requirement] {
    switch provider {
    case .claude:
      [.sessionStart, .promptSubmit, .stop, .turnDuration, .usage] + (expectsStatusLine ? [.statusLine] : [])
    case .codex:
      [.codexTurnStarted, .codexTurnCompleted, .codexTokenCount]
    }
  }

  private mutating func note(_ finding: String) {
    if !findings.contains(finding) { findings.append(finding) }
  }
}

/// The shape of one rollout's turn records as Corc reads them live (A4, CX6). Unknown types parse to `.other` with no note, so
/// a renamed `task_started` shows only here: its turn's token counts come with no turn open, and from the second turn its
/// ends close nothing. Kept per file, with the rest of what a file has said (`AgentPaneSignals.RolloutRead`): a thread left
/// with its turn open says nothing of the next one, and a file read from the middle of a turn starts with an end. CX1 saw
/// neither on 28 real and stand-in rollouts. It counts open turns, so a turn inside another, which Codex doesn't write today,
/// would raise nothing.
struct CodexTurnShape: Sendable, Equatable {
  static let closesNothing = "Codex wrote a turn end that closes no open turn."
  static let countOutsideATurn = "Codex wrote a token count outside an open turn."
  static let limitEndWithNoError = "Codex wrote a turn end with no reply and no error at a full usage limit."

  /// A turn end that reads clean, with no reply, in a turn whose newest count shows a full window: a limit hit whose `error` key
  /// moved. A clean end legally has no `error`, so the missing-field rule can't see that, and 0.164 leaves
  /// `rate_limit_reached_type` null: it would read as at the prompt, and Corc would type into a limit screen (review-cx6 F1). On
  /// the cx1, cx5 and c0b2 fixtures no clean end has a full window, every error row has, and a `/compact`'s null reply has none.
  static func isUnnamedLimitEnd(_ completion: CodexTurnCompletion, limits: CodexRateLimits?) -> Bool {
    completion.error == nil && completion.lastAgentMessage == nil && limits?.blockingWindow != nil
  }

  private var openTurns = 0
  private var hasHadTurn = false

  /// The turns this file has opened and not closed.
  var openTurnCount: Int { openTurns }

  /// The next shape, and what `record` broke of it. Only a count with its window speaks. A count with a null `info` comes inside
  /// a turn too (CX5's limit sessions), but it is no reading, and a permanent stop at a limit hit is the wrong trade.
  func observing(_ record: CodexRolloutRecord) -> (shape: CodexTurnShape, finding: String?) {
    var next = self
    var finding: String?
    switch record {
    case .turnStarted:
      next.openTurns += 1
      next.hasHadTurn = true
    case .turnCompleted, .turnAborted:
      if openTurns == 0, hasHadTurn { finding = Self.closesNothing }
      next.openTurns = max(openTurns - 1, 0)
      next.hasHadTurn = true
    case .tokenCount(let count) where count.windowTokens != nil:
      if openTurns == 0 { finding = Self.countOutsideATurn }
    default:
      break
    }
    return (next, finding)
  }
}

public enum SelfCheckResult: Sendable, Equatable {
  /// Not enough seen yet; lists what is still to come.
  case pending([String])
  case passed
  /// Something no longer matches; lists what, in plain words.
  case failed([String])
}
