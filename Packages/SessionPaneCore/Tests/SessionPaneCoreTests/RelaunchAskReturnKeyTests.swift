import AppKit
import ObjectiveC
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// QA pass 9 BUG-3: Return in the Agents sheet's Relaunch popover did nothing — no Sign In, the popover
/// stayed — while Return in the grid's popover ran Sign In. Root cause (headed 2026-10-07): SwiftUI keeps
/// the popover's `.defaultAction` shortcut in the main window's root hosting view, out of reach while the
/// sheet is the key window. While a popover shows, a plain Return for its window, or for the sheet it
/// hangs on, now runs the action its default button names (`popoverReturnAction`, `PopoverReturnRelay`).
/// `RelaunchAskReturnDispatchTests` covers a key window: one press per Return, and the main window's
/// typing left alone.
///
/// The real presenter, in a window that is never ordered in; `show` is replaced while a test runs, so
/// no popover window opens. The caught popover's content goes into a second such window, standing in
/// for the popover's own. Keys go through `NSApp.sendEvent`, where local monitors run.
@MainActor
final class RelaunchAskReturnKeyTests: XCTestCase {
  /// A window that says it is visible but is never ordered in; a closed popover's says it is not.
  private final class SaysVisibleWindow: QuietWindow {
    var saysVisible = true
    override var isVisible: Bool { saysVisible }
    /// The Agents sheet's window is a sheet on the main window.
    var sheetOwner: NSWindow?
    override var sheetParent: NSWindow? { sheetOwner }
  }

  private final class Presses {
    var signIn = 0
    var relaunch = 0
    var popovers: [NSPopover] = []
  }

  /// The popover's default button, as the app's are built.
  enum DefaultButton {
    /// `.keyboardShortcut(.defaultAction)` and `popoverReturnAction`, as the app's.
    case shortcutAndName
    /// Only `popoverReturnAction`: on screen, from the Agents sheet, the popover's hosting view holds no
    /// shortcut — SwiftUI keeps it in the main window's. Off screen it would keep its own.
    case nameOnly
    /// As the app's, disabled (no folder to sign in from, a Relaunch that can't run).
    case disabled
  }

  /// What the popover shows: the ask's Sign In, or — once newer facts read ready — Relaunch.
  @Observable
  fileprivate final class Shown {
    var isReadyNow = false
  }

  private struct Owner: View {
    let presses: Presses
    let session: UUID
    let isAsked: Bool
    var defaultButton = DefaultButton.shortcutAndName
    var shown = Shown()

    var body: some View {
      VStack {
        Color.gray
          .frame(width: 60, height: 20)
          .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [session: $0] }
        Spacer()
      }
      .frame(width: 480, height: 360)
      .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
        RelaunchAskPresenter(anchors: anchors, session: isAsked ? session : nil, onDismiss: { _ in }) {
          if shown.isReadyNow {
            button("Relaunch") { presses.relaunch += 1 }
          } else {
            button("Sign In to Claude…") { presses.signIn += 1 }
          }
        }
      }
    }

    /// The popover's default button, built as `defaultButton` says.
    @ViewBuilder
    private func button(_ title: String, action: @escaping () -> Void) -> some View {
      switch defaultButton {
      case .shortcutAndName:
        Button(title, action: action).keyboardShortcut(.defaultAction).popoverReturnAction(action).padding()
      case .nameOnly:
        Button(title, action: action).popoverReturnAction(action).padding()
      case .disabled:
        Button(title, action: action).keyboardShortcut(.defaultAction).popoverReturnAction(action).disabled(true)
          .padding()
      }
    }
  }

  private var presses: Presses!
  private var owner: SaysVisibleWindow!
  private var popoverWindow: SaysVisibleWindow!
  private var restoreShow: (() -> Void)?

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    presses = Presses()
    let selector = #selector(NSPopover.show(relativeTo:of:preferredEdge:))
    let method = try XCTUnwrap(class_getInstanceMethod(NSPopover.self, selector))
    let original = method_getImplementation(method)
    let replacement: @convention(block) (NSPopover, NSRect, NSView, NSRectEdge) -> Void = { [presses] popover, _, _, _ in
      presses?.popovers.append(popover)
    }
    let catching = imp_implementationWithBlock(replacement)
    method_setImplementation(method, catching)
    restoreShow = {
      method_setImplementation(method, original)
      imp_removeBlock(catching)
    }
    owner = Self.window(at: CGPoint(x: -10_000, y: -10_000))
    popoverWindow = Self.window(at: CGPoint(x: -10_000, y: -9_000))
  }

  override func tearDown() async throws {
    // Gone before `show` is put back, so nothing presents for real later.
    popoverWindow.contentView = nil
    owner.contentView = nil
    spin()
    restoreShow?()
    try await super.tearDown()
  }

  private static func window(at origin: CGPoint) -> SaysVisibleWindow {
    let window = SaysVisibleWindow(
      contentRect: NSRect(origin: origin, size: CGSize(width: 480, height: 360)), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  private func spin(_ seconds: TimeInterval = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
  }

  /// Shows the popover for a session and puts its content in `popoverWindow`, as the popover's window
  /// would hold it; waits at most 2 s for the show.
  private func showPopover(_ defaultButton: DefaultButton = .shortcutAndName, shown: Shown = Shown()) throws {
    let host = NSHostingView(
      rootView: Owner(presses: presses, session: UUID(), isAsked: true, defaultButton: defaultButton, shown: shown))
    owner.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    let deadline = Date().addingTimeInterval(2)
    while presses.popovers.isEmpty, Date() < deadline {
      spin()
      host.layoutSubtreeIfNeeded()
    }
    let content = try XCTUnwrap(presses.popovers.first?.contentViewController?.view, "no popover shown")
    popoverWindow.contentView = content
    content.layoutSubtreeIfNeeded()
    spin(0.1)
  }

  private func key(
    _ keyCode: UInt16, _ characters: String, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [],
    isARepeat: Bool = false
  ) {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: isARepeat, keyCode: keyCode)
    NSApp.sendEvent(try! XCTUnwrap(event))
    spin()
  }

  private func returnKey(in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false) {
    key(36, "\r", in: window, modifiers: modifiers, isARepeat: isARepeat)
  }

  /// ⟲ BUG-3: Return for the window the popover hangs on — the Agents sheet keeping the key — runs the
  /// popover's default button.
  func testReturnInTheOwnersWindowRunsThePopoversDefaultButton() throws {
    try showPopover()
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))

    returnKey(in: owner)

    XCTAssertEqual(presses.signIn, 1, "Return for the sheet's window did not reach the popover")
  }

  /// ⟲ The root cause (headed 2026-10-07): from the Agents sheet, the popover's hosting view holds no
  /// shortcut — SwiftUI keeps the default button's in the main window's root hosting view, which a
  /// Return to the sheet never reaches. So the relay runs the action the button names; asking the
  /// popover's views to take the key (relay v2) found nothing on screen. Off screen the popover's hosting
  /// view keeps its own shortcut, so this button binds none, as on screen.
  func testReturnFromTheSheetRunsTheNamedActionWithNoShortcutInThePopover() throws {
    try showPopover(.nameOnly)
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))

    returnKey(in: owner)

    XCTAssertEqual(presses.signIn, 1, "Return for the sheet's window did not run the named action")
  }

  /// ⟲ A disabled default button names no action: Return from the sheet runs nothing (Sign In with no
  /// folder to start in, a Relaunch that can't run — review-relaunch2 LOW-1).
  func testADisabledDefaultButtonTakesNoReturn() throws {
    try showPopover(.disabled)
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))

    returnKey(in: owner)

    XCTAssertEqual(presses.signIn, 0, "Return ran a disabled button")
  }

  /// ⟲ The popover's content changes under the user — the ask turns into "… is ready now." with Relaunch
  /// as its default button (review-relaunch2 MED-1): Return runs the button that shows now.
  func testReturnRunsTheDefaultButtonThatShowsNow() throws {
    let shown = Shown()
    try showPopover(shown: shown)
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))

    shown.isReadyNow = true
    spin(0.1)
    returnKey(in: owner)

    XCTAssertEqual(presses.relaunch, 1, "Return did not run the Relaunch that shows now")
    XCTAssertEqual(presses.signIn, 0, "Return ran the ask's Sign In, gone from the popover")
  }

  /// ⟲ Return for the popover's own window runs its default button through the relay too. Off screen
  /// no window is key here, so the key goes no further; one press, not two, with the popover's window
  /// key is `RelaunchAskReturnDispatchTests`.
  func testReturnInThePopoversWindowRunsItsDefaultButton() throws {
    try showPopover()

    returnKey(in: popoverWindow)

    XCTAssertEqual(presses.signIn, 1)
  }

  /// ⟲ Only a plain Return: with ⌘ or ⌥, held down, or any other key, the popover's button stays —
  /// and a Return for an unrelated window is not the popover's.
  func testOtherKeysAndOtherWindowsAreNotThePopovers() throws {
    try showPopover()
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))
    let elsewhere = Self.window(at: CGPoint(x: -10_000, y: -8_000))
    elsewhere.sheetOwner = owner.sheetOwner

    returnKey(in: owner, modifiers: .command)
    returnKey(in: owner, modifiers: .option)
    returnKey(in: owner, isARepeat: true)
    key(53, "\u{1b}", in: owner)
    key(0, "a", in: owner)
    returnKey(in: elsewhere)

    XCTAssertEqual(presses.signIn, 0)
  }

  /// ⟲ review MED-2: Return for a window that is not a sheet — the grid's, with its terminals and editor —
  /// is never the popover's. There the popover's window takes the key by itself.
  func testReturnInAnOwnerThatIsNoSheetIsNotThePopovers() throws {
    try showPopover()

    returnKey(in: owner)

    XCTAssertEqual(presses.signIn, 0)
  }

  /// ⟲ A closed popover takes no Return, even while its content is still in its window, ordered out:
  /// Return for the owner goes where it always went.
  func testAClosedPopoverTakesNoReturn() throws {
    try showPopover()
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))
    popoverWindow.saysVisible = false

    returnKey(in: owner)

    XCTAssertEqual(presses.signIn, 0)
  }

  /// ⟲ The relay listens only while the popover's content is in a window, and knows the owner's window
  /// from a view in it.
  func testTheRelayListensOnlyWhileThePopoverShows() {
    let relay = PopoverReturnRelay()
    let reader = PopoverOwnerWindowReader.Reader(relay: relay)
    let anchor = PopoverReturnRelayAnchor.Anchor(relay: relay)
    XCTAssertFalse(relay.isListening)

    owner.contentView = reader
    popoverWindow.contentView = anchor
    XCTAssertTrue(relay.isListening, "the popover shows")
    XCTAssertTrue(relay.ownsWindow(owner))

    popoverWindow.contentView = nil
    XCTAssertFalse(relay.isListening, "the popover closed")
  }

  /// ⟲ A plain Return or keypad Enter; caps lock and the keypad's own flag do not count as modifiers.
  func testWhatAPlainReturnIs() throws {
    func event(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
          characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: isARepeat, keyCode: keyCode))
    }
    XCTAssertTrue(PopoverReturnRelay.isPlainReturn(try event(36)))
    XCTAssertTrue(PopoverReturnRelay.isPlainReturn(try event(76, .numericPad)))
    XCTAssertTrue(PopoverReturnRelay.isPlainReturn(try event(36, .capsLock)))
    XCTAssertFalse(PopoverReturnRelay.isPlainReturn(try event(36, .shift)))
    XCTAssertFalse(PopoverReturnRelay.isPlainReturn(try event(36, .control)))
    XCTAssertFalse(PopoverReturnRelay.isPlainReturn(try event(36, isARepeat: true)))
    XCTAssertFalse(PopoverReturnRelay.isPlainReturn(try event(49)))
  }
}
