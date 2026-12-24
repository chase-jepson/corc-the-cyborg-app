import AppKit
import SwiftUI
import XCTest

@testable import CorcAvatarHost

private struct HostedQuestionInput: NSViewRepresentable {
  let field: CorcQuestionInput
  func makeNSView(context: Context) -> CorcQuestionInput { field }
  func updateNSView(_ view: CorcQuestionInput, context: Context) {}
}

private struct HostedAnswer: NSViewRepresentable {
  let answer: CorcAnswerTextView
  func makeNSView(context: Context) -> CorcAnswerTextView { answer }
  func updateNSView(_ view: CorcAnswerTextView, context: Context) {}
}

/// A native question field, answer and three Help controls inside the real panel. The window never reaches screen;
/// FakeKeyWindows supplies only key-window changes. First responders and key dispatch remain AppKit's.
@MainActor
final class CorcPanelKeyboardTransferTests: XCTestCase {
  @MainActor private final class LinkRecorder: NSObject {
    var pressed: [Int] = []
    var keyboardPressed: [Int] = []
    @objc func opened(_ sender: NSButton) { pressed.append(sender.tag) }
  }
  private final class ShownWindow: NSWindow {
    var shown = true
    override var isVisible: Bool { shown }
  }

  private let keys = FakeKeyWindows()
  private var workspace: ShownWindow!
  private var document: NSTextView!
  private var panel: CorcPanelWindow!
  private var bubble: NSView!
  private var field: CorcQuestionInput!
  private var answer: CorcAnswerTextView!
  private var links: [NSButton] = []
  private let linkRecorder = LinkRecorder()
  private var escapes = 0

  override func setUp() async throws {
    _ = NSApplication.shared
    keys.install()
    workspace = ShownWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 600, height: 400),
                            styleMask: [.titled], backing: .buffered, defer: true)
    workspace.isReleasedWhenClosed = false
    document = NSTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    document.string = "private document"
    workspace.contentView?.addSubview(document)
    XCTAssertTrue(workspace.makeFirstResponder(document))
    workspace.makeKey()

    bubble = NSView(frame: CGRect(x: 0, y: 0, width: 260, height: 180))
    field = CorcQuestionInput(frame: CGRect(x: 0, y: 145, width: 250, height: 24))
    field.onFocus = { [unowned self] focused in
      if focused { panel.allowKey() } else { panel.questionFieldBlurred() }
    }
    bubble.addSubview(field)
    answer = CorcAnswerTextView(frame: CGRect(x: 0, y: 100, width: 250, height: 38))
    answer.isEditable = false
    answer.isSelectable = true
    answer.string = "Answer"
    bubble.addSubview(answer)
    links = (0..<3).map { index in
      let button = NSButton(title: "Help \(index + 1)", target: linkRecorder, action: #selector(LinkRecorder.opened(_:)))
      button.tag = index + 1
      button.frame = CGRect(x: 0, y: 65 - index * 30, width: 120, height: 25)
      bubble.addSubview(button)
      return button
    }
    field.nextKeyView = answer
    answer.nextKeyView = links[0]
    links[0].nextKeyView = links[1]
    links[1].nextKeyView = links[2]
    links[2].nextKeyView = field

    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: bubble, avatarHeight: 100)
    content.bubbleContent = bubble.frame.size
    panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    panel.onEscapeFromBubble = { [unowned self] in escapes += 1; panel.disallowKey() }
    workspace.addChildWindow(panel, ordered: .above)
    XCTAssertTrue(panel.focusBubbleTextInput())
    XCTAssertTrue(panel.firstResponder === field.currentEditor())
  }

  override func tearDown() async throws {
    workspace?.removeChildWindow(panel)
    panel?.close()
    workspace?.shown = false
    workspace?.close()
    XCTAssertEqual(FakeKeyWindows.swallowedKeys.count, 0, "a dispatched key fell out of the responder chain")
    keys.uninstall()
  }

  private func keyEvent(_ code: UInt16, _ characters: String,
                        modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
      windowNumber: panel.windowNumber, context: nil,
      characters: modifiers.contains(.shift) && code == 48 ? "\u{19}" : characters,
      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
  }

  private func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws {
    let event = try keyEvent(code, characters, modifiers: modifiers)
    FakeKeyWindows.whileSending(event) { panel.sendEvent(event) }
  }

  /// #82: the first native Tab keeps the panel key while the read-only answer takes focus; another key cannot edit
  /// the old document. Backtab returns to the field. The answer's Escape is an explicit one-turn release.
  func testForwardBacktabAndAnswerEscapeKeepThePrivateDocumentUntouched() throws {
    let before = document.string
    try key(48, "\t")
    XCTAssertTrue(panel.isKeyWindow)
    XCTAssertTrue(panel.firstResponder === answer)
    XCTAssertEqual(document.string, before)
    try key(48, "\t", modifiers: [.shift])
    XCTAssertTrue(panel.firstResponder === field.currentEditor(),
                  "backtab responder: \(String(describing: panel.firstResponder)); field editor: \(String(describing: field.currentEditor()))")
    try key(48, "\t")
    try key(53, "\u{1b}")
    XCTAssertEqual(escapes, 1)
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertTrue(workspace.firstResponder === document)
    XCTAssertEqual(document.string, before)
  }

  /// A focus target that vanishes on a bubble update cannot hold key in an invisible responder.
  func testRemovedAnswerHandsKeyBackOnce() throws {
    try key(48, "\t")
    XCTAssertTrue(panel.firstResponder === answer)
    answer.removeFromSuperview()
    panel.releaseIfBubbleFocusGone()
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertEqual(document.string, "private document")
  }

  /// Backtab from the field starts in the same bubble and leaves the old document alone.
  func testInitialBacktabStaysInBubble() throws {
    try key(48, "\t", modifiers: [.shift])
    XCTAssertTrue(panel.isKeyWindow)
    XCTAssertTrue(panel.firstResponder === links[2],
                  "responder: \(String(describing: panel.firstResponder)); previous: \(String(describing: field.previousValidKeyView))")
    XCTAssertEqual(document.string, "private document")
  }

  /// SwiftUI can rebuild a host's backward key link after its forward links. A missing backlink must still
  /// choose the last AppKit-eligible, shown bubble control, not send the owner's next key to the editor.
  func testInitialBacktabWithMissingBacklinkUsesVisibleKeyLoop() throws {
    links[2].nextKeyView = nil
    XCTAssertNil(field.previousValidKeyView)
    try key(48, "\t", modifiers: [.shift])
    XCTAssertTrue(panel.isKeyWindow)
    XCTAssertTrue(panel.firstResponder === links[2])
    try key(49, " ")
    XCTAssertEqual(linkRecorder.pressed, [3])
    XCTAssertEqual(document.string, "private document")
  }

  /// With no visible next key view, native traversal gives the workspace its key back.
  func testTabWithNoVisibleBubbleTargetHandsKeyBack() throws {
    answer.isHidden = true
    links.forEach { $0.isHidden = true }
    try key(48, "\t")
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertEqual(document.string, "private document")
  }

  /// #82: three real, enabled Help controls stay in the panel's native key loop. Space activates the requested
  /// control without sending a key to the old editor.
  func testThreeHelpControlsStayReachableAndActivateByKeyboard() throws {
    try key(48, "\t") // answer
    for button in links {
      try key(48, "\t")
      XCTAssertTrue(panel.firstResponder === button, "Tab reached \(button.title)")
      XCTAssertTrue(panel.isKeyWindow)
    }
    try key(49, " ")
    XCTAssertEqual(linkRecorder.pressed, [3])
    XCTAssertTrue(links[2].previousValidKeyView === links[1])
    XCTAssertEqual(document.string, "private document")
  }

  private func installSwiftUIBubble() -> (field: CorcQuestionInput, answer: CorcAnswerTextView) {
    workspace.removeChildWindow(panel)
    panel.close()
    // This case replaces the setup panel while it holds the fake key. Establish the same
    // workspace/editor precondition an owner has immediately before opening the new bubble.
    workspace.makeKey()
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertTrue(workspace.firstResponder === document)
    let hostedField = CorcQuestionInput(frame: .zero)
    let hostedAnswer = CorcAnswerTextView(frame: .zero)
    hostedAnswer.isEditable = false
    hostedAnswer.isSelectable = true
    hostedAnswer.string = "Answer"
    let host = CorcBubbleHostingView(bubble: AnyView(VStack {
      HostedQuestionInput(field: hostedField).frame(width: 250, height: 24)
      HostedAnswer(answer: hostedAnswer).frame(width: 250, height: 38)
      VStack {
        ForEach(1...3, id: \.self) { index in
          Button("Help \(index)") { self.linkRecorder.pressed.append(index) }
            .buttonStyle(CorcLinkButtonStyle())
            .corcRevealOnKeyboardFocus()
            .corcFocusedLinkKeys(activate: {
              self.linkRecorder.keyboardPressed.append(index)
              self.linkRecorder.pressed.append(index)
            },
                                 escape: { self.panel.escapeFromBubble() })
            .accessibilityLabel("Open Help: Help \(index)")
        }
      }
      .id([1, 2, 3])
    }.corcBubbleScrollFallback()))
    let content = CorcPanelContentView(avatarView: NSView(), bubbleView: host, avatarHeight: 100)
    content.bubbleContent = CGSize(width: 260, height: 180)
    panel = CorcPanelWindow(contentView: content)
    panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
    content.layoutSubtreeIfNeeded()
    panel.onEscapeFromBubble = { [unowned self] in escapes += 1; panel.disallowKey() }
    hostedField.onFocus = { [unowned self] focused in
      if focused { panel.allowKey() } else { panel.questionFieldBlurred() }
    }
    workspace.addChildWindow(panel, ordered: .above)
    XCTAssertTrue(panel.focusBubbleTextInput())
    XCTAssertTrue(panel.firstResponder === hostedField.currentEditor())
    return (hostedField, hostedAnswer)
  }

  /// The shipped Help controls are SwiftUI buttons in the bubble host. AppKit's selected responder for one must
  /// count as bubble focus even when it is not an NSButton instance.
  func testSwiftUIHelpButtonKeepsPanelKeyAfterNativeAnswer() throws {
    let (hostedField, hostedAnswer) = installSwiftUIBubble()
    // Production leaves key-view ordering to SwiftUI. The offscreen fake key window can establish that
    // initial reverse travel stays in the bubble, but cannot reproduce travel inside a live SwiftUI host.
    try key(48, "\t", modifiers: [.shift])
    XCTAssertTrue(panel.isKeyWindow, "initial backtab kept the bubble key")
    XCTAssertFalse(panel.firstResponder === hostedField.currentEditor())
    XCTAssertEqual(document.string, "private document")
    XCTAssertTrue(panel.focusBubbleTextInput())
    try key(48, "\t")
    XCTAssertTrue(panel.firstResponder === hostedAnswer)
    try key(48, "\t")
    XCTAssertTrue(panel.isKeyWindow, "SwiftUI's selected Help control keeps the panel key")
    XCTAssertTrue(panel.firstResponder is NSView, "SwiftUI installed a native responder")
    XCTAssertFalse(panel.firstResponder === hostedAnswer)
    for index in 1...3 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      try key(49, " ")
      XCTAssertEqual(linkRecorder.pressed.count, index, "Space activates one Help control")
      XCTAssertEqual(linkRecorder.keyboardPressed.count, index, "Space reached the focused-link handler")
      if index < 3 { try key(48, "\t") }
    }
    XCTAssertEqual(Set(linkRecorder.pressed), Set(1...3), "all three SwiftUI Help controls were reachable")
    try key(36, "\r")
    XCTAssertEqual(linkRecorder.pressed.count, 4, "Return activates one focused Help control")
    XCTAssertEqual(linkRecorder.keyboardPressed.count, 4, "Return reached the focused-link handler")
    try key(53, "\u{1b}")
    XCTAssertEqual(escapes, 1, "Escape from a focused Help link closes the question part")
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertTrue(workspace.firstResponder === document)
    XCTAssertEqual(document.string, "private document")
  }

  func testQuestionExitCommandPreservesModifiedEscapeAndAcceptsNativeCancel() throws {
    func escape(_ modifiers: NSEvent.ModifierFlags, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
      try XCTUnwrap(NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    }
    for type: NSEvent.EventType in [.keyDown, .keyUp] {
      XCTAssertTrue(CorcPanelWindow.acceptsQuestionExitCommand(for: try escape([], type: type)))
      XCTAssertTrue(CorcPanelWindow.acceptsQuestionExitCommand(for: try escape(.capsLock, type: type)))
      for flags: NSEvent.ModifierFlags in [[.shift], [.control], [.option], [.command], [.capsLock, .shift]] {
        XCTAssertFalse(CorcPanelWindow.acceptsQuestionExitCommand(for: try escape(flags, type: type)))
      }
    }
    XCTAssertTrue(CorcPanelWindow.acceptsQuestionExitCommand(for: nil))
  }

  /// Modified Help keys fall through to AppKit. Exercise the two production decisions here.
  /// The native traversal and activation tests above cover the handled events.
  func testSwiftUIHelpLinkIgnoresModifiedActivationAndEscape() throws {
    let modified: [(NSEvent.ModifierFlags, EventModifiers)] = [
      ([.shift], .shift), ([.control], .control), ([.option], .option), ([.command], .command),
    ]
    for (modifiers, linkModifiers) in modified {
      XCTAssertFalse(CorcLinkButtonStyle.acceptsFocusedLinkModifiers(linkModifiers))
      XCTAssertFalse(CorcLinkButtonStyle.acceptsFocusedLinkModifiers(linkModifiers.union(.capsLock)))
      let escape = try keyEvent(53, "\u{1b}", modifiers: modifiers)
      XCTAssertFalse(CorcPanelWindow.acceptsQuestionExitCommand(for: escape))
    }
  }

  func testCapsLockAllowsNativeTravelAndFocusedLinkCommands() throws {
    XCTAssertTrue(CorcLinkButtonStyle.acceptsFocusedLinkModifiers(.capsLock))
    let (_, hostedAnswer) = installSwiftUIBubble()
    try key(48, "\t", modifiers: [.capsLock])
    XCTAssertTrue(panel.firstResponder === hostedAnswer)
    try key(48, "\t", modifiers: [.capsLock])
    try key(49, " ", modifiers: [.capsLock])
    XCTAssertEqual(linkRecorder.pressed.count, 1)
    try key(36, "\r", modifiers: [.capsLock])
    XCTAssertEqual(linkRecorder.pressed.count, 2)
    try key(53, "\u{1b}", modifiers: [.capsLock])
    XCTAssertEqual(escapes, 1)
    XCTAssertTrue(workspace.isKeyWindow)
  }

  /// Calling the field delegate with the real field editor lets it reject each command without asking
  /// AppKit to perform the default action for an intentionally unhandled modifier.
  func testModifiedReturnAndEscapeDoNotInvokeQuestionCommands() throws {
    var submissions = 0
    var closes = 0
    field.onSubmit = { _ in submissions += 1; return true }
    field.onEscape = { closes += 1 }
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    for modifiers: NSEvent.ModifierFlags in [[.shift], [.control], [.option], [.command]] {
      panel.dispatchedQuestionKey = try keyEvent(36, "\r", modifiers: modifiers)
      XCTAssertFalse(field.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
      panel.dispatchedQuestionKey = nil

      panel.dispatchedQuestionKey = try keyEvent(53, "\u{1b}", modifiers: modifiers)
      XCTAssertFalse(field.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
      panel.dispatchedQuestionKey = nil
      XCTAssertEqual(submissions, 0)
      XCTAssertEqual(closes, 0)
      XCTAssertTrue(panel.firstResponder === editor)
    }
    XCTAssertTrue(FakeKeyWindows.swallowedKeys.isEmpty)
    XCTAssertEqual(document.string, "private document")
  }

  func testModifiedEscapeDoesNotCloseFromNativeAnswer() throws {
    try key(48, "\t")
    XCTAssertTrue(panel.firstResponder === answer)
    try key(53, "\u{1b}", modifiers: [.shift])
    XCTAssertEqual(escapes, 0)
    XCTAssertTrue(panel.isKeyWindow)
    XCTAssertTrue(panel.firstResponder === answer)
    XCTAssertEqual(document.string, "private document")
  }

  /// A click-style blur outside Tab remains an immediate handback.
  func testNonTabBlurHandsKeyBackImmediately() {
    panel.questionFieldBlurred()
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertFalse(panel.canBecomeKey)
  }

  /// Ask actions and close call the explicit release even after Tab has moved into answer words.
  func testExplicitReleaseFromAnswerIsImmediate() throws {
    try key(48, "\t")
    panel.disallowKey()
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertTrue(workspace.firstResponder === document)
    XCTAssertEqual(document.string, "private document")
  }

  /// An owner click in the workspace takes key without a delayed panel re-key.
  func testClickAwayFromAnswerForgetsKeyboardTravel() throws {
    try key(48, "\t")
    workspace.makeKey()
    XCTAssertTrue(workspace.isKeyWindow)
    XCTAssertNil(panel.windowThatHadKey)
    XCTAssertTrue(workspace.firstResponder === document)
    XCTAssertEqual(document.string, "private document")
  }
}
