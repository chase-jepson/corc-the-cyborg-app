import AppKit

/// The transparent layer over the web view (plan §4.7): it takes the clicks, the hover and the drags, so the page
/// needs no input code. VoiceOver sees one button named "Corc".
@MainActor
public final class CorcInteractionView: NSView {
  /// A click: mouse down and up with no drag between and no Control held, or VoiceOver's press.
  public var onClick: (() -> Void)?
  /// The pointer entered Corc (wakes him).
  public var onHover: (() -> Void)?
  /// True while the panel floats: a drag moves the panel. Docked, the panel stays in its corner.
  public var allowsDrag = false
  /// The owner's drag of the panel ended (the mouse button is up): once per drag, never for a click.
  public var onDragEnd: (() -> Void)?
  /// True from the start of the owner's drag until its end. The panel keeps its current corner meanwhile.
  public private(set) var isDragging = false

  /// How far the pointer moves, in points, before a press counts as a drag.
  static let dragThreshold: CGFloat = 3
  /// How often the end of a drag is looked for while the button stays down.
  static let dragEndPoll: Duration = .milliseconds(50)

  /// Moves the window for a drag (the system's window drag). Tests replace it.
  var dragWindow: @MainActor (NSWindow?, NSEvent) -> Void = { window, event in window?.performDrag(with: event) }
  /// Whether the left mouse button is down. Tests replace it.
  var isButtonDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }

  private var pressStart: NSPoint?
  private var didDrag = false
  /// The press held Control: a secondary click on macOS, like a right-click. It is never a click; it still drags.
  private var isSecondaryPress = false
  private var hoverArea: NSTrackingArea?
  private var dragEndWait: Task<Void, Never>?

  public override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Corc")
  }

  public required init?(coder: NSCoder) { nil }

  public override var isFlipped: Bool { false }

  /// The shown bubble, which can overlap the clear margin of Corc's frame (F-2). The layer refuses every point inside
  /// its frame, read live so it never goes stale. A press on the bubble's background reaches the host, and SwiftUI's
  /// forwarding in the host's `mouseDown` hit-tests the sibling beneath; if this layer answered, the press would act
  /// as a click or drag of Corc. Hidden or empty (frame zero) refuses nothing.
  weak var refusesPointsIn: NSView?

  public override func hitTest(_ point: NSPoint) -> NSView? {
    if let bubble = refusesPointsIn, !bubble.isHidden, bubble.frame.contains(point) { return nil }
    return super.hitTest(point)
  }

  /// A click on a non-activating panel acts at once, even when the app is in the background.
  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Docked, a press on Corc never brings a window forward (Q1: it raised the workspace window, his parent, above the
  /// app in front). AppKit asks the view under a left mouse-down; true moves its window ordering to the mouse-up, and
  /// `mouseDown` cancels it there (`NSApp.preventWindowOrdering()`). Floating, the panel has no parent: AppKit's own
  /// ordering brings only Corc forward, so a partly covered Corc comes forward when clicked (corc's ruling, ADDENDUM 3).
  public override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { isDocked }

  /// The panel is a child of the workspace window.
  private var isDocked: Bool { window?.parent != nil }

  public override func accessibilityPerformPress() -> Bool {
    onClick?()
    return onClick != nil
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }

  public override func mouseEntered(with event: NSEvent) { onHover?() }

  public override func mouseDown(with event: NSEvent) {
    // Docked, every press: a click, a Control-click and the start of a drag. Its window ordering waits for the
    // mouse-up (`shouldDelayWindowOrdering`), so this is in time.
    if isDocked { NSApp.preventWindowOrdering() }
    pressStart = event.locationInWindow
    didDrag = false
    isSecondaryPress = event.modifierFlags.contains(.control)
  }

  public override func mouseDragged(with event: NSEvent) {
    guard !didDrag, let start = pressStart else { return }
    let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
    guard moved >= Self.dragThreshold else { return }
    // A press that moved is never a click, docked or floating. Docked, it moves nothing either.
    didDrag = true
    guard allowsDrag else { return }
    isDragging = true
    // The system drags the window and sends no mouse up to this view: a drag is never a click.
    dragWindow(window, event)
    waitForDragEnd()
  }

  /// The system drag may return before the drag ends, and sends no mouse up here: the drag has ended when the left
  /// button is up.
  private func waitForDragEnd() {
    dragEndWait?.cancel()
    dragEndWait = Task { @MainActor [weak self] in
      while self?.isButtonDown() == true {
        try? await Task.sleep(for: Self.dragEndPoll)
        if Task.isCancelled { return }
      }
      self?.isDragging = false
      self?.onDragEnd?()
    }
  }

  public override func mouseUp(with event: NSEvent) {
    defer { pressStart = nil }
    guard pressStart != nil, !didDrag, !isSecondaryPress else { return }
    onClick?()
  }
}
