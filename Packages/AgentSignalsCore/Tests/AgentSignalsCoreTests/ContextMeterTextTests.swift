import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// F1 #1 — the context meter's words (core-three §4 "Header", §3.3 labels, A5): `42%` exact, `~42%`
/// estimated, grey `42% · 12 min` stale, `—` unavailable with its reason.
/// The hover text always names the source.
final class ContextMeterTextTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func reading(
    _ provider: Provider = .claude, label: ContextReading.Label, percent: Int? = 42, tokens: Int? = 420_000,
    window: Int? = 1_000_000, secondsAgo: TimeInterval? = 30, source: ContextReading.Source = .claudeStatusLine,
    caveats: [ContextReading.Caveat] = [], reason: String = "From Claude's status line."
  ) -> ContextReading {
    ContextReading(
      provider: provider, generation: 1, label: label, usedPercent: percent, usedTokens: tokens, windowTokens: window,
      observedAt: secondsAgo.map { now.addingTimeInterval(-$0) }, source: source, caveats: caveats, reason: reason)
  }

  private func meter(_ reading: ContextReading) -> ContextMeterText {
    ContextMeterText(reading: reading, now: now)
  }

  // MARK: Exact

  /// ⟲ Claude's own percent, as is; the hover names Claude's status line and the sample's window.
  func testAnExactReadingShowsThePercentAndNamesItsSource() {
    let text = meter(reading(label: .exact))
    XCTAssertEqual(text.chip, "42%")
    XCTAssertEqual(text.tone, .normal)
    XCTAssertEqual(text.help, "Context: 42% used. Source: Claude's status line; 1M window.")
    XCTAssertEqual(text.accessibilityLabel, "Context: 42% used")
  }

  /// Each reading uses the window of its own sample: 1M drops to 200K mid-session (§3.3).
  func testTheHoverUsesTheSamplesOwnWindow() {
    XCTAssertEqual(
      meter(reading(label: .exact, percent: 91, window: 200_000)).help,
      "Context: 91% used. Source: Claude's status line; 200K window.")
    XCTAssertEqual(
      meter(reading(label: .exact, window: 1_500_000)).help, "Context: 42% used. Source: Claude's status line; 1.5M window.")
  }

  /// ⟲ C0b proved Codex's token count live (delta 10): no hover of a reading that is not provisional
  /// says "Provisional" — exact, estimated, stale or tokens only.
  func testACodexReadingIsNotCalledProvisional() {
    let text = meter(
      reading(
        .codex, label: .exact, window: 258_400, source: .codexTokenCount,
        reason: "From Codex's token count (Codex's own formula)."))
    XCTAssertEqual(text.chip, "42%")
    XCTAssertEqual(text.help, "Context: 42% used. Source: Codex's token count; 258K window.")
    for label in [ContextReading.Label.exact, .estimated, .stale, .unavailable] {
      for percent in [42, nil] {
        let help = meter(
          reading(
            .codex, label: label, percent: percent, tokens: 30_000, window: 258_400, secondsAgo: 600,
            source: .codexTokenCount, caveats: [.signalsUnconfirmed(waitingFor: nil)], reason: "From Codex's token count.")
        ).help
        XCTAssertFalse(help.contains("Provisional"), "\(label) \(String(describing: percent)): \(help)")
      }
    }
  }

  // MARK: Estimated and unchecked

  /// ⟲ After a compaction the number is CommandOS's own estimate: `~`, and the hover says why.
  func testAnEstimateGetsATilde() {
    let text = meter(
      reading(
        label: .estimated, percent: 12, tokens: 120_000, source: .claudeCompaction,
        reason: "Estimated from the compaction until the next turn ends."))
    XCTAssertEqual(text.chip, "~12%")
    XCTAssertEqual(text.tone, .normal)
    XCTAssertEqual(
      text.help,
      "Context: about 12% used. Estimated from the compaction until the next turn ends. "
        + "Source: Claude's compaction summary; 1M window.")
    XCTAssertEqual(text.accessibilityLabel, "Context: about 12% used")
  }

  /// ⟲ lane-anyver P4: a Claude reading its pane's self-check can't vouch for (yet) is an estimate that says so, in
  /// the hover and to VoiceOver, and keeps its `~` once it goes stale.
  func testAReadingTheSelfCheckCantVouchForIsAnEstimateThatSaysSo() {
    let pending = meter(reading(label: .estimated, caveats: [.signalsUnconfirmed(waitingFor: nil)]))
    XCTAssertEqual(pending.chip, "~42%")
    XCTAssertEqual(
      pending.help,
      "Context: about 42% used. Estimate: Corc checks this session's signals at its first turn end. "
        + "Source: Claude's status line; 1M window.")
    XCTAssertEqual(pending.accessibilityLabel, "Context: about 42% used, estimate")
    let changed = meter(reading(label: .estimated, caveats: [.signalsChanged]))
    XCTAssertEqual(
      changed.help,
      "Context: about 42% used. Estimate: this Claude version changed what Corc reads. "
        + "Source: Claude's status line; 1M window.")
    XCTAssertEqual(changed.accessibilityLabel, "Context: about 42% used, estimate")
    let stale = meter(
      reading(label: .stale, secondsAgo: 400, caveats: [.signalsChanged], reason: "No new reading for 6 min while the agent works."))
    XCTAssertEqual(stale.chip, "~42% · 6 min")
    XCTAssertEqual(stale.accessibilityLabel, "Context: about 42% used, 6 minutes ago, estimate")
  }

  // MARK: Stale

  /// ⟲ Stale: grey, the number kept, and how old it is.
  func testAStaleReadingIsGreyWithItsAge() {
    let text = meter(
      reading(label: .stale, secondsAgo: 12 * 60 + 30, reason: "No new reading for 12 min while the agent works."))
    XCTAssertEqual(text.chip, "42% · 12 min")
    XCTAssertEqual(text.tone, .muted)
    XCTAssertEqual(
      text.help,
      "Context: 42% used, 12 min ago. No new reading for 12 min while the agent works. "
        + "Source: Claude's status line; 1M window.")
    XCTAssertEqual(text.accessibilityLabel, "Context: 42% used, 12 minutes ago")
  }

  /// ⟲ An estimate that went stale keeps its `~`: it was never exact. The hover and VoiceOver say "about"
  /// as the chip says `~` (review-f1 B6).
  func testAStaleEstimateKeepsItsTilde() {
    let text = meter(
      reading(
        label: .stale, secondsAgo: 400, source: .claudeCompaction,
        reason: "No new reading for 6 min while the agent works."))
    XCTAssertEqual(text.chip, "~42% · 6 min")
    XCTAssertEqual(
      text.help,
      "Context: about 42% used, 6 min ago. No new reading for 6 min while the agent works. "
        + "Source: Claude's compaction summary; 1M window.")
    XCTAssertEqual(text.accessibilityLabel, "Context: about 42% used, 6 minutes ago")
  }

  func testTheAgeReadsInMinutesThenHours() {
    let ages: [(TimeInterval, String, String)] = [
      (20, "<1 min", "less than a minute ago"),
      (60, "1 min", "1 minute ago"),
      (59 * 60 + 59, "59 min", "59 minutes ago"),
      (60 * 60, "1 h", "1 hour ago"),
      (3 * 60 * 60 + 50 * 60, "3 h", "3 hours ago"),
    ]
    for (seconds, chip, spoken) in ages {
      let text = meter(reading(label: .stale, secondsAgo: seconds))
      XCTAssertEqual(text.chip, "42% · \(chip)", "\(seconds) s")
      XCTAssertEqual(text.accessibilityLabel, "Context: 42% used, \(spoken)", "\(seconds) s")
    }
  }

  /// A clock that stepped back never shows a negative age.
  func testAFutureSampleReadsAsJustNow() {
    XCTAssertEqual(meter(reading(label: .stale, secondsAgo: -90)).chip, "42% · <1 min")
  }

  // MARK: Unavailable

  /// ⟲ No number: `—`, grey, and the hover gives the reason.
  func testAnUnavailableReadingShowsADashAndItsReason() {
    let text = meter(
      reading(
        .codex, label: .unavailable, percent: nil, tokens: nil, window: nil, secondsAgo: nil, source: .none,
        caveats: [.provisionalParser], reason: "No sample yet: this session's first turn has not ended."))
    XCTAssertEqual(text.chip, "—")
    XCTAssertEqual(text.tone, .muted)
    XCTAssertEqual(text.help, "No context reading. No sample yet: this session's first turn has not ended.")
    XCTAssertEqual(text.accessibilityLabel, "Context: no reading")
  }

  /// Claude with no status line: the transcript's tokens show, the fraction does not (§3.3).
  func testWithoutAWindowTheTokensShowButNoPercent() {
    let text = meter(
      reading(
        label: .unavailable, percent: nil, tokens: 84_300, window: nil, source: .claudeTranscript,
        reason: "Claude's status line is off, so the window is unknown."))
    XCTAssertEqual(text.chip, "84K tok")
    XCTAssertEqual(text.tone, .muted)
    XCTAssertEqual(
      text.help,
      "Context: 84K tokens used. No percent: Claude's status line is off, so the window is unknown. "
        + "Source: Claude's transcript.")
    XCTAssertEqual(text.accessibilityLabel, "Context: 84K tokens, window unknown")
  }

  // MARK: Token counts

  func testTokenCountsReadShort() {
    let counts: [(Int, String)] = [
      (950, "950"), (1_000, "1K"), (84_499, "84K"), (999_499, "999K"), (999_500, "1M"), (1_000_000, "1M"),
      (1_048_576, "1M"), (1_500_000, "1.5M"), (2_000_000, "2M"),
    ]
    for (tokens, text) in counts {
      XCTAssertEqual(ContextMeterText.tokens(tokens), text, "\(tokens)")
    }
  }
}
