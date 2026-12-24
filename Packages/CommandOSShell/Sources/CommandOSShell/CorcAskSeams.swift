import SwiftUI

/// Corc's integration seams, part 2: the asks (step 6 I0, plan §4.4). Protocols only (see
/// `CorcPanelSeams.swift`). `CorcAsksCore`'s types never cross a seam: the shell does not know them.

/// U2 fills this (`App/Sources/Corc/Bubble/`): takes one asks snapshot from the live services, keeps the
/// book, plays the cues, sweeps the notices, and tells the panel how many asks wait (`CorcActivityReceiving`)
/// and which cues to play (`CorcAskCues`). It also answers `CorcOpenAsksReading` (App side) for U3.
@MainActor
public protocol CorcAsksPublishing: AnyObject {
  /// After launch: start reading the services. Idempotent.
  func start()
  /// At quit (`CorcServices.stop()`, first of its three steps). It returns at once; nothing waits on it.
  func stop()
  /// The banner board (or the other sources) just published or cleared: take a new snapshot. Called on EVERY
  /// publish, not only when the bubble is open, so the notice sweep never misses one (CorcAsksCore README,
  /// contract step 5).
  func sourcesChanged()
}

/// U2 fills this (`App/Sources/Corc/Bubble/`): the bubble the panel shows beside the avatar (asks, then
/// U3's question field and answer view). The panel (U1) embeds it in its content slot. A type-erased view,
/// like the other pane seams: the shell must not know the lane's view type.
@MainActor
public protocol CorcBubbleProviding: AnyObject {
  func bubbleView() -> AnyView
  /// A click on Corc himself, not on the bubble. The bubble opens its question part, or closes it when it is open
  /// with an empty draft and no question waiting; a shown answer closes with it.
  func avatarClicked()
  /// Whether the question part is open. The panel reads it after a click on Corc: open, the cursor goes into the
  /// question field (Chase's ruling, 2026-10-29).
  var isQuestionOpen: Bool { get }
  /// The panel (U1) calls this once, when it embeds the bubble. The bubble calls `onChange` after every change that
  /// can change its size (an ask shown or gone, the question part opened or closed, an answer shown), never from
  /// inside a view's body; the panel then measures the bubble again.
  func observeContentChanges(_ onChange: @escaping @MainActor () -> Void)
}

public extension CorcBubbleProviding {
  /// The I0 stub's default: nothing to open. U2's bubble implements it.
  func avatarClicked() {}
  /// The I0 stub's default: no question part, so a click on Corc never takes key. U2's bubble implements it.
  var isQuestionOpen: Bool { false }
  /// The I0 stub's default: the stub never changes size. U2's bubble implements it.
  func observeContentChanges(_ onChange: @escaping @MainActor () -> Void) {}
}
