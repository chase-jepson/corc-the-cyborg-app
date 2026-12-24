import AgentSignalsCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SessionRotation

/// A snapshot run's stand-in for agent cells' automation, so `Scripts/snapshot.sh` can show F1's slots
/// with no agent running: fixed readings, banners, badges and menu items, keyed by the fixture pane's
/// label. The spec picks it with the `commandos.snapshot.automation` default (`sample`); without it, and
/// always outside a snapshot run, it is nil and the cells read the live services. The words still come
/// from the real rules (`ContextMeterText`, the board's banner shapes, and `RotationBanners` for the
/// pending rotation, so its words follow the rotation rulings).
@MainActor
struct FakePaneAutomation {
  static let defaultsKey = "commandos.snapshot.automation"

  /// The run's fake, decided once; nil on a normal launch.
  static let snapshot: FakePaneAutomation? = {
    guard SnapshotMode.isActive, AppDefaults.store.string(forKey: defaultsKey) == "sample" else { return nil }
    return FakePaneAutomation(now: Date())
  }()

  struct Sample {
    let reading: ContextReading
    let takeovers: Int
    let badges: [PaneAutomationBadge]
    let banner: PaneAutomationBanner?
  }

  let now: Date
  private let samples: [String: Sample]

  init(now: Date) {
    self.now = now
    samples = Self.samples(now: now)
  }

  func sample(label: String) -> Sample? {
    samples[label]
  }

  /// Rotation is F3's and not built yet: its items are off with the seam's reason, as live.
  static var menuEntries: [PaneMenuEntry] {
    let off: String? = if case .unavailable(let reason) = AutomationAvailability.notBuiltYet { reason } else { nil }
    return [
      PaneMenuEntry(.rotateNow, unavailableReason: off), PaneMenuEntry(.rotateTo, unavailableReason: off),
      PaneMenuEntry(.showHandoff, unavailableReason: off), PaneMenuEntry(.history), PaneMenuEntry(.rotationOptOut),
    ]
  }

  /// Labels the snapshot spec's agent panes use (docs/qa/snapshot-harness.md). The Codex sample reads before its
  /// self-check saw a turn end, so its chip shows `~` (review-f1 B7).
  private static func samples(now: Date) -> [String: Sample] {
    func reading(
      _ provider: Provider, _ label: ContextReading.Label, percent: Int?, window: Int?, minutesAgo: Double,
      source: ContextReading.Source, caveats: [ContextReading.Caveat] = [], reason: String
    ) -> ContextReading {
      ContextReading(
        provider: provider, generation: 1, label: label, usedPercent: percent,
        usedTokens: percent.flatMap { percent in window.map { $0 * percent / 100 } }, windowTokens: window,
        observedAt: now.addingTimeInterval(-minutesAgo * 60), source: source, caveats: caveats, reason: reason)
    }
    return [
      "claude·personal·opus": Sample(
        reading: reading(
          .claude, .exact, percent: 42, window: 1_000_000, minutesAgo: 0.3, source: .claudeStatusLine,
          reason: "From Claude's status line."),
        takeovers: 2, badges: [], banner: nil),
      "claude·personal·opus 2": Sample(
        reading: reading(
          .claude, .exact, percent: 72, window: 1_000_000, minutesAgo: 0.2, source: .claudeStatusLine,
          reason: "From Claude's status line."),
        takeovers: 0, badges: [], banner: pendingRotation(percent: 72, notBefore: now.addingTimeInterval(120))),
      "codex·personal·sol": Sample(
        reading: reading(
          .codex, .stale, percent: 38, window: 258_400, minutesAgo: 12.5, source: .codexTokenCount,
          caveats: [.signalsUnconfirmed(waitingFor: nil)],
          reason: "No new reading for 12 min while the agent works."),
        takeovers: 0,
        badges: [PaneAutomationBadge(source: .messages, text: "✉ 1", help: "1 message waits: agent is working")],
        banner: PaneAutomationBanner(
          source: .limit, text: "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.",
          detail: PaneAutomationBannerDetail(.limit(account: "Codex", window: .weekly, next: .resets, handOffTo: "Claude")),
          tone: .warning,
          buttons: [
            AutomationBannerButton("Hand Off to Claude Now", action: .handOffNow),
            AutomationBannerButton("Do Nothing", action: .dismiss),
          ])),
      "claude·personal·sonnet": Sample(
        reading: ContextReading(
          provider: .claude, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil,
          observedAt: nil, source: .none, reason: "No reading until the first turn ends."),
        takeovers: 0, badges: [],
        banner: contractChanged),
    ]
  }

  /// A Claude pane whose own self-check found a change (lane-anyver P5): the live banner (`PausedVersionBanner`), its
  /// words and no button.
  private static let contractChanged = PausedVersionBanner.banner(
    notice: PausedVersionNotice(
      .paused(.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no background_tasks."])),
      provider: .claude),
    needsRelaunch: false)

  /// A rotation pending at the next pause, after its notice: the live banner's own words and buttons
  /// (Rotate Now, Not Now), as `RotationService` shows them.
  private static func pendingRotation(percent: Int, notBefore: Date) -> PaneAutomationBanner? {
    RotationBanners.display(
      RotationStatus(phase: .pending, reason: .context, wait: .notice(until: notBefore)),
      facts: RotationBannerFacts(percent: percent, mode: .automatic),
      time: { $0.formatted(date: .omitted, time: .shortened) }
    ).banner
  }
}
