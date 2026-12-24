import Foundation
import OrchestrationCore

/// A click on an ask: a button of Corc's bubble, or a button of the banner a cell draws.
public enum AskClick: Sendable, Equatable {
  /// The bubble's button `route` on the ask `id`.
  case bubble(CorcAskID, CorcAskRoute)
  /// The cell's button `action` on the banner it drew: the showing `occurrence` of the pane's `source` slot.
  case banner(pane: UUID, source: PaneAutomationSource, occurrence: Int, action: AutomationBannerAction)
}

/// The one way to answer an ask, from the banner or the bubble (plan §4.4, R7). At the click it re-reads the live
/// state: a gone ask, a new occurrence, or a button the live banner no longer offers runs nothing, and the bubble
/// says "That ask changed." A real answer (Rotate, Not Now, Hand Off, Do Nothing, Retry, …) LATCHES the ask until it
/// changes or leaves, so a second answer is refused while the state has not caught up — the real handlers are
/// async, and a banner stays until its next publish — and a second `FailoverConfirm` never opens (SHOULD-3). A click
/// that only looks or sets up (Show Pane, Turn On Usage, Show, every place) changes no banner, so it never latches
/// and the banner's own answers stay open; from the bubble it also hides the ask there, as Later does (A1 fix R1) —
/// but Show on the Send Again ask leaves it in the bubble until Send again or Dismiss (review-msg1 SHOULD-2). A
/// click that opens a sheet beside the banner (Show Handoff, Show Details) changes nothing. Later and Dismiss change
/// the bubble only, so they hide any live ask, also one whose ✗ is the banner's own "no".
public enum AskAnswer {
  public static func perform(_ click: AskClick, live: AskSources, book: CorcAskBook) -> AskAnswerResult {
    switch click {
    case .bubble(let id, let route):
      // Later and Dismiss change the bubble only, so the bubble may offer them on any live ask.
      guard let ask = CorcAskFeed.asks(from: live).first(where: { $0.id == id }),
        route.handler == .bubbleOnly || ask.buttons.contains(where: { $0.route == route })
      else { return AskAnswerResult(outcome: .changed, book: book) }
      switch route {
      case .later: return AskAnswerResult(outcome: .hidden, book: book.hiding(id, as: .later))
      case .dismiss: return AskAnswerResult(outcome: .hidden, book: book.hiding(id, as: .dismissed))
      default:
        let banner = CorcAskFeed.liveBanner(of: id, in: live)
        return run(route, id: id, banner: banner, book: book, hidesOnLook: !keepsAskWhileLooking(ask))
      }
    case .banner(let pane, let source, let occurrence, let action):
      let id = CorcAskID.banner(pane: pane, source: source, occurrence: occurrence)
      guard let entry = live.panes.first(where: { $0.id == pane })?.entries.first(where: { $0.banner.source == source }),
        entry.occurrence == occurrence, entry.banner.buttons.contains(where: { $0.action == action })
      else { return AskAnswerResult(outcome: .changed, book: book) }
      return run(
        .banner(pane: pane, source: source, action: action), id: id, banner: entry.banner, book: book, hidesOnLook: false)
    }
  }

  private static func run(
    _ route: CorcAskRoute, id: CorcAskID, banner: PaneAutomationBanner?, book: CorcAskBook, hidesOnLook: Bool
  ) -> AskAnswerResult {
    switch route.effect {
    case .answers:
      guard !book.answered.contains(id) else { return AskAnswerResult(outcome: .alreadyAnswered, book: book) }
      return AskAnswerResult(outcome: .run(route), book: book.latching(id, banner: banner))
    case .commands:
      guard !book.answered.contains(id) else { return AskAnswerResult(outcome: .alreadyAnswered, book: book) }
      return AskAnswerResult(outcome: .run(route), book: book)
    case .looks:
      return AskAnswerResult(outcome: .run(route), book: hidesOnLook ? book.hiding(id, as: .later) : book)
    case .opensSheet, .bubbleOnly:
      return AskAnswerResult(outcome: .run(route), book: book)
    }
  }

  /// The Send Again ask's Show only looks at the message before Chase decides: the ask stays (review-msg1 SHOULD-2).
  private static func keepsAskWhileLooking(_ ask: CorcAsk) -> Bool {
    ask.buttons.contains { if case .resendMessage = $0.route { true } else { false } }
  }
}

/// What a click does, and the book after it.
public struct AskAnswerResult: Sendable, Equatable {
  public enum Outcome: Sendable, Equatable {
    /// Run this route's handler (`CorcAskRoute.handler`).
    case run(CorcAskRoute)
    /// Later or Dismiss: the ask hides in the bubble; nothing else changes.
    case hidden
    /// The ask is gone, a new occurrence took its place, or the live banner no longer offers the button: nothing
    /// runs.
    case changed
    /// The ask was answered and its state has not caught up: nothing runs.
    case alreadyAnswered
  }

  public let outcome: Outcome
  public let book: CorcAskBook

  /// What the bubble says when nothing ran because the ask changed; nil otherwise.
  public var message: String? {
    outcome == .changed ? CorcAskWords.Template.askChanged.filled() : nil
  }
}
