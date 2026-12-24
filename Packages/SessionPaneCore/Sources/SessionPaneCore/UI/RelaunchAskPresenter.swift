import SwiftUI

/// Each Relaunch button that asks first, by the session it relaunches: where a Relaunch ask's popover
/// points (Chase's R23) — an exited grid cell's, and a Previous sessions row's. The view that presents
/// the popover reads them above its content colors, so the popover keeps the system's (themes A14.1).
public struct RelaunchButtonAnchors: PreferenceKey {
  public static var defaultValue: [UUID: Anchor<CGRect>] { [:] }

  public static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
    value.merge(nextValue()) { _, newer in newer }
  }
}

/// Presents a Relaunch's popover at the Relaunch button `session` names (`RelaunchButtonAnchors`). Its
/// owner adds it as a background AFTER `.cockpitContentForeground()` (corc LOW-1): a popover inside the
/// content would take the content's three foreground levels — whose third fills a bordered button's
/// bezel — and no SwiftUI value puts three levels back to the system's (`CockpitContentForeground`). So
/// the popover keeps the system's styles, as A14.1 asks, and still points at the button. Only the user
/// (Esc, a click outside) or the owner closes it: `onDismiss` hears the user, with the session whose
/// popover closed. Each session gets a host of its own (`.id(session)`), and the owner closes only that
/// session's ask (review-relaunch2 MED-2): one host for every cell let A's closing popover — a click on
/// B's Relaunch closes it — close the ask that click had just opened about B.
///
/// The host fills its owner — the whole grid, or the whole Agents sheet — so the popover names the
/// button's frame as its attachment rect, in the host's space. Without it, the popover points at the
/// host's bounds: QA pass 9 saw a tile's popover open below the window, at the grid's bottom centre
/// (a `.position` before `.popover` makes a view as big as the grid). It lives here rather than in
/// the app so where the popover points is tested (`RelaunchAskPresenterAnchorTests`).
public struct RelaunchAskPresenter<Content: View>: View {
  private let anchors: [UUID: Anchor<CGRect>]
  /// The session the popover is about; nil while it is closed.
  private let session: UUID?
  private let onDismiss: (_ session: UUID) -> Void
  private let content: () -> Content
  /// Return runs the popover's default button, in the popover or from its sheet (QA pass 9 BUG-3).
  @State private var returnRelay = PopoverReturnRelay()

  public init(
    anchors: [UUID: Anchor<CGRect>], session: UUID?, onDismiss: @escaping (_ session: UUID) -> Void,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.anchors = anchors
    self.session = session
    self.onDismiss = onDismiss
    self.content = content
  }

  public var body: some View {
    GeometryReader { proxy in
      let anchor = session.flatMap { anchors[$0] }
      let frame = anchor.map { proxy[$0] } ?? .zero
      Color.clear
        .popover(
          isPresented: Binding(get: { anchor != nil }, set: { if !$0, let id = session { onDismiss(id) } }),
          attachmentAnchor: .rect(.rect(frame)), arrowEdge: .bottom, content: relayedContent)
        .id(session)
    }
    .background(PopoverOwnerWindowReader(relay: returnRelay))
  }

  /// The popover's content, whose default button's action (`popoverReturnAction`) a plain Return for its
  /// window or its sheet runs while it shows (`PopoverReturnRelay`).
  private func relayedContent() -> some View {
    content().backgroundPreferenceValue(PopoverReturnActionKey.self) { action in
      PopoverReturnRelayAnchor(relay: returnRelay, returnAction: action)
    }
  }
}
