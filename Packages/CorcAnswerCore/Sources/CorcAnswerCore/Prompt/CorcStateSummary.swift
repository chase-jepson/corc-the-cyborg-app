import Foundation
import SessionAllocation

/// The live-state lines Corc's prompt carries (item 9), made only from `CorcCounts`: numbers, states
/// and neutral pane tokens ("pane 2"), on both legs. It cannot see a name, a path or any other text:
/// its one input holds none.
enum CorcStateSummary {
  static func text(_ counts: CorcCounts) -> String {
    [panes(counts.panes), asks(counts.openAsks), usage(counts.usage), readiness(counts.readiness),
     settings(counts.settings)].joined(separator: "\n")
  }

  private static func panes(_ panes: [CorcPaneCount]) -> String {
    let tokens = { (keep: (CorcPaneCount) -> Bool) -> [String] in
      panes.enumerated().filter { keep($0.element) }.map { "pane \($0.offset + 1)" }
    }
    let parts = [
      listed("working", tokens { $0.activity == .working }),
      listed("waiting for you", tokens { $0.activity == .waiting }),
      listed("idle", tokens { $0.activity == .idle }),
      listed("ended", tokens { $0.activity == .ended }),
      listed("at a usage limit", tokens(\.isAtLimit)),
      listed("near full", tokens(\.isNearFull)),
    ]
    return "Agent panes: \(panes.count). " + parts.joined(separator: "; ") + "."
  }

  /// `3 working (pane 1, pane 2, pane 4)`, or `0 working`.
  private static func listed(_ label: String, _ tokens: [String]) -> String {
    tokens.isEmpty ? "0 \(label)" : "\(tokens.count) \(label) (\(tokens.joined(separator: ", ")))"
  }

  private static func asks(_ asks: [CorcAskCount]) -> String {
    let open = CorcAskKindCounted.allCases.compactMap { kind -> String? in
      let count = asks.filter { $0.kind == kind }.map(\.count).reduce(0, +)
      return count > 0 ? "\(count) \(askName(kind))" : nil
    }
    return "Open asks: " + (open.isEmpty ? "none" : open.joined(separator: ", ")) + "."
  }

  private static func askName(_ kind: CorcAskKindCounted) -> String {
    switch kind {
    case .limit: "usage limit"
    case .contextFull: "context full"
    case .rotation: "rotation"
    case .changedContract: "stopped typing after a Claude change"
    case .messages: "agent message"
    case .waiting: "waiting pane"
    case .playbooks: "playbook to review"
    case .fileConflict: "file changed on disk"
    case .notificationsOff: "notifications off"
    }
  }

  private static func usage(_ usage: [CorcAccountUsage]) -> String {
    guard !usage.isEmpty else { return "Usage: no readings." }
    let lines = usage.map { reading in
      "\(accountName(reading.subscription)) 5-hour \(percent(reading.fiveHourPercent)), weekly \(percent(reading.weeklyPercent))"
    }
    return "Usage: " + lines.joined(separator: "; ") + "."
  }

  private static func percent(_ value: Int?) -> String {
    value.map { "\(min(max($0, 0), 999)) %" } ?? "unknown"
  }

  private static func accountName(_ subscription: Subscription) -> String {
    "\(providerName(subscription.provider)) \(subscription.workspace == .personal ? "personal" : "work")"
  }

  private static func providerName(_ provider: Provider) -> String {
    provider == .claude ? "Claude" : "Codex"
  }

  private static func readiness(_ readiness: ProviderReadiness) -> String {
    let states = Provider.allCases.map { "\(providerName($0)) \(readinessName(readiness[$0]))" }
    return "Readiness: " + states.joined(separator: "; ") + "."
  }

  private static func readinessName(_ readiness: AccountReadiness) -> String {
    switch readiness {
    case .ready: "ready"
    case .unknown: "unknown"
    case .signedOut: "signed out"
    case .noSubscriptionSignIn: "not signed in to a plan"
    case .noAccount: "no account"
    case .notInstalled: "not installed"
    }
  }

  private static func settings(_ settings: CorcSettingsState) -> String {
    let rotation = switch settings.rotation {
    case .automatic: "automatic"
    case .ask: "ask first"
    case .off: "off"
    }
    let limits = switch settings.limitPolicy {
    case .waitAndResume: "wait and resume"
    case .keepWorking: "keep working on another account"
    case .ask: "ask me"
    }
    return "Settings: rotation \(rotation); at a usage limit, \(limits); messages between agents "
      + "\(onOff(settings.isMessagesOn)); waiting alerts \(onOff(settings.isWaitingAlertsOn)); usage "
      + "\(onOff(settings.isUsageOn))."
  }

  private static func onOff(_ isOn: Bool) -> String { isOn ? "on" : "off" }
}
