import Foundation
import SessionAllocation

/// One input to a pane's context reading.
public enum ContextInput: Sendable, Equatable {
  case statusLine(StatusLineSample)
  /// A Claude compaction: `compact_boundary.postTokens` from the transcript, or a `PostCompact` hook
  /// (no token count).
  case claudeCompaction(postTokens: Int?, at: Date)
  case claudeTranscriptUsage(ClaudeUsage, at: Date)
  case codexTokenCount(CodexTokenCount, at: Date)
  case codexCompaction(at: Date)
  /// A Codex `task_started`: after a compaction, only a turn that starts later counts the size again.
  case codexTurnStarted(at: Date)
}

/// Folds a pane's samples into its current `ContextReading` (§3.3 tables, A5, I6, S1 #5). Each reading
/// uses the window of its own sample: the window can drop from 1M to 200K mid-session, and there is
/// no table to fall back on. A value type: `applying` returns the next fold.
public struct ContextReadingFold: Sendable, Equatable {
  public let provider: Provider
  private var statusLine: StatusLineSample?
  private var lastCountedStatusAt: Date?
  private var compaction: Compaction?
  private var transcriptUsage: ClaudeUsage?
  private var transcriptUsageAt: Date?
  private var codexCount: CodexTokenCount?
  private var codexCountAt: Date?
  /// The first Codex turn that started after the newest compaction.
  private var codexTurnAfterCompactionAt: Date?

  /// Two compaction reports this close together are one compaction.
  static let sameCompactionSeconds: TimeInterval = 60

  private struct Compaction: Sendable, Equatable {
    let at: Date
    let postTokens: Int?
  }

  public init(provider: Provider) {
    self.provider = provider
  }

  public func applying(_ input: ContextInput) -> ContextReadingFold {
    var next = self
    switch input {
    case .statusLine(let sample):
      next.statusLine = sample
      if (sample.usedPercentage ?? 0) > 0 { next.lastCountedStatusAt = sample.at }
    case .claudeCompaction(let postTokens, let at):
      // The `PostCompact` hook and the transcript's `compact_boundary` report one compaction; only
      // the transcript has the token count. Keep it whichever comes first.
      if let earlier = next.compaction, abs(earlier.at.timeIntervalSince(at)) < Self.sameCompactionSeconds {
        next.compaction = Compaction(at: max(earlier.at, at), postTokens: postTokens ?? earlier.postTokens)
      } else {
        next.compaction = Compaction(at: at, postTokens: postTokens)
      }
    case .claudeTranscriptUsage(let usage, let at):
      next.transcriptUsage = usage
      next.transcriptUsageAt = at
    case .codexTokenCount(let count, let at):
      next.codexCount = count
      next.codexCountAt = at
    case .codexCompaction(let at):
      next.compaction = Compaction(at: at, postTokens: nil)
      next.codexTurnAfterCompactionAt = nil
    case .codexTurnStarted(let at):
      if let compaction = next.compaction, at > compaction.at, next.codexTurnAfterCompactionAt == nil {
        next.codexTurnAfterCompactionAt = at
      }
    }
    return next
  }

  public var reading: ContextReading {
    switch provider {
    case .claude: claudeReading
    case .codex: codexReading
    }
  }

  // MARK: Claude

  private var claudeReading: ContextReading {
    guard let sample = statusLine else {
      guard let usage = transcriptUsage else { return .unavailable(.claude, reason: "No reading yet.") }
      return .unavailable(
        .claude, reason: "Claude's status line is off, so the window is unknown.", tokens: usage.contextTokens,
        at: transcriptUsageAt, source: .claudeTranscript)
    }
    if sample.isUnreadable { return .unavailable(.claude, reason: "Claude's status-line data could not be read.") }
    if sample.hasNegativeUsage { return .unavailable(.claude, reason: "Claude's status line gave a negative token count.") }
    guard let window = sample.windowTokens else {
      return .unavailable(.claude, reason: "Claude's status line gave no window size.")
    }
    if let compaction, lastCountedStatusAt.map({ $0 < compaction.at }) ?? true {
      // Claude's status line reads 0 % after a compaction until the next turn (C0).
      guard let post = compaction.postTokens else {
        return .unavailable(.claude, reason: "Compacted — the size shows after the next turn.")
      }
      // A negative size is no size: never a negative estimate (B10 advisory b).
      guard post >= 0, let percent = Self.percent(post, of: window) else {
        return .unavailable(.claude, reason: "Claude's compaction summary gave a size out of range.")
      }
      return ContextReading(
        provider: .claude, generation: sample.generation, label: .estimated, usedPercent: percent,
        usedTokens: post, windowTokens: window, observedAt: compaction.at, source: .claudeCompaction,
        reason: "Estimated from the compaction until the next turn ends.")
    }
    guard let used = sample.usedPercentage else {
      return .unavailable(.claude, reason: "No reading until the first turn ends.")
    }
    // A finite percent can still be too large for an Int (1e300): unavailable, never a trap (B10). Over
    // 100 is honest after a window drop (300K of 200K reads 150%), so it stands only when the tokens
    // agree; a forged 5000% with tokens far below the window is unavailable (corc4's ruling).
    guard let percent = Int(exactly: used.rounded()),
      percent <= 100 || Self.agrees(percent, tokens: sample.contextTokens, window: window)
    else {
      return .unavailable(.claude, reason: "Claude's status line gave a percent out of range.")
    }
    return ContextReading(
      provider: .claude, generation: sample.generation, label: .exact,
      usedPercent: percent,
      usedTokens: sample.contextTokens, windowTokens: window, observedAt: sample.at, source: .claudeStatusLine,
      reason: "From Claude's status line.")
  }

  // MARK: Codex

  /// The token count is live-proven (C0b delta 10); the size after a compaction is not, so that reading
  /// carries `provisionalParser`. A manual `/compact` is a turn of its own whose `token_count` comes
  /// 3 ms after its `compacted` (C0b2 delta 5): only a count from a turn that started after the compaction
  /// shows the size again, and that first count is a plain reading. An
  /// automatic compaction inside a turn (named in the binary, never seen live) would hide that turn's later
  /// counts the same way, until the next turn starts: fail safe, a `—` for one turn.
  private var codexReading: ContextReading {
    guard let count = codexCount, let at = codexCountAt else {
      // Codex writes its rollout at the first turn (C0b: no rollout before the first prompt).
      return .unavailable(.codex, reason: "No sample yet: this session's first turn has not ended.")
    }
    if compaction != nil, !(codexTurnAfterCompactionAt.map { at >= $0 } ?? false) {
      return .unavailable(
        .codex, reason: "Compacted — the size shows after the next turn.", caveats: [.provisionalParser])
    }
    guard let window = count.windowTokens, let tokens = count.lastTotalTokens,
      let used = CodexContextFormula.usedPercent(windowTokens: window, lastTotalTokens: tokens)
    else {
      return .unavailable(.codex, reason: "Codex's token count has no usable window.")
    }
    return ContextReading(
      provider: .codex, label: .exact, usedPercent: used, usedTokens: tokens,
      windowTokens: window, observedAt: at, source: .codexTokenCount,
      reason: "From Codex's token count (Codex's own formula).")
  }

  /// Within this many points of `round(100 × tokens / window)`, a percent over 100 agrees with its tokens.
  static let overFullTolerance = 1

  /// A percent over 100 agrees with Claude's own count of the tokens.
  static func agrees(_ percent: Int, tokens: Int?, window: Int) -> Bool {
    guard let tokens, let computed = Self.percent(tokens, of: window) else { return false }
    return abs(percent - computed) <= overFullTolerance
  }

  /// Claude's own rounding: `round(100 × tokens / window)`. Nil when that does not fit an Int (B10).
  static func percent(_ tokens: Int, of window: Int) -> Int? {
    Int(exactly: (100 * Double(tokens) / Double(window)).rounded())
  }
}
