import AppKit
import SwiftUI

/// Return in a shown Relaunch popover runs the popover's default button (Sign In, Relaunch), as it does
/// in any Mac popover (QA pass 9 BUG-3). From the Agents sheet, Return did nothing. Root cause, proved
/// headed 2026-10-07: in Corc, SwiftUI keeps a popover's `.defaultAction` shortcut in the main
/// window's root hosting view, not in the popover's — the popover's hosting view has no shortcut
/// handler at all, and the sheet's holds none of the popover's. From the grid that works: the main
/// window stays the key window while its popover shows. From the Agents sheet it never can: the sheet
/// is the key window, so a Return goes to the sheet and the popover and never reaches the main window's
/// shortcuts. (Off screen the popover's hosting view keeps its own shortcut, so a test that sends it the
/// key passes either way.) So the default button names its action (`popoverReturnAction`), and while the
/// popover shows, a plain Return runs that action when the key goes to:
/// - the popover's own window, once, never also through the window;
/// - the window it hangs on, only when that window is a sheet (the Agents sheet). Never the main
///   window: there a terminal's or the editor's Return is the user's (review MED-2), and the grid's
///   popover takes Return through SwiftUI.
/// Never while an input method holds marked text in that window: Return commits it. Never while the
/// default button is disabled. Anything the relay does not take goes on as before.
@MainActor
final class PopoverReturnRelay {
  /// The window the popover hangs on: the Sessions grid's, or the Agents sheet's. Only a sheet's
  /// Returns are relayed.
  fileprivate weak var ownerWindow: NSWindow?
  /// A view inside the popover's content, while it shows: its window is the popover's, and it holds the
  /// action the content's default button names.
  private weak var content: PopoverReturnRelayAnchor.Anchor?
  /// Removed when the content closes, or when the relay goes.
  nonisolated(unsafe) private var monitor: Any?

  deinit {
    if let monitor {
      NSEvent.removeMonitor(monitor)
    }
  }

  /// The popover shows: a plain Return for its window, or for its sheet, goes to its content first.
  var isListening: Bool { monitor != nil }

  /// `window` is the one the popover hangs on.
  func ownsWindow(_ window: NSWindow) -> Bool {
    ownerWindow === window
  }

  fileprivate func ownerMoved(to window: NSWindow?) {
    ownerWindow = window
  }

  /// The popover's content went into a window (it shows) or left it (it closed).
  fileprivate func contentMoved(_ anchor: PopoverReturnRelayAnchor.Anchor) {
    guard anchor.window != nil else { return contentGone(anchor) }
    content = anchor
    start()
  }

  /// The popover's content closed: only the content listening now stops the relay.
  fileprivate func contentGone(_ anchor: PopoverReturnRelayAnchor.Anchor) {
    guard content === anchor else { return }
    content = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  private func start() {
    guard monitor == nil else { return }
    // The handler's nil stops the key: a Return the popover took goes nowhere else (review HIGH-1:
    // `self?.relay(event) ?? event` turned that nil back into the event, and one Return pressed twice).
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return relay(event)
    }
  }

  /// nil when `event` ran the popover's default button. A closed popover's window, ordered out, takes
  /// nothing; nor does a popover whose default button is disabled.
  private func relay(_ event: NSEvent) -> NSEvent? {
    guard Self.isPlainReturn(event), let content, let popover = content.window, popover.isVisible,
      let window = event.window, window === popover || (window === ownerWindow && window.sheetParent != nil),
      !Self.isComposing(in: window), let action = content.returnAction
    else { return event }
    action()
    return nil
  }

  /// An input method holds marked text there: Return commits it, and is never the popover's.
  private static func isComposing(in window: NSWindow) -> Bool {
    (window.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
  }

  /// Return or keypad Enter, with no modifier that changes it, not held down.
  static func isPlainReturn(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, !event.isARepeat, event.keyCode == returnKey || event.keyCode == enterKey
    else { return false }
    let ignored: NSEvent.ModifierFlags = [.capsLock, .numericPad, .function]
    return event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(ignored).isEmpty
  }

  private static let returnKey: UInt16 = 36
  private static let enterKey: UInt16 = 76
}

/// What a plain Return runs in a shown popover from a sheet: its default button's action
/// (`popoverReturnAction`).
struct PopoverReturnAction {
  let run: () -> Void
}

/// The action a popover's default button names, from its content up to the relay's anchor. One default
/// button per popover: the first one named wins.
struct PopoverReturnActionKey: PreferenceKey {
  static var defaultValue: PopoverReturnAction? { nil }

  static func reduce(value: inout PopoverReturnAction?, nextValue: () -> PopoverReturnAction?) {
    value = value ?? nextValue()
  }
}

extension View {
  /// The popover's default button — the one with `.keyboardShortcut(.defaultAction)` — names its action,
  /// so a Return from the Agents sheet runs it too (`PopoverReturnRelay`, BUG-3): SwiftUI's own shortcut
  /// never fires there. Put it before the button's `.disabled`: a disabled button names no action.
  public func popoverReturnAction(_ action: @escaping () -> Void) -> some View {
    modifier(PopoverReturnActionName(action: action))
  }
}

/// Names `action` while the button it modifies is enabled: inside the button's `.disabled`, it reads the
/// button's own state.
private struct PopoverReturnActionName: ViewModifier {
  let action: () -> Void
  @Environment(\.isEnabled) private var isEnabled

  func body(content: Content) -> some View {
    content.preference(key: PopoverReturnActionKey.self, value: isEnabled ? PopoverReturnAction(run: action) : nil)
  }
}

/// Tells the relay which window the popover hangs on: the owner's side of `PopoverReturnRelay`.
struct PopoverOwnerWindowReader: NSViewRepresentable {
  let relay: PopoverReturnRelay

  func makeNSView(context: Context) -> Reader {
    Reader(relay: relay)
  }

  func updateNSView(_ reader: Reader, context: Context) {}

  final class Reader: NSView {
    private let relay: PopoverReturnRelay

    init(relay: PopoverReturnRelay) {
      self.relay = relay
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
      fatalError("not from a nib")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      nil
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      relay.ownerMoved(to: window)
    }
  }
}

/// Sits in the popover's content: the relay listens while it is in the popover's window, and runs the
/// action the content's default button names.
struct PopoverReturnRelayAnchor: NSViewRepresentable {
  let relay: PopoverReturnRelay
  let returnAction: PopoverReturnAction?

  func makeNSView(context: Context) -> Anchor {
    let anchor = Anchor(relay: relay)
    anchor.returnAction = returnAction?.run
    return anchor
  }

  func updateNSView(_ anchor: Anchor, context: Context) {
    anchor.returnAction = returnAction?.run
  }

  static func dismantleNSView(_ anchor: Anchor, coordinator: ()) {
    anchor.relay.contentGone(anchor)
  }

  final class Anchor: NSView {
    fileprivate let relay: PopoverReturnRelay
    /// The default button's action while it is enabled; nil otherwise.
    fileprivate(set) var returnAction: (() -> Void)?

    init(relay: PopoverReturnRelay) {
      self.relay = relay
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
      fatalError("not from a nib")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      nil
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      relay.contentMoved(self)
    }
  }
}
