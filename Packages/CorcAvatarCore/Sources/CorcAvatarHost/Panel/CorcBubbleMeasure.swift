import AppKit

/// The bubble's measure chain (plan §4.7). The bubble says its content changed (the shell's
/// `observeContentChanges`, or SwiftUI through the host); one measure runs on the next turn however many changes
/// arrive; the content view takes the size; the owner places the panel again (`onMeasured`).
///
/// Built right after the host and BEFORE the content view and the panel, so no change while they are built is lost.
@MainActor
public final class CorcBubbleMeasure {
  public let host: CorcBubbleHostingView
  /// The panel's content view, set once it is built. A measure before that waits for the next change.
  public weak var content: CorcPanelContentView?
  /// The content view has the new size: place the panel.
  public var onMeasured: (() -> Void)?

  private var isPending = false
  private var isFocusPending = false
  /// Whether the panel is on screen. Tests replace it: their panel is never ordered in.
  var isPanelShown: @MainActor (NSWindow) -> Bool = { $0.isVisible }

  public init(host: CorcBubbleHostingView) {
    self.host = host
    host.onSizeChange = { [weak self] in self?.schedule() }
  }

  /// A change that can change the bubble's size: measure once, on the next turn. Never measures from inside a
  /// view's body.
  public func schedule() {
    guard !isPending else { return }
    isPending = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      isPending = false
      measure()
    }
  }

  /// A click on Corc left the question part open (Chase's ruling, 2026-10-29): the panel takes key AT the click, so a
  /// key typed before the field shows (Return included) reaches the panel, never the pane. After the next measure,
  /// when SwiftUI has built the field and the panel has its size, the cursor goes into the field
  /// (`CorcPanelWindow.focusBubbleTextInput`). The request asks for that measure itself: a click that keeps an open
  /// part open changes no size. False (a click that closed the part) takes no key, and drops a request not carried
  /// out, giving key back.
  public func focusTextInput(_ isWanted: Bool) {
    let panel = content?.window as? CorcPanelWindow
    if isWanted {
      panel?.allowKey()
    } else if isFocusPending {
      panel?.disallowKey()
    }
    isFocusPending = isWanted
    if isWanted { schedule() }
  }

  private func measure() {
    guard let content else { return }
    let measured = host.measuredContent()
    content.bubbleSize = Self.size(for: measured)
    content.bubbleContent = measured
    onMeasured?()
    focusIfPending(in: content)
  }

  /// Carries out a pending request. A drag of Corc under way, or a panel hidden meanwhile, drops it; a dropped request,
  /// or no field to focus, gives key back as any close does (`disallowKey`).
  private func focusIfPending(in content: CorcPanelContentView) {
    guard isFocusPending else { return }
    isFocusPending = false
    guard let panel = content.window as? CorcPanelWindow else { return }
    guard isPanelShown(panel), !content.interaction.isDragging else {
      panel.disallowKey()
      return
    }
    // The content view lays out at its new size first, so the bubble (and its field) is shown when it takes the cursor.
    content.layoutSubtreeIfNeeded()
    if !panel.focusBubbleTextInput() { panel.disallowKey() }
  }

  /// The standard bubble when the content fits it, else the large one.
  static func size(for measured: CGSize?) -> CorcPanelLayout.BubbleSize {
    let standard = CorcPanelLayout.BubbleSize.standard.limit
    let isLarge = measured.map { $0.width > standard.width || $0.height > standard.height } ?? false
    return isLarge ? .large : .standard
  }
}
