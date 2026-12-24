import Foundation
import SessionAllocation

/// How full one agent's context is (ST-8, I6, §3.3 "Context reading"). `exact` only ever comes from
/// the provider's own percent and window for this session; nothing here holds a window table.
public struct ContextReading: Sendable, Equatable {
  public enum Label: Sendable, Equatable {
    /// The provider's own percent and window from this session.
    case exact
    /// Derived by Corc: after a compaction, or a reading its
    /// pane's self-check can't vouch for yet.
    case estimated
    /// Was exact or estimated, but the agent kept working with no new sample, or the file was lost.
    case stale
    /// No number: no sample yet, no window source, or a malformed record. `reason` says which.
    case unavailable
  }

  public enum Source: Sendable, Equatable {
    case claudeStatusLine
    case claudeCompaction
    case claudeTranscript
    case codexTokenCount
    case none
  }

  /// Notes that travel with the number.
  public enum Caveat: Sendable, Equatable {
    /// This pane's self-check has not yet seen what an exact reading rests on (`SignalSelfCheck.exactReadCaveat`). The
    /// reading is never `exact`.
    /// `waitingFor`: what it still waits for once the session's first turn has ended (review-anyver LOW-3); nil before.
    case signalsUnconfirmed(waitingFor: String?)
    /// This pane's self-check found a change in what Corc reads. The reading is never `exact`.
    case signalsChanged
    /// The reading rests on a Codex record no live run has shown yet (a compaction, C0b delta 10). A
    /// label on the data only: such a reading is unavailable, and its hover gives its reason.
    case provisionalParser
  }

  public let provider: Provider
  /// The generation whose sample this is (status-line readings); nil when the source names none.
  public let generation: UInt64?
  public let label: Label
  /// Percent used, 0–100, as the provider counts it. Nil when unavailable.
  public let usedPercent: Int?
  public let usedTokens: Int?
  /// The window of the sample this reading came from.
  public let windowTokens: Int?
  public let observedAt: Date?
  public let source: Source
  public let caveats: [Caveat]
  /// Plain words: where the number comes from, or why there is none.
  public let reason: String

  public init(
    provider: Provider, generation: UInt64? = nil, label: Label, usedPercent: Int?, usedTokens: Int?,
    windowTokens: Int?, observedAt: Date?, source: Source, caveats: [Caveat] = [], reason: String
  ) {
    self.provider = provider
    self.generation = generation
    self.label = label
    self.usedPercent = usedPercent
    self.usedTokens = usedTokens
    self.windowTokens = windowTokens
    self.observedAt = observedAt
    self.source = source
    self.caveats = caveats
    self.reason = reason
  }

  static func unavailable(_ provider: Provider, reason: String, tokens: Int? = nil, at: Date? = nil,
                          source: Source = .none, caveats: [Caveat] = []) -> ContextReading {
    ContextReading(
      provider: provider, label: .unavailable, usedPercent: nil, usedTokens: tokens, windowTokens: nil,
      observedAt: at, source: source, caveats: caveats, reason: reason)
  }

  /// This reading with `caveat` noted: an exact one becomes Corc's estimate, the same number. Any other label
  /// keeps its own; the caveat travels with it (a stale reading keeps its `~`, `ContextMeterText`).
  public func noting(_ caveat: Caveat) -> ContextReading {
    ContextReading(
      provider: provider, generation: generation, label: label == .exact ? .estimated : label, usedPercent: usedPercent,
      usedTokens: usedTokens, windowTokens: windowTokens, observedAt: observedAt, source: source,
      caveats: caveats + [caveat], reason: reason)
  }

  /// Codex compacted, and its size shows only with the next turn's count (`ContextReadingFold`): the session has a size, and this reading can't say it yet. Not the
  /// same as a session with no reading at all (CX8's review, F2).
  public var isCompactedWithNoNumberYet: Bool {
    provider == .codex && label == .unavailable && caveats.contains(.provisionalParser)
  }

  /// The used tokens meet or pass the window (by tokens when both are known, else by percent). Tokens at
  /// or past the window count only when the percent agrees (at least `fullPercentFloor`): a hand-edited
  /// spool line with tokens = window and a low percent never reads as a full context (corc4's ruling).
  public var meetsWindow: Bool {
    if let used = usedTokens, let window = windowTokens {
      return used >= window && (usedPercent.map { $0 >= Self.fullPercentFloor } ?? true)
    }
    return (usedPercent ?? 0) >= 100
  }

  /// The least percent that agrees with tokens at or past the window.
  public static let fullPercentFloor = 95

  /// A reading older than this while the agent works is stale (§3.3).
  public static let staleAfter: TimeInterval = 5 * 60

  /// This reading as of `now`: stale when the source file was lost, or when the agent is working and
  /// no new sample came for `staleAfter`. The number stays; the label and reason change.
  public func aged(now: Date, isWorking: Bool, isSourceLost: Bool) -> ContextReading {
    guard label == .exact || label == .estimated, let observedAt else { return self }
    let age = now.timeIntervalSince(observedAt)
    let reason: String
    if isSourceLost {
      reason = "Corc lost the session's file; this is the last reading."
    } else if isWorking, age >= Self.staleAfter {
      // A spool line's time can be any finite number: an age too long for an Int names no minutes (B10).
      reason = CheckedNumber.wholeMinutes(age).map { "No new reading for \($0) min while the agent works." }
        ?? "No new reading for a long time while the agent works."
    } else {
      return self
    }
    return ContextReading(
      provider: provider, generation: generation, label: .stale, usedPercent: usedPercent, usedTokens: usedTokens,
      windowTokens: windowTokens, observedAt: observedAt, source: source, caveats: caveats, reason: reason)
  }
}

/// Codex's own "% context left" (C0, codex-rs): a 12,000-token baseline is set aside, and
/// `left = round(100 × (W − B − max(0, T − B)) / (W − B))` with `W` the window and `T` the last
/// turn's total tokens. Corc shows `100 − left` as used, so its number matches Codex's own.
public enum CodexContextFormula {
  public static let baselineTokens = 12_000

  public static func usedPercent(windowTokens window: Int, lastTotalTokens tokens: Int) -> Int? {
    guard window > baselineTokens, tokens >= 0 else { return nil }
    let effective = Double(window - baselineTokens)
    let used = Double(max(0, tokens - baselineTokens))
    let remaining = max(0, effective - used)
    let left = min(100, max(0, (100 * remaining / effective).rounded()))
    return 100 - Int(left)
  }
}
