import Foundation
import OrchestrationCore

/// What `AgentNotice.post` last posted under each notification id (plan §4.4, SHOULD-2): the notice's kind and what
/// it is about, if anything. A banner's notice belongs to the banner's board SLOT (pane, source), not to one showing
/// of it: a rotation going from due to forced, or a limit hit whose typed "continue" failed, is a new occurrence of
/// the same still-true news, and its notice is posted once (A1 fix R2). So the sweep removes a banner's notice only
/// when its slot holds no ask in the feed, and any other ask's notice when that ask left. A "Rotated" notice that
/// reused the pending notice's id moved the id to itself (about nothing), so it is never removed. Nothing reads
/// delivered notifications back. A notification posted before a relaunch is not in the map and stays, as today. A
/// plain value; the App keeps one on the main actor.
public struct CorcNoticeMap: Sendable, Equatable {
  /// One post: what it was, and what it is about.
  public struct Post: Sendable, Equatable {
    public let kind: CorcNoticeKind
    /// nil: about no ask (Rotated, a failover batch, a banner that is no ask), so never swept.
    public let owner: CorcNoticeOwner?

    public init(kind: CorcNoticeKind, owner: CorcNoticeOwner?) {
      self.kind = kind
      self.owner = owner?.normalized
    }

    /// A post about `ask`: a banner ask is owned by its slot, any other by its identity.
    public init(kind: CorcNoticeKind, ask: CorcAskID?) {
      self.init(kind: kind, owner: ask.map(CorcNoticeOwner.init))
    }
  }

  /// The last post under each id.
  public private(set) var posts: [String: Post] = [:]

  public init() {}

  /// The map after a post under `id`: the id belongs to this post now, whatever it was before.
  public func posting(id: String, _ post: Post) -> CorcNoticeMap {
    var next = self
    next.posts[id] = post
    return next
  }

  /// The ids to remove now — those whose last post is owned by no ask in `liveAsks` (the feed's ids): a banner slot
  /// with no ask, or another ask that left — and the map without them, sorted for a stable order.
  public func sweep(liveAsks: Set<CorcAskID>) -> CorcNoticeSweep {
    let live = Set(liveAsks.map(CorcNoticeOwner.init))
    let gone = posts.filter { _, post in post.owner.map { !live.contains($0) } ?? false }.keys.sorted()
    var next = self
    for id in gone { next.posts[id] = nil }
    return CorcNoticeSweep(remove: gone, map: next)
  }
}

/// What a notice is about: a banner's board slot, whichever showing it holds, or another ask by its identity.
public enum CorcNoticeOwner: Sendable, Hashable {
  case slot(pane: UUID, source: PaneAutomationSource)
  case ask(CorcAskID)

  /// A banner ask's slot; any other ask itself.
  public init(_ ask: CorcAskID) {
    if case .banner(let pane, let source, _) = ask {
      self = .slot(pane: pane, source: source)
    } else {
      self = .ask(ask)
    }
  }

  /// The same owner with a banner ask always read as its slot.
  var normalized: CorcNoticeOwner {
    guard case .ask(let ask) = self else { return self }
    return CorcNoticeOwner(ask)
  }
}

/// The ids a sweep removes, and the map after it.
public struct CorcNoticeSweep: Sendable, Equatable {
  public let remove: [String]
  public let map: CorcNoticeMap
}

/// The notices `AgentNotice.post` posts, by call site (plan §3.1).
public enum CorcNoticeKind: Sendable, Equatable, CaseIterable {
  /// "Rotation pending — <agent>" (`RotationNotices.pending`), id `rotation-<agent>`.
  case rotationPending
  /// "Rotated — <agent>", the same id.
  case rotated
  /// "Rotation didn't finish — <agent>", the same id.
  case rotationFailed
  /// "<Account>: <window> limit reached" (`LimitNotice`, `.limitHit`).
  case limitHit
  /// "<Account>: continued" (`LimitNotice`, `.continued`).
  case limitContinued
  /// A failover batch's notice, id `failover-<uuid>`.
  case failover
  /// A message failed or expired this run, id `message-<uuid>`.
  case message
  /// The Codex conversation notice (`AgentLauncher+CodexConversation`).
  case codexConversation
}
