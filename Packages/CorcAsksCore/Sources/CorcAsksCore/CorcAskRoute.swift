import Foundation
import OrchestrationCore

/// Where a button of an ask goes (plan §4.4). Every route reuses a handler the app has today: a banner's own action
/// through the cell's dispatch, or a place the app already opens. Later and Dismiss change Corc's bubble only.
public enum CorcAskRoute: Sendable, Equatable {
  /// The banner's own action, through the same `PaneBannerClick.of` dispatch the cell uses.
  case banner(pane: UUID, source: PaneAutomationSource, action: AutomationBannerAction)
  /// Focus the pane (`SessionGridModel.focus`, which also clears its waiting notification).
  case focusPane(UUID)
  /// The Messages list of the Agents sheet, at the message.
  case openMessages(message: UUID)
  /// Retry a message that is not confirmed (`.uncertain`), as the Messages list's Retry does.
  case retryMessage(message: UUID)
  /// Send Again: store a failed or expired message again, as a new message to the same pane (Chase's own action,
  /// never an agent's).
  case resendMessage(message: UUID)
  /// The playbook's row in the Playbooks window.
  case openPlaybook(AskPlaybookKey)
  /// The Playbooks window, whose status banner offers Move Aside and Start Fresh.
  case openPlaybooksBanner
  /// System Settings ▸ Notifications, as the Sessions notice's Open Settings opens it.
  case openNotificationSettings
  /// The file's editor tab, where the conflict banner shows.
  case showFile(AskFileTab)
  /// Hide the ask in Corc's bubble until it changes or leaves.
  case later
  /// The same, for a notice or a message that only informs.
  case dismiss

  /// The handler this route runs, by an exhaustive switch: nothing is invented here.
  public var handler: CorcAskHandler {
    switch self {
    case .banner(_, let source, let action): .bannerClick(PaneBannerClick.of(action, on: source))
    case .focusPane: .place(.paneFocus)
    case .openMessages: .place(.messages)
    case .retryMessage: .service(.messageRetry)
    case .resendMessage: .service(.messageResend)
    case .openPlaybook: .place(.playbook)
    case .openPlaybooksBanner: .place(.playbooksStatusBanner)
    case .openNotificationSettings: .place(.notificationSettings)
    case .showFile: .place(.fileTab)
    case .later, .dismiss: .bubbleOnly
    }
  }

  /// What a click on this route does to its ask (`AskAnswer`). Only a real answer latches. A click that only
  /// looks or sets up (Show Pane, Turn On Usage, Show, every place) changes no banner, so the banner's own
  /// answers stay open; one that opens a sheet beside the banner (Show Handoff, Show Details) answers nothing.
  var effect: CorcAskClickEffect {
    switch self {
    case .banner(_, _, let action):
      switch action {
      case .rotateNow, .startFreshSession, .handOffNow, .keepDelivering, .dismiss:
        .answers
      case .notNow, .rotateAnyway, .cancelRotation, .tryAgain: .commands
      case .showHandoff, .showDetails: .opensSheet
      case .showPane, .turnOnUsage: .looks
      }
    case .retryMessage, .resendMessage: .answers
    case .focusPane, .openMessages, .openPlaybook, .openPlaybooksBanner, .openNotificationSettings, .showFile: .looks
    case .later, .dismiss: .bubbleOnly
    }
  }
}

/// What a click does to its ask (step 6 A1 fix R1).
enum CorcAskClickEffect: Sendable, Equatable {
  /// It answers the ask: latched until the ask changes or leaves.
  case answers
  /// A rotation coordinator command (Not Now, Rotate Anyway, Cancel, Try Again): it answers, but is NEVER latched. The
  /// coordinator takes each as often as it comes (Not Now and Cancel set a fixed episode, Rotate Anyway passes what the
  /// banner named, Try Again clears), and a re-ask that names the same processes is the same banner, which no latch
  /// rule could tell apart (review-u2 R2-MUST-1). A latch another answer took still refuses it.
  case commands
  /// It opens a sheet beside the banner: nothing changes.
  case opensSheet
  /// It looks or sets up: never latched; from the bubble it hides the ask there, as Later does.
  case looks
  /// Later or Dismiss.
  case bubbleOnly
}

/// What carries a route out.
public enum CorcAskHandler: Sendable, Equatable {
  /// The cell's banner dispatch: perform through the agent's service, open a sheet, focus and perform, or take the
  /// banner off the board.
  case bannerClick(PaneBannerClick)
  case place(CorcAskPlace)
  /// An action of an app service that has no banner.
  case service(CorcAskService)
  /// Nothing outside Corc's bubble changes.
  case bubbleOnly
}

/// A place the app opens today, by the ask that opens it.
public enum CorcAskPlace: Sendable, Equatable, CaseIterable {
  /// The grid focuses the pane (`SessionGridModel.focus`).
  case paneFocus
  /// The Agents sheet's Messages list (`MessagesView`).
  case messages
  /// The Playbooks window, at the playbook (`PlaybookControlsBar`'s Approve Changes).
  case playbook
  /// The Playbooks window's status banner (`PlaybookStatusBanner`'s Move Aside and Start Fresh).
  case playbooksStatusBanner
  /// The notice's Open Settings (`NotificationPermission`).
  case notificationSettings
  /// The editor tab with `SaveConflictBanner`.
  case fileTab
}

/// An action of an app service that Corc's bubble runs, by the ask that runs it.
public enum CorcAskService: Sendable, Equatable, CaseIterable {
  /// `MessagingService.retry(message:)`: the Messages list's Retry on a message that is not confirmed. It may run
  /// nothing (not retried until a search, delivery off): then the App releases the ask (`CorcAskBook.released`).
  case messageRetry
  /// `MessagingService.resend(message:)` (U2 adds it): Send Again on a failed or expired message, through
  /// `MessageLedger.resend`. It may store nothing (a refusal, delivery off): then the App releases the ask and shows
  /// why.
  case messageResend
}
