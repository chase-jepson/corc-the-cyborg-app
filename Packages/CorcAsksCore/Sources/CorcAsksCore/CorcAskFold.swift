import Foundation
import OrchestrationCore

/// One snapshot folded into the run's book (README contract 3; step 6 U2 #1, #6): the new asks are read with
/// `unseen` BEFORE `updated(with:)`, then the book is updated, then `visible` is what the bubble shows — all from the
/// SAME snapshot, so a sound or a cue never plays for an ask the book already knew. Pure: the App keeps the book and
/// the rotations already cued, and carries out the result.
public enum CorcAskFold {
  /// The fold of `sources` into `book`. `cuedRotations`: the finished rotations ("Rotated" banners) already cued.
  /// `showsAsks`: Settings ▸ Corc ▸ Show asks in Corc's bubble. Off, the bubble shows no ask and no new ask plays a
  /// sound or a cue, but the book still folds, so the answered latch, Later and the notice sweep work as before.
  public static func fold(
    _ sources: AskSources, book: CorcAskBook, cuedRotations: Set<CorcAskID>, showsAsks: Bool
  ) -> CorcAskFoldResult {
    let asks = CorcAskFeed.asks(from: sources)
    let unseen = showsAsks ? book.unseen(asks) : []
    let updated = book.updated(with: sources)
    let rotations = finishedRotations(in: sources)
    // ONE cue per snapshot, since a second cue in the same turn cuts the first (CorcPanelSeams): a held pane
    // (`surprised`), else a new ask (`notification`), else a finished rotation (`tiny-hop`) (review-u2 LOW-5).
    let cue: CorcAskCue? =
      if unseen.contains(where: { $0.animation == .paneHeld }) {
        .paneHeld
      } else if !unseen.isEmpty {
        .newAsk
      } else if !rotations.subtracting(cuedRotations).isEmpty {
        .rotationFinished
      } else {
        nil
      }
    let visible = showsAsks ? updated.visible(asks) : []
    let unseenIDs = Set(unseen.map(\.id))
    // The top new ask, in the bubble's order: also each ask already waiting at launch, on the first fold.
    let announcement = visible.first { unseenIDs.contains($0.id) }.map {
      CorcBubbleWords.newAskAnnouncement.filled(["words": $0.words])
    }
    return CorcAskFoldResult(
      asks: asks, visible: visible, book: updated, cuedRotations: rotations, newCount: unseen.count, cue: cue,
      announcement: announcement)
  }

  /// Every "Rotated" banner on the board: a rotation that finished (Chase's mapping, plan §4.6: `tiny-hop`). It is
  /// no ask (a status that goes by itself, or on Dismiss when it keeps a note), so the book never holds it; its showing is its identity.
  static func finishedRotations(in sources: AskSources) -> Set<CorcAskID> {
    Set(
      sources.panes.flatMap { pane in
        pane.entries.compactMap { entry -> CorcAskID? in
          guard case .rotation(let state, _) = entry.banner.detail.kind, state == .rotated || state == .rotatedKeepingNote else { return nil }
          return CorcAskFeed.bannerID(entry, pane: pane.id)
        }
      })
  }
}

/// What one fold gives the App.
public struct CorcAskFoldResult: Sendable, Equatable {
  /// Every ask of the snapshot, put off or not: the notice sweep reads these (`CorcNoticeMap.sweep`).
  public let asks: [CorcAsk]
  /// What the bubble shows: by kind, then oldest first, without Later, Dismiss or answered asks.
  public let visible: [CorcAsk]
  /// The book after the snapshot: keep it.
  public let book: CorcAskBook
  /// The finished rotations on the board now: keep them for the next fold.
  public let cuedRotations: Set<CorcAskID>
  /// How many asks are new: the snapshot's ONE sound call (`CorcCuePolicy.newAsksAppeared`) plays at most one chirp.
  public let newCount: Int
  /// The snapshot's one director cue, after `asksWaiting(visible.count)`; nil for none.
  public let cue: CorcAskCue?
  /// What VoiceOver says for this snapshot's new asks (plan §4.7): "New ask: " and the top new ask's words, once per
  /// snapshot, never for an ask shown before; nil with no new ask. Corc's only new-ask announcement.
  public let announcement: String?
}

/// A director cue of the asks (plan §4.6's rows), one per `CorcAskCues` method.
public enum CorcAskCue: Sendable, Equatable, CaseIterable {
  /// `notification`.
  case newAsk
  /// `surprised`: a usage limit, the changed-contract stop or the breaker.
  case paneHeld
  /// `happy`: the owner answered an ask, in the bubble or the banner.
  case askAnswered
  /// `tiny-hop`.
  case rotationFinished
}

extension AskSources {
  /// The next time an ask of this snapshot leaves by itself: the earliest banner expiry still ahead. The board tells
  /// no one when a banner expires (nothing changed), so the App takes a new snapshot then, and the bubble clears an
  /// expired ask on time.
  public var nextExpiry: Date? {
    panes.flatMap(\.entries).compactMap(\.banner.expiresAt).filter { $0 > now }.min()
  }
}
