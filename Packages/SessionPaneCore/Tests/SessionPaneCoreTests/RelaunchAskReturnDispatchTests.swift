import AppKit
import ObjectiveC
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// `PopoverReturnRelay`'s monitor and what AppKit does with what it passes on, from review-qa9fixes'
/// probes (round 1 HIGH-1: the relay never stopped a Return it took, so one Return could press Sign In
/// twice; MED-2: it took a Return typed into the main window). The monitor's handler is caught as the
/// relay adds it, and AppKit's dispatch is done by hand: off screen no window is key, and
/// `NSApp.sendEvent` delivers a key to no window, even with `keyWindow` faked — a test through it could
/// not see a second press.
@MainActor
final class RelaunchAskReturnDispatchTests: XCTestCase {
  private final class ProbeWindow: QuietWindow {
    override var isVisible: Bool { true }
    /// The Agents sheet's window is a sheet on the main window.
    var sheetOwner: NSWindow?
    override var sheetParent: NSWindow? { sheetOwner }
  }

  private final class Presses {
    var signIn = 0
    var popovers: [NSPopover] = []
  }

  @Observable
  fileprivate final class Ask {
    var session: UUID?
    /// Sign In is off (no folder to start it in).
    var isSignInOff = false
  }

  private struct Owner: View {
    let presses: Presses
    let ask: Ask
    let session: UUID
    let other: UUID

    var body: some View {
      VStack {
        Color.gray
          .frame(width: 60, height: 20)
          .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [session: $0] }
        Color.gray
          .frame(width: 60, height: 20)
          .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [other: $0] }
        Spacer()
      }
      .frame(width: 480, height: 360)
      .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
        RelaunchAskPresenter(anchors: anchors, session: ask.session, onDismiss: { _ in }) {
          let signIn = { presses.signIn += 1 }
          Button("Sign In to Claude…", action: signIn)
            .keyboardShortcut(.defaultAction)
            .popoverReturnAction(signIn)
            .disabled(ask.isSignInOff)
            .padding()
        }
      }
    }
  }

  /// A text view standing in for a terminal or the editor: counts the newlines it is sent.
  private final class Typing: NSTextView {
    var newlines = 0
    override func insertNewline(_ sender: Any?) {
      newlines += 1
      super.insertNewline(sender)
    }
  }

  /// The handler the relay gave `addLocalMonitorForEvents`.
  private typealias Handler = @convention(block) (NSEvent) -> NSEvent?

  private var presses: Presses!
  private var ask: Ask!
  private let session = UUID()
  private let other = UUID()
  private var owner: ProbeWindow!
  private var popoverWindow: ProbeWindow!
  private var host: NSView!
  private var handlers: [AnyObject] = []
  private var restores: [() -> Void] = []

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    presses = Presses()
    ask = Ask()
    try swap(
      NSPopover.self, #selector(NSPopover.show(relativeTo:of:preferredEdge:)), isClassMethod: false,
      with: { [presses] (popover: NSPopover, _: NSRect, _: NSView, _: NSRectEdge) in
        presses?.popovers.append(popover)
      } as @convention(block) (NSPopover, NSRect, NSView, NSRectEdge) -> Void)
    try catchMonitorHandlers()
    owner = Self.window(at: CGPoint(x: -10_000, y: -10_000))
    popoverWindow = Self.window(at: CGPoint(x: -10_000, y: -9_000))
  }

  override func tearDown() async throws {
    // Gone before `show` is put back, so nothing presents for real later.
    popoverWindow.contentView = nil
    owner.contentView = nil
    spin()
    for restore in restores.reversed() { restore() }
    restores = []
    handlers = []
    try await super.tearDown()
  }

  /// Replaces `selector`'s IMP with `block` until tear-down.
  private func swap(_ cls: AnyClass, _ selector: Selector, isClassMethod: Bool, with block: Any) throws {
    let found = isClassMethod ? class_getClassMethod(cls, selector) : class_getInstanceMethod(cls, selector)
    let method = try XCTUnwrap(found, "no \(selector)")
    let original = method_getImplementation(method)
    let replacement = imp_implementationWithBlock(block)
    method_setImplementation(method, replacement)
    restores.append {
      method_setImplementation(method, original)
      imp_removeBlock(replacement)
    }
  }

  /// Notes every handler given to `addLocalMonitorForEvents`, then adds the monitor as usual.
  private func catchMonitorHandlers() throws {
    let selector = #selector(NSEvent.addLocalMonitorForEvents(matching:handler:))
    let method = try XCTUnwrap(class_getClassMethod(NSEvent.self, selector))
    typealias Add = @convention(c) (AnyObject, Selector, UInt64, AnyObject) -> AnyObject?
    let add = unsafeBitCast(method_getImplementation(method), to: Add.self)
    try swap(
      NSEvent.self, selector, isClassMethod: true,
      with: { [weak self] (cls: AnyObject, mask: UInt64, handler: AnyObject) -> AnyObject? in
        self?.handlers.append(handler)
        return add(cls, selector, mask, handler)
      } as @convention(block) (AnyObject, UInt64, AnyObject) -> AnyObject?)
  }

  private static func window(at origin: CGPoint) -> ProbeWindow {
    let window = ProbeWindow(
      contentRect: NSRect(origin: origin, size: CGSize(width: 480, height: 360)), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  private func spin(_ seconds: TimeInterval = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
  }

  /// Shows the popover for `session` and puts its content in `popoverWindow`, as the popover's window
  /// would hold it; with `typing`, the owner's content also holds a text view. Waits at most 2 s.
  @discardableResult
  private func showPopover(typing: Typing? = nil) throws -> NSView {
    let swiftUI = NSHostingView(rootView: Owner(presses: presses, ask: ask, session: session, other: other))
    swiftUI.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    if let typing {
      let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 360))
      container.addSubview(swiftUI)
      typing.frame = NSRect(x: 0, y: 300, width: 200, height: 40)
      container.addSubview(typing)
      owner.contentView = container
    } else {
      owner.contentView = swiftUI
    }
    host = swiftUI
    spin()
    ask.session = session
    let content = try popoverContent(in: popoverWindow)
    return content
  }

  /// The next popover shown, its content put in `window`.
  private func popoverContent(in window: NSWindow) throws -> NSView {
    let deadline = Date().addingTimeInterval(2)
    while presses.popovers.isEmpty, Date() < deadline {
      spin()
      host.layoutSubtreeIfNeeded()
    }
    let content = try XCTUnwrap(presses.popovers.first?.contentViewController?.view, "no popover shown")
    presses.popovers = []
    window.contentView = content
    content.layoutSubtreeIfNeeded()
    spin(0.1)
    return content
  }

  private func key(_ keyCode: UInt16, _ characters: String, in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: keyCode)!
  }

  /// Return through `NSApp.sendEvent`, where the monitors run.
  private func returnKey(in window: NSWindow) {
    NSApp.sendEvent(key(36, "\r", in: window))
    spin()
  }

  /// The relay inside a popover's content.
  private func relay(in content: NSView) -> PopoverReturnRelay? {
    func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    guard let anchor = all(content).first(where: { $0 is PopoverReturnRelayAnchor.Anchor }) else { return nil }
    return Mirror(reflecting: anchor).children.first { $0.label == "relay" }?.value as? PopoverReturnRelay
  }

  // MARK: One press per Return (review HIGH-1)

  /// ⟲ The handler returns nil for a Return the popover took — AppKit then dispatches it no further —
  /// for its sheet's window and for its own, and the event itself for any other key. One monitor.
  func testTheHandlerStopsATakenReturnAndPassesOthersOn() throws {
    try showPopover()
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))
    XCTAssertEqual(handlers.count, 1, "more than one monitor for one popover")
    let handler = unsafeBitCast(try XCTUnwrap(handlers.last), to: Handler.self)

    let fromSheet = handler(key(36, "\r", in: owner))
    let fromPopover = handler(key(36, "\r", in: popoverWindow))
    let letter = key(0, "a", in: owner)
    let fromLetter = handler(letter)
    spin()

    XCTAssertNil(fromSheet, "a Return the popover took goes on to the sheet's window")
    XCTAssertNil(fromPopover, "a Return the popover took goes on to the popover's window: a second press")
    XCTAssertTrue(fromLetter === letter, "another key was stopped")
    XCTAssertEqual(presses.signIn, 2)
  }

  /// ⟲ AppKit's dispatch, by hand: the handler first, then whatever it passes on to the key window — the
  /// popover's, as the grid's popover is on screen. One Return, one Sign In.
  func testDispatchByHandWithThePopoverKeyPressesOnce() throws {
    let content = try showPopover()
    let handler = unsafeBitCast(try XCTUnwrap(handlers.last), to: Handler.self)
    popoverWindow.makeFirstResponder(content)

    if let passed = handler(key(36, "\r", in: popoverWindow)) { popoverWindow.sendEvent(passed) }
    spin()

    XCTAssertEqual(presses.signIn, 1, "one Return pressed Sign In \(presses.signIn) times")
  }

  /// ⟲ A disabled default button names no action, so the relay leaves a Return from the sheet to the
  /// sheet, as before the popover showed: it neither presses nor swallows it.
  func testADisabledDefaultButtonLeavesTheReturnToTheSheet() throws {
    ask.isSignInOff = true
    try showPopover()
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))
    let handler = unsafeBitCast(try XCTUnwrap(handlers.last), to: Handler.self)
    let event = key(36, "\r", in: owner)

    let passed = handler(event)
    spin()

    XCTAssertTrue(passed === event, "the relay swallowed a Return with no default button to run")
    XCTAssertEqual(presses.signIn, 0)
  }

  // MARK: Returns that are not the popover's (review MED-2)

  /// ⟲ The grid's window key with a text view focused — a terminal or the editor — while its popover
  /// shows: the handler passes the Return on, and the text view gets it, never Sign In. Dispatched by
  /// hand: off screen `NSApp.sendEvent` does not deliver a key to the window the faked getter names.
  func testAReturnTypedInTheGridsWindowIsTheTextViews() throws {
    let typing = Typing(frame: .zero)
    try showPopover(typing: typing)
    let handler = unsafeBitCast(try XCTUnwrap(handlers.last), to: Handler.self)
    XCTAssertTrue(owner.makeFirstResponder(typing))
    let event = key(36, "\r", in: owner)

    let passed = handler(event)
    if let passed { owner.sendEvent(passed) }
    spin()

    XCTAssertTrue(passed === event, "the relay stopped a Return typed into the grid's window")
    XCTAssertEqual(presses.signIn, 0, "the relay took a Return typed into the grid's window")
    XCTAssertEqual(typing.newlines, 1, "the text view did not get its Return")
  }

  /// ⟲ The sheet key with an input method's composition open: Return commits it, never presses Sign In.
  func testAReturnDuringACompositionInTheSheetIsNotThePopovers() throws {
    let typing = Typing(frame: .zero)
    try showPopover(typing: typing)
    owner.sheetOwner = Self.window(at: CGPoint(x: -10_000, y: -7_000))
    XCTAssertTrue(owner.makeFirstResponder(typing))
    typing.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(typing.hasMarkedText(), "precondition: a composition")

    returnKey(in: owner)

    XCTAssertEqual(presses.signIn, 0, "Return during a composition pressed Sign In")
  }

  // MARK: While it shows

  /// ⟲ The monitor goes once the popover's content leaves its window (the popover closed).
  func testTheMonitorGoesWhenThePopoverCloses() throws {
    let content = try showPopover()
    let relay = try XCTUnwrap(relay(in: content), "no relay in the popover's content")
    XCTAssertTrue(relay.isListening)

    popoverWindow.contentView = nil
    spin()

    XCTAssertFalse(relay.isListening, "the monitor outlived the popover")
  }

  /// ⟲ An ask moving from A to B keeps one relay (the presenter's), listening for B once A's popover has
  /// gone, and stopping when B's goes.
  func testOneRelayFollowsTheAskFromOneSessionToAnother() throws {
    let contentA = try showPopover()
    let relay = try XCTUnwrap(relay(in: contentA))

    ask.session = other
    let second = Self.window(at: CGPoint(x: -10_000, y: -8_000))
    let contentB = try popoverContent(in: second)
    XCTAssertTrue(self.relay(in: contentB) === relay, "a relay per popover")
    popoverWindow.contentView = nil
    spin()

    XCTAssertTrue(relay.isListening, "A's popover closing stopped B's relay")
    returnKey(in: second)
    XCTAssertEqual(presses.signIn, 1)
    second.contentView = nil
    spin()
    XCTAssertFalse(relay.isListening)
  }
}
