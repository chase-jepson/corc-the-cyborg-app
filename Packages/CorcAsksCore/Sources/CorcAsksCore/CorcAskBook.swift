import Foundation
import OrchestrationCore

/// What Corc's bubble keeps about the asks (plan §4.4): when each was first seen, which ones Chase put off (Later,
/// Dismiss), and which ones he answered while their state has not caught up yet (the answered latch). Keyed by
/// identity, and every entry drops when its ask leaves, so a later occurrence on the same pane always shows. A plain
/// value: the App keeps one, and folds every snapshot into it with `updated(with:)`. This run only: A6b's scope is
/// the run, so nothing here needs a file.
public struct CorcAskBook: Sendable, Equatable {
  public enum Hide: Sendable, Equatable {
    case later
    case dismissed
  }

  /// When each ask in the feed was first seen.
  public private(set) var firstSeen: [CorcAskID: Date] = [:]
  /// The asks Chase put off, in the bubble only: the banner and the state are untouched.
  public private(set) var hidden: [CorcAskID: Hide] = [:]
  /// The asks answered from the bubble or the banner, until the ask changes or leaves (SHOULD-3).
  public private(set) var answered: Set<CorcAskID> = []
  /// The banner each banner latch answered. Any later publish of that slot with another value — the coordinator
  /// asking again in the same showing after Rotate Anyway, with a process or a sub-agent born since — drops the
  /// latch, so the re-ask can be answered (review-u2 MUST-1).
  private var answeredBanners: [CorcAskID: PaneAutomationBanner] = [:]

  public init() {}

  /// The book after the snapshot `sources`: a new ask is first seen at its time; the Later, Dismiss and first-seen
  /// entries of an ask that left the feed drop, and so does the latch of a showing that left the board.
  public func updated(with sources: AskSources) -> CorcAskBook {
    let feed = Set(CorcAskFeed.asks(from: sources).map(\.id))
    let latchable = feed.union(CorcAskFeed.bannerIDs(in: sources))
    var next = self
    next.firstSeen = firstSeen.filter { feed.contains($0.key) }
    for id in feed where next.firstSeen[id] == nil { next.firstSeen[id] = sources.now }
    next.hidden = hidden.filter { feed.contains($0.key) }
    for id in staleRotationFailures(in: sources, feed: feed) { next.hidden[id] = .dismissed }
    next.answered = answered.intersection(latchable).filter { id in
      answeredBanners[id].map { $0 == CorcAskFeed.liveBanner(of: id, in: sources) } ?? true
    }
    next.answeredBanners = answeredBanners.filter { next.answered.contains($0.key) }
    return next
  }

  /// The "Rotation didn't finish" asks this snapshot makes stale (CT-268): a limit ask that is new on a pane, with a failed-rotation ask of the SAME pane already in the book.
  /// Only the bubble hides it (the board's slots stay). A failure that is new in this snapshot, or comes after the limit, is not stale.
  private func staleRotationFailures(in sources: AskSources, feed: Set<CorcAskID>) -> [CorcAskID] {
    let newLimitPanes = Set(feed.compactMap { id -> UUID? in
      guard case .banner(let pane, .limit, _) = id, firstSeen[id] == nil else { return nil }
      return pane
    })
    guard !newLimitPanes.isEmpty else { return [] }
    return feed.filter { id in
      guard case .banner(let pane, .rotation, _) = id, newLimitPanes.contains(pane), firstSeen[id] != nil,
        case .rotation(.failed, _)? = CorcAskFeed.liveBanner(of: id, in: sources)?.detail.kind
      else { return false }
      return true
    }
  }

  /// The asks of `asks` that the bubble shows: not put off, not answered; by kind, then oldest first. Asks first seen
  /// at the same time, or not yet folded in, keep the feed's order.
  public func visible(_ asks: [CorcAsk]) -> [CorcAsk] {
    asks.enumerated()
      .filter { hidden[$0.element.id] == nil && !answered.contains($0.element.id) }
      .sorted { lhs, rhs in
        let (left, right) = (lhs.element, rhs.element)
        if left.kind != right.kind { return left.kind < right.kind }
        let (leftSeen, rightSeen) = (firstSeen[left.id] ?? .distantFuture, firstSeen[right.id] ?? .distantFuture)
        if leftSeen != rightSeen { return leftSeen < rightSeen }
        return lhs.offset < rhs.offset
      }
      .map(\.element)
  }

  /// The asks of `asks` the book has not seen yet: the ones a new-ask sound and animation are for (plan §4.10:
  /// once per new ask, never for a re-shown one). Never one already answered or put off — a click can come before
  /// the ask's first fold (A1 fix R5). Read it, `updated(with:)` and `visible` from the SAME snapshot.
  public func unseen(_ asks: [CorcAsk]) -> [CorcAsk] {
    asks.filter { firstSeen[$0.id] == nil && !answered.contains($0.id) && hidden[$0.id] == nil }
  }

  /// The handler of an answer ran nothing after all (Chase cancelled `FailoverConfirm`, a service refused): the ask
  /// can be answered again.
  public func released(_ id: CorcAskID) -> CorcAskBook {
    var next = self
    next.answered.remove(id)
    next.answeredBanners[id] = nil
    return next
  }

  func hiding(_ id: CorcAskID, as hide: Hide) -> CorcAskBook {
    var next = self
    next.hidden[id] = hide
    return next
  }

  /// `banner`: the banner the click answered, for a banner ask.
  func latching(_ id: CorcAskID, banner: PaneAutomationBanner?) -> CorcAskBook {
    var next = self
    next.answered.insert(id)
    next.answeredBanners[id] = banner
    return next
  }
}
