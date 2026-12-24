import Foundation
import SessionAllocation

/// Failover's words (core-three §6, AP-8, PF1). The limit sentences are S4's (`LimitBanner`,
/// `PreemptiveOffer`); this file only lays them on the board and in the confirm.
public enum FailoverText {
  /// The identity change after a move to another account (I12): "Now on Codex · was claude·personal·opus 2
  /// · reason: Claude 5-hour limit."
  public static func identityBanner(nowOn: String, was: String, reason: String) -> String {
    "Now on \(nowOn) · was \(was) · reason: \(reason)."
  }

  /// PF1, before a move to the other vendor: "This sends this session's handoff — prompts, last replies and
  /// the change summary — to Codex, which runs under its own permission settings."
  public static func otherVendorConfirm(to provider: Provider) -> String {
    "This sends this session's handoff — prompts, last replies and the change summary — to \(providerName(provider)), which runs under its own permission settings."
  }

  /// Chase 11-07 ("Say why, in both"): what a banner whose Hand Off is off adds to its words — "Hand Off to Claude can't
  /// run: Open this folder once with Claude first." nil on a banner with no Hand Off, and while the pane's own move or
  /// rotation is under way (`FailoverAvailability.saysWhy`).
  public static func handOffCantRun(on banner: PaneAutomationBanner, why: String) -> String? {
    guard banner.buttons.contains(where: { $0.action == .handOffNow }), FailoverAvailability.saysWhy(why) else { return nil }
    let target: String? =
      switch banner.detail.kind {
      case .limit(_, _, _, let handOffTo, _): handOffTo
      case .nearLimit(_, _, let handOffTo): handOffTo
      default: nil
      }
    return "Hand Off to \(target ?? "another account") can't run: \(FailoverRun.reason(why))."
  }

  /// The confirm's title and its button (not in §6: lane-f5's default, pending Chase).
  public static func otherVendorConfirmTitle(to target: String) -> String { "Hand Off to \(target)?" }
  public static let otherVendorConfirmButton = "Hand Off"

  public static func providerName(_ provider: Provider) -> String {
    provider.rawValue.capitalized
  }

  /// The near-limit offer (§6): "Claude is near its 5-hour limit." with Hand Off to Codex Now · Not Now. Not
  /// Now takes the banner down: the offer's window is already recorded when it shows, so it holds for the
  /// window.
  public static func nearLimitBanner(_ offer: PreemptiveOffer) -> PaneAutomationBanner {
    let window = offer.trigger.windows.first?.window ?? .unknown
    return PaneAutomationBanner(
      source: .limit, text: offer.bannerText(isAutomatic: false),
      detail: PaneAutomationBannerDetail(
        .nearLimit(account: offer.trigger.subject, window: window, handOffTo: offer.target.name),
        numbers: PaneAutomationBannerNumbers(percent: offer.trigger.percent)),
      tone: .warning,
      buttons: [
        AutomationBannerButton(LimitButton.handOffNow(offer.target).title, action: .handOffNow),
        AutomationBannerButton("Not Now", action: .dismiss),
      ])
  }
}
