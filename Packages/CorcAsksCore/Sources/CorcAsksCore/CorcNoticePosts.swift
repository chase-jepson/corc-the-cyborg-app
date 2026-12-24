import Foundation
import OrchestrationCore

/// What each `AgentNotice.post` call site records in the map (README contract 5; step 6 U2 #5), one function per
/// notice of plan §3.1. A banner's notice is owned by the banner's board SLOT, recorded at post time; a notice about
/// no ask is owned by nothing and never swept: Rotated, a failover batch, Limit continued, the Codex conversation
/// notice, and a limit notice whose banner is no ask (a "handing off" with no button).
extension CorcNoticeMap.Post {
  /// "Rotation pending — <agent>": the pane's rotation slot while `banner` (the slot's banner for this status) is an
  /// ask; about nothing when it is not, or no pane shows the agent (review-u2 LOW-1).
  public static func rotationPending(pane: UUID?, banner: PaneAutomationBanner?) -> Self {
    Self(kind: .rotationPending, owner: rotationOwner(pane: pane, banner: banner))
  }

  /// "Rotation didn't finish — <agent>": the failure's banner (Try Again) in the pane's rotation slot, as above.
  public static func rotationFailed(pane: UUID?, banner: PaneAutomationBanner?) -> Self {
    Self(kind: .rotationFailed, owner: rotationOwner(pane: pane, banner: banner))
  }

  private static func rotationOwner(pane: UUID?, banner: PaneAutomationBanner?) -> CorcNoticeOwner? {
    guard let pane, let banner, CorcAskFeed.isAsk(banner) else { return nil }
    return .slot(pane: pane, source: .rotation)
  }

  /// "Rotated — <agent>": news, not an ask. It takes the pending notice's id, so that id is never swept again.
  public static let rotated = Self(kind: .rotated, owner: nil)

  /// A limit notice. `banner`: the pane's `.limit` banner once this update published or cleared it. A hit is owned by
  /// the slot while that banner is an ask; "continued" by nothing.
  public static func limit(_ kind: LimitNotice.Kind, pane: UUID, banner: PaneAutomationBanner?) -> Self {
    switch kind {
    case .limitHit:
      let isAsk = banner.map(CorcAskFeed.isAsk) ?? false
      return Self(kind: .limitHit, owner: isAsk ? .slot(pane: pane, source: .limit) : nil)
    case .continued:
      return Self(kind: .limitContinued, owner: nil)
    }
  }

  /// A failover batch's notice: news about moves already made.
  public static let failover = Self(kind: .failover, owner: nil)

  /// "Message failed / expired": owned by the message's ask (A6b), so it goes when the ask leaves the feed (sent
  /// again). Dismiss only hides the ask in the bubble: the notice stays, as the ask does.
  public static func message(_ id: UUID) -> Self {
    Self(kind: .message, ask: .failedMessage(id))
  }

  /// The Codex "different conversation" warning: nothing to answer.
  public static let codexConversation = Self(kind: .codexConversation, owner: nil)
}

extension CorcAskFeed {
  /// Whether `banner` is an ask in Corc's bubble (any pane, any showing): its kind asks something of Chase. Read with
  /// the same feed rules, from one throwaway board slot.
  public static func isAsk(_ banner: PaneAutomationBanner) -> Bool {
    let pane = UUID()
    var board = PaneAutomationBoardState()
    board.publish(banner, pane: pane)
    guard let entry = board.entries(for: pane, at: .distantPast).first else { return false }
    return bannerAsk(entry, pane: AskPane(id: pane, label: ""), timeText: LimitTimeText()) != nil
  }
}

/// Where `FailoverConfirm` shows its question (plan §4.4, R8; step 6 U2 #4): a sheet on the workspace window while
/// that window shows and holds no sheet, else an app-modal alert — never on Corc's panel, which may be key when the
/// bubble's Hand Off opens it.
public enum CorcConfirmPlacement: Sendable, Equatable {
  case sheetOnWorkspaceWindow
  case appModal

  /// The workspace window's state; nil when it is closed or not found.
  public struct Window: Sendable, Equatable {
    public var isVisible: Bool
    public var isMiniaturized: Bool
    public var hasSheet: Bool

    public init(isVisible: Bool, isMiniaturized: Bool, hasSheet: Bool) {
      self.isVisible = isVisible
      self.isMiniaturized = isMiniaturized
      self.hasSheet = hasSheet
    }
  }

  public static func of(workspace: Window?) -> CorcConfirmPlacement {
    guard let workspace, workspace.isVisible, !workspace.isMiniaturized, !workspace.hasSheet else { return .appModal }
    return .sheetOnWorkspaceWindow
  }
}
