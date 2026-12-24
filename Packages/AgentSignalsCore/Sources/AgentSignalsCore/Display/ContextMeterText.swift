import Foundation
import SessionAllocation

/// What the context meter says for one reading (core-three §4 "Header", §3.3 labels, F1 #1): the chip in
/// an agent cell's header and the Agents list, its hover text, and its VoiceOver label. The chip is
/// `42%` (exact), `~42%` (estimated: after a compaction, or a reading its
/// pane's self-check can't vouch for yet), grey `42% · 12 min` (stale; `~42% · 12 min` when it was an estimate), or a
/// grey `—` (unavailable). The hover names the source and the sample's own window, or says why there is no number.
/// The three say the same thing (review-f1 B6): an estimate is "about" in the hover and to VoiceOver, and a caveat
/// is named in both, stale or not. Pure: the age is counted from `now`, so a view passes its own clock.
public struct ContextMeterText: Sendable, Equatable {
  public enum Tone: Sendable, Equatable {
    case normal
    /// Grey: a stale number, or none.
    case muted
  }

  public let chip: String
  public let help: String
  public let accessibilityLabel: String
  public let tone: Tone

  public init(reading: ContextReading, now: Date) {
    let source = Self.sourceText(reading)
    switch (reading.label, reading.usedPercent) {
    case (.exact, let percent?):
      chip = "\(percent)%"
      tone = .normal
      help = Self.joined("Context: \(percent)% used.", source)
      accessibilityLabel = "Context: \(percent)% used"
    case (.estimated, let percent?):
      chip = "~\(percent)%"
      tone = .normal
      help = Self.joined("Context: about \(percent)% used.", Self.caveatNote(reading) ?? reading.reason, source)
      accessibilityLabel = Self.spoken("Context: about \(percent)% used", Self.caveatSpoken(reading))
    case (.stale, let percent?):
      let age = Self.age(of: reading, now: now)
      let isEstimate = Self.isEstimate(reading)
      let number = isEstimate ? "~\(percent)%" : "\(percent)%"
      let used = isEstimate ? "about \(percent)% used" : "\(percent)% used"
      chip = age.map { "\(number) · \($0.short)" } ?? number
      tone = .muted
      help = Self.joined(
        "Context: \(used)\(age.map { ", \($0.short) ago" } ?? "").", reading.reason, Self.caveatNote(reading),
        source)
      accessibilityLabel = Self.spoken("Context: \(used)", age?.spoken, Self.caveatSpoken(reading))
    case (_, _):
      tone = .muted
      if let tokens = reading.usedTokens {
        chip = "\(Self.tokens(tokens)) tok"
        help = Self.joined("Context: \(Self.tokens(tokens)) tokens used.", "No percent: \(reading.reason)", source)
        accessibilityLabel = "Context: \(Self.tokens(tokens)) tokens, window unknown"
      } else {
        chip = "—"
        help = Self.joined("No context reading.", reading.reason)
        accessibilityLabel = "Context: no reading"
      }
    }
  }

  /// A token count as the meter writes it: `950`, `84K`, `1M`, `1.5M`.
  public static func tokens(_ count: Int) -> String {
    let thousands = (Double(count) / 1_000).rounded()
    guard count >= 1_000 else { return "\(count)" }
    guard thousands >= 1_000 else { return "\(Int(thousands))K" }
    let millions = (Double(count) / 100_000).rounded() / 10
    return millions == millions.rounded() ? "\(Int(millions))M" : "\(millions)M"
  }

  // MARK: Parts

  /// "Source: Claude's status line; 1M window." — nil when the reading names no source.
  private static func sourceText(_ reading: ContextReading) -> String? {
    let name: String
    switch reading.source {
    case .claudeStatusLine: name = "Claude's status line"
    case .claudeCompaction: name = "Claude's compaction summary"
    case .claudeTranscript: name = "Claude's transcript"
    case .codexTokenCount: name = "Codex's token count"
    case .none: return nil
    }
    let window = reading.windowTokens.map { "; \(tokens($0)) window" } ?? ""
    return "Source: \(name)\(window)."
  }

  /// Why the number is Corc's estimate, from the first caveat that says: a pane whose self-check can't vouch for the
  /// number (yet). Nil for none.
  private static func caveatNote(_ reading: ContextReading) -> String? {
    let provider = reading.provider.displayName
    for caveat in reading.caveats {
      switch caveat {
      case .signalsUnconfirmed(waitingFor: nil):
        return "Estimate: Corc checks this session's signals at its first turn end."
      case .signalsUnconfirmed(waitingFor: let missing?):
        return "Estimate: Corc is waiting for \(missing)."
      case .signalsChanged:
        return "Estimate: this \(provider) version changed what Corc reads."
      case .provisionalParser:
        continue
      }
    }
    return nil
  }

  /// A caveat that makes the number an estimate (`caveatNote`).
  private static func hasEstimateCaveat(_ reading: ContextReading) -> Bool {
    reading.caveats.contains { $0 != .provisionalParser }
  }

  /// A stale reading keeps its `~` when it was Corc's estimate: never exact.
  private static func isEstimate(_ reading: ContextReading) -> Bool {
    reading.source == .claudeCompaction || hasEstimateCaveat(reading)
  }

  private struct Age {
    let short: String
    let spoken: String
  }

  /// How long ago the reading's sample came: minutes under an hour, then whole hours. Nil when the
  /// age in minutes does not fit an Int (B10).
  private static func age(of reading: ContextReading, now: Date) -> Age? {
    guard let observedAt = reading.observedAt,
      let minutes = CheckedNumber.wholeMinutes(max(0, now.timeIntervalSince(observedAt)))
    else { return nil }
    switch minutes {
    case 0: return Age(short: "<1 min", spoken: "less than a minute ago")
    case 1: return Age(short: "1 min", spoken: "1 minute ago")
    case 2..<60: return Age(short: "\(minutes) min", spoken: "\(minutes) minutes ago")
    default:
      let hours = minutes / 60
      return Age(short: "\(hours) h", spoken: hours == 1 ? "1 hour ago" : "\(hours) hours ago")
    }
  }

  /// ", estimate" to VoiceOver for a self-check's caveat; nil for none.
  private static func caveatSpoken(_ reading: ContextReading) -> String? {
    for caveat in reading.caveats {
      switch caveat {
      case .signalsUnconfirmed, .signalsChanged: return "estimate"
      case .provisionalParser: continue
      }
    }
    return nil
  }

  private static func joined(_ parts: String?...) -> String {
    parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
  }

  /// A VoiceOver label: `head`, then each part after a comma.
  private static func spoken(_ head: String, _ parts: String?...) -> String {
    ([head] + parts.compactMap { $0 }).joined(separator: ", ")
  }
}
