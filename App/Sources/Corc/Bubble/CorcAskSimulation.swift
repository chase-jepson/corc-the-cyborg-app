#if DEBUG
import AgentSignalsCore
import CorcAsksCore
import Foundation
import OrchestrationCore

/// Debug ▸ Show Corc's Sample Asks (step 6 U2 #7): one ask of each kind the live app is slow to raise, added to
/// every snapshot while it is on, so the bubble, its sizes, "N more" and each button's route can be checked by eye.
/// The banner asks sit on panes no agent runs: a click goes through the real dispatcher, and the services refuse
/// it or do nothing (the bubble says why). The real usage limit and full context come from Debug ▸ Simulate …
/// on a live pane. Debug builds only — the whole file is — and a CommandOSShell pin keeps it out of Release.
enum CorcAskSimulation {
  /// The sources with the samples added when `isOn`.
  static func adding(_ isOn: Bool, to sources: AskSources) -> AskSources {
    guard isOn else { return sources }
    var next = sources
    next.panes += samplePanes(at: sources.now)
    next.failedMessages.append(
      AskFailedMessage(id: id(0xF1), recipientName: "sample", state: .failed, closedThisRun: true, sendAgain: .offered))
    next.uncertainMessages.append(AskUncertainMessage(id: id(0xF2), recipientName: "sample"))
    next.playbooksNeedingReview.append(
      AskPlaybook(key: AskPlaybookKey(repository: "/private/tmp/sample", projectSubpath: "", id: "sample"), displayName: "Sample"))
    next.playbookUnreadableState = next.playbookUnreadableState ?? "sample"
    next.isNotificationsOffNoticeVisible = true
    next.fileConflicts.append(
      AskFileConflict(
        tab: AskFileTab(projectID: "/private/tmp/sample", fileURL: URL(fileURLWithPath: "/private/tmp/sample/main.swift")),
        isSample: true))
    return next
  }

  /// One sample pane per banner, since a pane holds one banner per source.
  private static func samplePanes(at now: Date) -> [AskPane] {
    banners.enumerated().map { index, banner in
      let pane = id(index + 1)
      var board = PaneAutomationBoardState()
      board.publish(banner, pane: pane)
      return AskPane(
        id: pane, label: "sample \(index + 1)", entries: board.entries(for: pane, at: now), hasWaitingAlert: index == 0)
    }
  }

  private static func id(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "C02C0000-0000-4000-8000-%012X", number)) ?? UUID()
  }

  private static func button(_ title: String, _ action: AutomationBannerAction) -> AutomationBannerButton {
    AutomationBannerButton(title, action: action)
  }

  private static var banners: [PaneAutomationBanner] {
    [
      PaneAutomationBanner(
        source: .rotation, text: "Sample: rotation due",
        detail: PaneAutomationBannerDetail(
          .rotation(.dueAtNextPause, reason: .context), numbers: PaneAutomationBannerNumbers(percent: 72)),
        tone: .warning, buttons: [button("Rotate Now", .rotateNow), button("Not Now", .notNow)]),
      PaneAutomationBanner(
        source: .rotation, text: "Sample: context full",
        detail: PaneAutomationBannerDetail(.rotation(.contextFull(hold: nil), reason: .contextFull)),
        tone: .problem, buttons: [button("Start Fresh Session", .startFreshSession), button("Show Handoff", .showHandoff)]),
      PaneAutomationBanner(
        source: .rotation, text: "Sample: background processes",
        detail: PaneAutomationBannerDetail(.rotation(.backgroundProcesses(canRotateAnyway: true), reason: .context)),
        tone: .warning, buttons: [button("Rotate Anyway", .rotateAnyway), button("Cancel", .cancelRotation)]),
      PaneAutomationBanner(
        source: .limit, text: "Sample: limit",
        detail: PaneAutomationBannerDetail(
          .limit(account: "Claude", window: .fiveHour, next: .shouldContinue, handOffTo: "Codex")),
        tone: .problem,
        buttons: [
          button("Hand Off to Codex Now", .handOffNow), button("Do Nothing", .dismiss),
          button("Turn On Usage", .turnOnUsage), button("Show Pane", .showPane),
        ]),
      PaneAutomationBanner(
        source: .limit, text: "Sample: near limit",
        detail: PaneAutomationBannerDetail(.nearLimit(account: "Claude", window: .fiveHour, handOffTo: "Codex")),
        tone: .warning, buttons: [button("Hand Off Now", .handOffNow), button("Not Now", .dismiss)]),
      PaneAutomationBanner(
        source: .messages, text: "Sample: message loop",
        detail: PaneAutomationBannerDetail(.messageLoop, numbers: PaneAutomationBannerNumbers(count: 8)),
        tone: .warning, buttons: [button("Keep Delivering", .keepDelivering)]),
      PaneAutomationBanner(
        source: .messages, text: "Sample: breaker", detail: PaneAutomationBannerDetail(.breaker), tone: .warning),
      PaneAutomationBanner(
        source: .pausedVersion, text: "Sample: contract changed",
        detail: PaneAutomationBannerDetail(
          .automationPaused(.contractChanged(.claude, version: "2.1.311", findings: []), isHooksOff: false)),
        tone: .problem),
    ]
  }
}
#endif
