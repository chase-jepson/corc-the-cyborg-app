import AgentSignalsCore
import Foundation
import SessionAllocation

/// A pane's `.pausedVersion` banner (I1b #5, A17). While its writes are paused — a version Corc can't read, a change its
/// own self-check found, Codex off — the pause. Once the session reports a version the gate allows and its launch left the
/// writes out: a Relaunch uses it (lane-f6, `VersionRelaunch`). Nothing otherwise. When the user's Claude settings turn
/// hooks off (`ClaudeHooksCheck`, V1h delta 4), its words come first: automation is off in the pane whatever its version.
public enum PausedVersionBanner {
  public static func banner(
    notice: PausedVersionNotice?, needsRelaunch: Bool, hooksOff: String? = nil, provider: Provider = .claude, hasConversation: Bool = false
  ) -> PaneAutomationBanner? {
    if notice != nil || hooksOff != nil {
      let text = [hooksOff, notice?.text].compactMap { $0 }.joined(separator: " ")
      let paused = PaneAutomationBannerDetail(.automationPaused(notice?.pause, isHooksOff: hooksOff != nil))
      return PaneAutomationBanner(source: .pausedVersion, text: text, detail: paused, tone: .warning)
    }
    guard needsRelaunch else { return nil }
    let relaunch = PaneAutomationBannerDetail(.relaunchToUseVersion)
    return PaneAutomationBanner(source: .pausedVersion, text: VersionRelaunch.words(for: provider, hasConversation: hasConversation), detail: relaunch, tone: .info)
  }
}
