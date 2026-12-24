import Foundation
import OrchestrationCore

/// Where a click came from: Corc's bubble, or the banner a cell draws.
public enum AskSurface: Sendable, Equatable {
  case bubble
  case cell
}

/// The ONE banner dispatcher of the cell and the bubble (plan §4.4, step 6 U2 #2): every click goes through
/// `AskAnswer.perform` with a fresh snapshot and the run's book, and this chooses what runs. Pure: the App carries
/// out the steps in order (`CorcAskDispatcher`), and keeps the returned book.
///
/// - Before a banner action the agent's service can refuse (`refusal`: the seam's availability, nil when it runs),
///   the click is checked: a refusal runs nothing, releases the latch on the book and, in the bubble, says why
///   (README contract 4). Not Now, Rotate Anyway, Cancel and Try Again have no availability: they always reach the
///   coordinator.
/// - Routes that need the workspace window bring it back and select the pane's project first (U2 #3), and in the
///   bubble Corc's panel gives key back first, before a sheet, a confirm or a window opens (plan §4.7).
/// - Hand Off Now opens `FailoverConfirm`: the App releases the latch when Chase says no or the confirm never opens.
public enum AskDispatch {
  /// `isWorkspaceSheetUp`: the workspace window shows a sheet. A bubble route that would switch its project, open a
  /// sheet or a place in it then only brings the window forward and says why (`MainWindowSheets`: nothing changes the
  /// project under a sheet; review-u2 SHOULD-1). Nothing is answered or hidden. `isConfirmUp`: Hand Off's confirm is
  /// up; any Hand Off then runs nothing, answers nothing and, from the bubble, says so — whatever the click would do
  /// otherwise: a latch a numbers re-publish dropped, or a Hand Off on another pane (review-u2 R2-N1, final LOW).
  public static func plan(
    _ click: AskClick, from surface: AskSurface, live: AskSources, book: CorcAskBook, isWorkspaceSheetUp: Bool,
    isConfirmUp: Bool, refusal: (AutomationBannerAction, UUID) -> String?
  ) -> AskDispatchPlan {
    if isConfirmUp, opensConfirm(click.bannerAction) {
      return AskDispatchPlan(book: book, note: surface == .bubble ? CorcBubbleWords.answerOpenConfirmFirst.filled() : nil)
    }
    let plan = plan(click, from: surface, live: live, book: book, refusal: refusal)
    guard surface == .bubble, isWorkspaceSheetUp, plan.steps.contains(where: \.changesTheWorkspace) else { return plan }
    return AskDispatchPlan(
      book: book, steps: [.resignKey, .showWorkspace], note: CorcBubbleWords.finishMainWindowFirst.filled())
  }

  private static func plan(
    _ click: AskClick, from surface: AskSurface, live: AskSources, book: CorcAskBook,
    refusal: (AutomationBannerAction, UUID) -> String?
  ) -> AskDispatchPlan {
    let result = AskAnswer.perform(click, live: live, book: book)
    let id = click.askID
    switch result.outcome {
    case .changed:
      return AskDispatchPlan(book: result.book, note: surface == .bubble ? result.message : nil)
    case .alreadyAnswered, .hidden:
      return AskDispatchPlan(book: result.book)
    case .run(let route):
      let isAnswer = route.effect == .answers || route.effect == .commands
      switch route.handler {
      case .bannerClick(let bannerClick):
        guard case .banner(let pane, _, _) = route else { return AskDispatchPlan(book: result.book) }
        return banner(bannerClick, pane: pane, id: id, surface: surface, book: result.book, isAnswer: isAnswer, refusal: refusal)
      case .place(let place):
        return AskDispatchPlan(book: result.book, steps: placeSteps(place, route: route))
      case .service(let service):
        guard let message = route.message else { return AskDispatchPlan(book: result.book) }
        return AskDispatchPlan(book: result.book, steps: [.runService(service, message: message, ask: id)])
      case .bubbleOnly:
        return AskDispatchPlan(book: result.book)
      }
    }
  }

  private static func banner(
    _ click: PaneBannerClick, pane: UUID, id: CorcAskID, surface: AskSurface, book: CorcAskBook, isAnswer: Bool,
    refusal: (AutomationBannerAction, UUID) -> String?
  ) -> AskDispatchPlan {
    let resign: [AskDispatchStep] = surface == .bubble ? [.resignKey] : []
    switch click {
    case .perform(let action):
      if !isCoordinatorCommand(action), let reason = refusal(action, pane) {
        return AskDispatchPlan(book: book.released(id), note: surface == .bubble ? reason : nil)
      }
      guard opensConfirm(action) else {
        return AskDispatchPlan(book: book, steps: [.perform(action, pane: pane)], cuesAnswered: isAnswer)
      }
      return AskDispatchPlan(book: book, steps: resign + [.performConfirmed(action, pane: pane, ask: id)])
    case .focusAndPerform(let action):
      if let reason = refusal(action, pane) {
        return AskDispatchPlan(book: book.released(id), note: surface == .bubble ? reason : nil)
      }
      return AskDispatchPlan(book: book, steps: resign + [.showPane(pane), .perform(action, pane: pane)], cuesAnswered: isAnswer)
    case .openSheet(let kind):
      // The cell's grid opens the sheet as it always has; the bubble brings the pane on screen first.
      let show: [AskDispatchStep] = surface == .bubble ? [.showPane(pane)] : []
      return AskDispatchPlan(book: book, steps: resign + show + [.openSheet(kind, pane: pane)])
    case .dismiss(let source):
      return AskDispatchPlan(book: book, steps: [.dismissBanner(source, pane: pane)], cuesAnswered: isAnswer)
    }
  }

  /// A place in the workspace window brings it back first; the Playbooks window and System Settings open on their
  /// own. Every place opens a window, so the panel gives key back first.
  private static func placeSteps(_ place: CorcAskPlace, route: CorcAskRoute) -> [AskDispatchStep] {
    switch route {
    case .focusPane(let pane): return [.resignKey, .showPane(pane)]
    default: return [.resignKey] + (place.isInTheWorkspaceWindow ? [.showWorkspace] : []) + [.open(place, route)]
    }
  }

  /// The rotation coordinator's commands: they have no availability (`RotationService.swift:163-166`), so the
  /// dispatcher never asks for one — a dropped command would leave its banner latched (review-a1 delta LOW-3).
  static func isCoordinatorCommand(_ action: AutomationBannerAction) -> Bool {
    switch action {
    case .notNow, .rotateAnyway, .cancelRotation, .tryAgain: true
    case .rotateNow, .showHandoff, .showDetails, .startFreshSession, .handOffNow, .showPane,
      .keepDelivering, .turnOnUsage, .dismiss:
      false
    }
  }

  /// Hand Off Now asks first when it moves to the other vendor (`FailoverConfirm`).
  static func opensConfirm(_ action: AutomationBannerAction?) -> Bool {
    action == .handOffNow
  }
}

/// What a click runs, and the book after it.
public struct AskDispatchPlan: Sendable, Equatable {
  /// Keep this book (the latch taken, released or untouched).
  public let book: CorcAskBook
  /// What the App carries out, in order.
  public let steps: [AskDispatchStep]
  /// What the bubble says now: why nothing ran. Always nil from the cell.
  public let note: String?
  /// The click answered an ask and its handler runs now: play the answered cue (`happy`).
  public let cuesAnswered: Bool

  init(book: CorcAskBook, steps: [AskDispatchStep] = [], note: String? = nil, cuesAnswered: Bool = false) {
    self.book = book
    self.steps = steps
    self.note = note
    self.cuesAnswered = cuesAnswered
  }
}

/// One thing the App does for a click.
public enum AskDispatchStep: Sendable, Equatable {
  /// Corc's panel gives key back to the window that had it (`CorcKeyFocusing.resignKeyFocus`).
  case resignKey
  /// Bring the pane on screen and focus it. From the bubble: the workspace window back (deminiaturized or reopened),
  /// the pane's project selected, the pane focused. From the cell: the grid focuses it.
  case showPane(UUID)
  /// Bring the workspace window back, for a place inside it.
  case showWorkspace
  /// The banner's action through the agent's service (`AgentAutomationControlling.perform`).
  case perform(AutomationBannerAction, pane: UUID)
  /// The same, for an action that opens `FailoverConfirm`: Chase's no, or a confirm that never opened, releases
  /// `ask`; Chase's yes plays the answered cue.
  case performConfirmed(AutomationBannerAction, pane: UUID, ask: CorcAskID)
  /// The grid's sheet for the pane (Show Handoff, Show Details).
  case openSheet(PaneAutomationSheetKind, pane: UUID)
  /// Take the banner off the board (Do Nothing, Dismiss).
  case dismissBanner(PaneAutomationSource, pane: UUID)
  /// Open a place the app has, at the route's subject.
  case open(CorcAskPlace, CorcAskRoute)
  /// Run a messaging action; it reports whether it ran. Not run: release `ask` and show why.
  case runService(CorcAskService, message: UUID, ask: CorcAskID)
}

extension AskClick {
  /// The banner action a click runs; nil for a route of another kind.
  var bannerAction: AutomationBannerAction? {
    switch self {
    case .bubble(_, .banner(_, _, let action)), .banner(_, _, _, let action): action
    case .bubble: nil
    }
  }

  /// The ask a click is on.
  public var askID: CorcAskID {
    switch self {
    case .bubble(let id, _): id
    case .banner(let pane, let source, let occurrence, _): .banner(pane: pane, source: source, occurrence: occurrence)
    }
  }

  /// A cell's click on the banner it DREW. The cell knows the banner, not its showing: the showing is the live slot's
  /// when the live banner is still the same ask (`isSameAsk`: only its numbers changed); else it is no showing (0),
  /// so `AskAnswer` finds the ask changed and runs nothing.
  public static func cell(
    _ action: AutomationBannerAction, drawn: PaneAutomationBanner, pane: UUID, live: [PaneAutomationBoardEntry]
  ) -> AskClick {
    let entry = live.first { $0.banner.source == drawn.source }
    let isSame = entry.map { $0.banner.detail.kind.isSameAsk(as: drawn.detail.kind) } ?? false
    return .banner(pane: pane, source: drawn.source, occurrence: isSame ? entry?.occurrence ?? 0 : 0, action: action)
  }
}

extension CorcAskRoute {
  /// The message a messaging route is about.
  var message: UUID? {
    switch self {
    case .openMessages(let id), .retryMessage(let id), .resendMessage(let id): id
    case .banner, .focusPane, .openPlaybook, .openPlaybooksBanner, .openNotificationSettings, .showFile, .later,
      .dismiss:
      nil
    }
  }
}

extension CorcAskPlace {
  /// The place is inside the workspace window: the window comes back, and the project is selected, first.
  public var isInTheWorkspaceWindow: Bool {
    switch self {
    case .paneFocus, .messages, .fileTab: true
    case .playbook, .playbooksStatusBanner, .notificationSettings: false
    }
  }
}

extension AskDispatchStep {
  /// The step selects a project, opens a sheet in the workspace window or a place in it.
  var changesTheWorkspace: Bool {
    switch self {
    case .showPane, .openSheet: true
    case .open(let place, _): place.isInTheWorkspaceWindow
    case .resignKey, .showWorkspace, .perform, .performConfirmed, .dismissBanner, .runService: false
    }
  }
}

/// What a messaging action did for a click (Retry, Send Again): they run off the main actor and report later.
public enum AskServiceOutcome: Sendable, Equatable {
  /// It stored or delivered the message.
  case ran
  /// It did nothing: why, in Chase's words.
  case notRun(String)
  /// Send Again found the message in the pane's records: it got there after all, and nothing was stored.
  case reachedAfterAll(String)
}

extension AskDispatch {
  /// After a messaging action reported (README contract 4): a run plays the answered cue; anything else releases the
  /// ask on the CURRENT `book` (the action was async, so never on the book its click returned) and the bubble says
  /// why. Send Again that found its message offers only Show for the rest of the run (`showOnly`).
  public static func finished(_ outcome: AskServiceOutcome, ask: CorcAskID, book: CorcAskBook) -> AskServiceFinish {
    switch outcome {
    case .ran:
      return AskServiceFinish(book: book, note: nil, cuesAnswered: true, showOnly: nil)
    case .notRun(let why):
      return AskServiceFinish(book: book.released(ask), note: why, cuesAnswered: false, showOnly: nil)
    case .reachedAfterAll(let why):
      guard case .failedMessage(let message) = ask else {
        return AskServiceFinish(book: book.released(ask), note: why, cuesAnswered: false, showOnly: nil)
      }
      return AskServiceFinish(book: book.released(ask), note: why, cuesAnswered: false, showOnly: message)
    }
  }
}

extension AskDispatch {
  /// Hand Off's confirm answered (README contract 4): a no releases the ask on the CURRENT book. A yes whose action
  /// is refused at that moment — the move's availability went while the confirm was up, so its handler runs nothing
  /// and publishes nothing — releases it too and says why (review-u2 MUST-1, the residual); a yes that runs plays the
  /// answered cue. `refusal`: the seam's availability right before the move goes.
  public static func confirmed(isYes: Bool, refusal: String?, ask: CorcAskID, book: CorcAskBook) -> AskServiceFinish {
    guard isYes else { return AskServiceFinish(book: book.released(ask), note: nil, cuesAnswered: false, showOnly: nil) }
    return finished(refusal.map(AskServiceOutcome.notRun) ?? .ran, ask: ask, book: book)
  }
}

/// The book and the bubble after a messaging action reported.
public struct AskServiceFinish: Sendable, Equatable {
  public let book: CorcAskBook
  /// What the bubble says; nil for nothing.
  public let note: String?
  public let cuesAnswered: Bool
  /// The failed message that offers only Show from now on (`AskFailedMessage.SendAgain.unavailable`).
  public let showOnly: UUID?
}
