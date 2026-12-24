import AppKit

/// Corc's one panel (plan §4.7): non-activating, borderless, transparent. The question field takes key on a press
/// or a click on Corc that opens it. Native Tab travel can then keep key within the shown bubble. An explicit close
/// gives key back, so typing never leaves a pane by surprise. The panel stays out of the Window menu and ⌘` cycling.
///
/// The window settings live here, not in the App, so `CorcPanelWindowTests` can read them off a real instance.
@MainActor
public final class CorcPanelWindow: NSPanel {
  /// The window that was key when the field took key, to hand key back to. Cleared whenever key leaves the panel.
  public internal(set) weak var windowThatHadKey: NSWindow?
  /// The text input that had the cursor in `windowThatHadKey` (the field, not its field editor), and its selection,
  /// to give the cursor back if that window lost it meanwhile. Cleared with the window.
  weak var inputThatHadCursor: NSView?
  var selectionThatHadCursor = NSRange(location: 0, length: 0)
  private struct DockedKeyBorrow {
    let application: NSRunningApplication
    weak var parent: NSWindow?
  }

  private var dockedKeyBorrow: DockedKeyBorrow?
  private var closingQuestionWithEscape = false
  private var isKeyAllowed = false
  private var questionFieldEditor: CorcQuestionFieldEditor?
  private weak var questionField: CorcQuestionInput?
  private var isDispatchingQuestionTab = false
  private var blurredDuringQuestionTab = false
  private var hasKeyboardBubbleFocus = false
  /// The exact event currently being sent into native controls in this panel. Command callbacks do not receive it.
  var dispatchedQuestionKey: NSEvent?
  /// The panel stopped being key (the owner clicked a pane or another window, or the field was done): the owner of
  /// the question field must treat it as not in use, since the field's own focus state may stay set.
  public var onResignKey: (() -> Void)?
  /// Escape from a keyboard-focused answer uses the same close route as Escape from the question field.
  public var onEscapeFromBubble: (() -> Void)?
  /// Whether Corc's app is the active app, as the system sees it. AppKit's own `NSApp.isActive` turns true while a
  /// non-activating panel is key, so it cannot tell. Tests replace it.
  var isAppActive: @MainActor () -> Bool = {
    NSRunningApplication.current.isActive
      || NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
  }
  /// Orders the panel out and back in so key leaves it (`orderOutAndBackInNow`). Tests replace it: a window ordered
  /// in would reach the screen.
  var orderOutAndBackIn: @MainActor (CorcPanelWindow) -> Void = { $0.orderOutAndBackInNow() }

  var foregroundApplication: @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
  var releaseDockedKey: @MainActor (CorcPanelWindow) -> Void = { $0.releaseDockedKeyNow() }

  public init(contentView: NSView) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    self.contentView = contentView
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    isMovableByWindowBackground = false
    animationBehavior = .none
    isExcludedFromWindowsMenu = true
    // AppKit's own key change for a press (a lost click-ordering race, every floating press, a press on SwiftUI's
    // AppKit views in the bubble) makes the panel key only for a view that needs it: a text input. Our own
    // allowKey() and makeKey() are not affected.
    becomesKeyOnlyIfNeeded = true
    apply(.hidden)
  }

  /// Key only for the question field. A drag, a hover or a right-click on Corc never makes the panel key; a click on
  /// him does only when it leaves the question part open.
  public override var canBecomeKey: Bool { isKeyAllowed }
  public override var canBecomeMain: Bool { false }

  /// AppKit routes presses after editing begins to the field editor. Substitute one only for the question field,
  /// so the editor itself can delay docked ordering without changing other text inputs or the floating panel.
  public override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
    guard let field = object as? CorcQuestionInput, field.identifier == CorcQuestionField.editorIdentifier else {
      return super.fieldEditor(createFlag, for: object)
    }
    if questionFieldEditor == nil && createFlag {
      questionFieldEditor = CorcQuestionFieldEditor(frame: .zero)
    }
    questionField = field
    questionFieldEditor?.onInputChange = { [weak field] editor in field?.editorInputChanged(editor) }
    return questionFieldEditor
  }

  /// The level and the Spaces behavior for a placement. Docked: a child window follows its parent's level and
  /// Space. Floating: on all Spaces and beside full-screen apps, above other windows only when Always on top is on.
  public func apply(_ placement: CorcPanelPlacement) {
    switch placement {
    case .hidden, .docked:
      level = .normal
      collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    case .floating(let onTop):
      level = onTop ? .floating : .normal
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }
  }

  /// `takesKey` decides; the press itself goes on as usual (a button in the bubble acts on the first click).
  public override func sendEvent(_ event: NSEvent) {
    let previousKey = dispatchedQuestionKey
    dispatchedQuestionKey = event.type == .keyDown ? event : nil
    defer { dispatchedQuestionKey = previousKey }
    if event.type == .scrollWheel, bubbleWheelAtInnerEdge(event) { return }
    if Self.takesKey(eventType: event.type, hit: bubbleHit(event)) { allowKey() }
    let modifiers = Self.questionModifiers(event)
    if event.type == .keyDown, event.keyCode == 53,
      modifiers.isEmpty,
      hasKeyboardBubbleFocus, hasVisibleBubbleResponder(),
      !(firstResponder is NSText), !(firstResponder is NSTextField) {
      escapeFromBubble()
      return
    }
    let isTab = event.type == .keyDown && event.keyCode == 48
      && (modifiers.isEmpty || modifiers == [.shift])
    // SwiftUI's host owns travel among its buttons. In particular, AppKit sends reverse travel from the last
    // button through the middle to the first when it receives the original Shift-Tab event.
    if isTab, hasKeyboardBubbleFocus, hasVisibleBubbleResponder() {
      if modifiers == [.shift], firstResponder is CorcAnswerTextView {
        // The selectable answer is an AppKit text view. Its native predecessor is the question field;
        // the field editor is not itself in the key-view loop.
        selectPreviousKeyView(nil)
      } else {
        super.sendEvent(event)
      }
      hasKeyboardBubbleFocus = hasVisibleBubbleResponder()
      if !hasKeyboardBubbleFocus && firstResponder !== questionFieldEditor { disallowKey() }
      return
    }
    let traversing = isTab && firstResponder === questionFieldEditor && isKeyWindow
    if traversing { isDispatchingQuestionTab = true }
    if traversing && event.modifierFlags.contains(.shift) && questionFieldEditor?.hasMarkedText() != true {
      // The field editor itself is not in the key-view loop. AppKit's eligible predecessor is normally
      // enough. SwiftUI can leave that back-link unset while its host rebuilds; its forward key loop still
      // contains the visible controls, so take the last one in this bubble before handing key away.
      if let field = questionField,
        let target = [field.previousValidKeyView, lastBubbleKeyView(after: field)]
          .compactMap({ $0 }).first(where: isVisibleBubbleKeyView) {
        _ = makeFirstResponder(target)
      } else {
        disallowKey()
      }
    } else {
      super.sendEvent(event)
    }
    if traversing {
      isDispatchingQuestionTab = false
      if blurredDuringQuestionTab {
        blurredDuringQuestionTab = false
        hasKeyboardBubbleFocus = hasVisibleBubbleResponder()
        if !hasKeyboardBubbleFocus { disallowKey() }
      }
    }
  }

  /// SwiftUI can issue its enclosing exit command even when its focused Help link ignores Shift-Escape.
  /// Native cancellation from a menu or assistive action still closes the question.
  public static func acceptsQuestionExitCommand(for event: NSEvent?) -> Bool {
    guard let event, event.type == .keyDown || event.type == .keyUp, event.keyCode == 53 else { return true }
    return questionModifiers(event).isEmpty
  }

  static func questionModifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
    event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
  }

  /// A normal blur hands key back at once. During native Tab travel, AppKit must finish choosing its next key view
  /// first; only a responder still inside the shown bubble may keep the panel key.
  public func questionFieldBlurred() {
    if isDispatchingQuestionTab {
      blurredDuringQuestionTab = true
    } else if !hasKeyboardBubbleFocus || !hasVisibleBubbleResponder() {
      disallowKey()
    }
  }

  /// Called after a bubble layout change: a removed or hidden keyboard target cannot keep the panel key.
  public func releaseIfBubbleFocusGone() {
    if hasKeyboardBubbleFocus && !hasVisibleBubbleResponder() { disallowKey() }
  }

  private func hasVisibleBubbleResponder() -> Bool {
    guard isKeyWindow, let view = firstResponder as? NSView else { return false }
    return isVisibleBubbleKeyView(view)
  }

  private func isVisibleBubbleKeyView(_ view: NSView) -> Bool {
    guard
      let content = contentView as? CorcPanelContentView, !content.bubbleView.isHidden,
      view !== content.bubbleView, view !== questionFieldEditor,
      view.window === self,
      view.isDescendant(of: content.bubbleView), !view.isHiddenOrHasHiddenAncestor,
      view.acceptsFirstResponder
    else { return false }
    return true
  }

  /// The final AppKit-eligible key view in the shown bubble, if a native field's predecessor link is missing.
  /// Walk only the current window's key loop and stop on a repeated view; this does not make hidden buttons
  /// focusable or override the system Keyboard navigation setting.
  private func lastBubbleKeyView(after field: NSView) -> NSView? {
    var seen = Set<ObjectIdentifier>([ObjectIdentifier(field)])
    var candidate = field.nextValidKeyView
    var last: NSView?
    for _ in 0..<128 {
      guard let view = candidate, seen.insert(ObjectIdentifier(view)).inserted else { break }
      if isVisibleBubbleKeyView(view) { last = view }
      candidate = view.nextValidKeyView
    }
    return last
  }

  /// The answer's native text view forwards Escape here. Close is explicit and always releases key.
  public func escapeFromBubble() { onEscapeFromBubble?() }

  /// A SwiftUI inner ScrollView takes the wheel before the bubble host can see it. At its outward edge, let one
  /// ordinary vertical wheel event move the outer bubble instead. While the inner can move, or neither can, AppKit
  /// gets the whole event unchanged. Trackpad phases stay native: their target can outlive the pointer's hit view.
  private func bubbleWheelAtInnerEdge(_ event: NSEvent) -> Bool {
    guard event.phase.isEmpty, event.momentumPhase.isEmpty,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty,
      event.scrollingDeltaX == 0,
      let content = contentView as? CorcPanelContentView,
      let host = content.bubbleView as? CorcBubbleHostingView,
      let hit = bubbleHit(event), !Self.isTextInput(hit)
    else { return false }

    var ancestor: NSView? = hit
    while let view = ancestor, !(view is NSScrollView) {
      if view is NSScroller { return false }
      ancestor = view.superview
    }
    guard let inner = ancestor as? NSScrollView, inner.isDescendant(of: host) else { return false }

    let travel = CorcBubbleHostingView.wheelTravel(event)
    guard travel != 0, !Self.innerCanScroll(inner, toward: travel) else { return false }
    let outer = host.scroll
    guard travel > 0 ? outer.offset < outer.overflow : outer.offset > 0 else { return false }
    return outer.scroll(by: travel)
  }

  /// Whether the document has room in the wheel's direction. AppKit documents can be flipped (SwiftUI's are) or
  /// unflipped, so the same visual direction can increase or decrease the document's Y coordinate.
  static func innerCanScroll(_ inner: NSScrollView, toward travel: CGFloat) -> Bool {
    guard let document = inner.documentView else { return false }
    let visible = inner.documentVisibleRect
    guard visible.height > 0 else { return true } // Not laid out: leave native dispatch in charge.
    let bounds = document.bounds
    let edge: CGFloat = 0.01
    guard bounds.height > visible.height + edge else { return false }
    if document.isFlipped {
      return travel > 0 ? visible.maxY < bounds.maxY - edge : visible.minY > bounds.minY + edge
    }
    return travel > 0 ? visible.minY > bounds.minY + edge : visible.maxY < bounds.maxY - edge
  }

  /// The presses that can make the panel key. A key event never does.
  static let keyTakingPresses: Set<NSEvent.EventType> = [.leftMouseDown, .rightMouseDown]

  /// Whether an event makes the panel key: a mouse press whose hit view in the bubble is a text input (U3's question
  /// field), so the field can take focus from the click. A press on a button or on words that are not an input, and
  /// every key event, never does: the owner's next keys stay where they were. A press on Corc himself (`hit` is nil)
  /// never does here either: only the click it may end in does, through `focusBubbleTextInput`.
  static func takesKey(eventType: NSEvent.EventType, hit: NSView?) -> Bool {
    keyTakingPresses.contains(eventType) && hit.map { isTextInput($0) } == true
  }

  /// An editable text field or text view, or a view inside one (the field editor of a field being edited).
  static func isTextInput(_ view: NSView) -> Bool {
    var candidate: NSView? = view
    while let current = candidate {
      if let field = current as? NSTextField { return field.isEditable && field.isEnabled }
      if let text = current as? NSText { return text.isEditable }
      candidate = current.superview
    }
    return false
  }

  /// The deepest view under a press when it lies in the shown bubble; nil for a press on Corc or anywhere else.
  func bubbleHit(_ event: NSEvent) -> NSView? {
    guard let content = contentView as? CorcPanelContentView, !content.bubbleView.isHidden,
      let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)),
      hit === content.bubbleView || hit.isDescendant(of: content.bubbleView)
    else { return nil }
    return hit
  }

  /// AppKit calls this when key leaves the panel: the field is done or the owner clicked elsewhere.
  public override func resignKey() {
    dockedKeyBorrow = nil
    closingQuestionWithEscape = false
    super.resignKey()
    isKeyAllowed = false
    isDispatchingQuestionTab = false
    blurredDuringQuestionTab = false
    hasKeyboardBubbleFocus = false
    windowThatHadKey = nil
    inputThatHadCursor = nil
    onResignKey?()
  }

  /// Lets the panel become key and takes key, remembering the window that had it and the text input with its
  /// cursor.
  public func allowKey() {
    let current = NSApp.keyWindow
    if !isKeyAllowed, !isKeyWindow, current == nil, let parent, !isAppActive(),
      let foreground = foregroundApplication(), !foreground.isTerminated, foreground != .current {
      dockedKeyBorrow = DockedKeyBorrow(application: foreground, parent: parent)
    }
    if let current, current !== self {
      windowThatHadKey = current
      let cursor = Self.cursor(of: current.firstResponder)
      inputThatHadCursor = cursor?.input
      selectionThatHadCursor = cursor?.selection ?? NSRange(location: 0, length: 0)
    }
    isKeyAllowed = true
    makeKey()
    if !isKeyWindow { dockedKeyBorrow = nil }
  }

  /// The native field's actual Escape can release the keyboard borrowed from the foreground app.
  /// The close must release key synchronously. A cancelled close leaves subsequent blur or Tab alone.
  func closeQuestionWithEscape(_ close: () -> Void) {
    closingQuestionWithEscape = true
    defer { closingQuestionWithEscape = false }
    close()
  }

  /// The field is done: gives key back the AppKit way, by making the window that had it key again (AppKit then
  /// calls `resignKey()`; the panel never calls it itself). When no window of ours had key because another app was in
  /// front, and no other window of ours could take key, the floating panel goes out and back in so that app takes its
  /// keys back (lane-focus item 4). Escape in a docked question can return key to the original foreground app while
  /// keeping both Corc windows in place. If neither handback applies, key leaves at the owner's next click elsewhere.
  /// A window that gets key back gets its cursor back too (`giveCursorBack`).
  public func disallowKey() {
    isKeyAllowed = false
    isDispatchingQuestionTab = false
    blurredDuringQuestionTab = false
    hasKeyboardBubbleFocus = false
    let escapedBorrow = closingQuestionWithEscape ? dockedKeyBorrow : nil
    dockedKeyBorrow = nil
    closingQuestionWithEscape = false
    let previous = windowThatHadKey
    let input = inputThatHadCursor
    windowThatHadKey = nil
    inputThatHadCursor = nil
    let active = isAppActive()
    let otherWindows = NSApp.windows.filter { $0 !== self }
    if let escapedBorrow, let parent, parent === escapedBorrow.parent,
      Self.handsKeyBack(isVisible: parent.isVisible, isMiniaturized: parent.isMiniaturized), parent.canBecomeKey,
      !escapedBorrow.application.isTerminated, escapedBorrow.application == foregroundApplication(),
      Self.returnsKeyToTheAppInFront(isKey: isKeyWindow, hadWindowToHandBack: previous != nil, isAppActive: active,
        otherWindows: otherWindows.filter { $0 !== parent }.map(KeyCandidate.init)) {
      releaseDockedKey(self)
      return
    }
    let toTheAppInFront = Self.returnsKeyToTheAppInFront(
      isKey: isKeyWindow, hadWindowToHandBack: previous != nil, isAppActive: active,
      otherWindows: otherWindows.map(KeyCandidate.init))
    if toTheAppInFront {
      orderOutAndBackIn(self)
      return
    }
    guard isKeyWindow, let previous, Self.handsKeyBack(isVisible: previous.isVisible, isMiniaturized: previous.isMiniaturized)
    else { return }
    previous.makeKey()
    if let input { giveCursorBack(to: input, in: previous) }
  }

  /// The text input a first responder stands for, and its selection: a field editor stands for its field. Nil for
  /// anything else (a terminal, a list, the window itself).
  static func cursor(of responder: NSResponder?) -> (input: NSView, selection: NSRange)? {
    guard let text = responder as? NSTextView, text.isEditable else { return nil }
    let selection = (text as NSText).selectedRange
    guard text.isFieldEditor else { return (text, selection) }
    return (text.delegate as? NSTextField).map { ($0, selection) }
  }

  /// Puts the cursor back in the input that had it, where it was, when its window lost it while the panel was key
  /// (Q1 (d2): Settings got key back with no field focused). Only by the rule in `givesCursorBack`.
  private func giveCursorBack(to input: NSView, in window: NSWindow) {
    guard Self.givesCursorBack(firstResponder: window.firstResponder, window: window, input: input),
      window.makeFirstResponder(input)
    else { return }
    let editor = (input as? NSTextField)?.currentEditor() ?? input as? NSText
    guard let editor else { return }
    let length = (editor.string as NSString).length
    let location = min(selectionThatHadCursor.location, length)
    editor.selectedRange = NSRange(location: location, length: min(selectionThatHadCursor.length, length - location))
  }

  /// Whether the cursor goes back: the input is still in that window, shown and able to take text, and the window
  /// lost its cursor (nothing, the window itself or a view around the input has it). A cursor that moved to another
  /// view stays there.
  static func givesCursorBack(firstResponder: NSResponder?, window: NSWindow, input: NSView) -> Bool {
    guard input.window === window, !input.isHiddenOrHasHiddenAncestor, isTextInput(input) else { return false }
    guard let firstResponder, firstResponder !== window else { return true }
    guard let view = firstResponder as? NSView, view !== input else { return false }
    return input.isDescendant(of: view)
  }

  /// What the rule reads of another window of the app.
  struct KeyCandidate: Equatable {
    let isVisible: Bool
    let isMiniaturized: Bool
    let canBecomeKey: Bool

    init(isVisible: Bool, isMiniaturized: Bool, canBecomeKey: Bool) {
      self.isVisible = isVisible
      self.isMiniaturized = isMiniaturized
      self.canBecomeKey = canBecomeKey
    }

    init(_ window: NSWindow) {
      self.init(isVisible: window.isVisible, isMiniaturized: window.isMiniaturized, canBecomeKey: window.canBecomeKey)
    }
  }

  /// Whether a close sends key back to the app in front by ordering the panel out and back in (lane-focus item 4,
  /// corc's ruling): only while the panel is key, no window of ours had key when the field took it, Corc's app is not
  /// active, and no other window of ours could take key. AppKit believes the app is active while the panel is key, so
  /// it could make such a window key when the panel goes out: keys in a Corc pane. Anything else keeps the hand-back.
  static func returnsKeyToTheAppInFront(
    isKey: Bool, hadWindowToHandBack: Bool, isAppActive: Bool, otherWindows: [KeyCandidate]
  ) -> Bool {
    guard isKey, !hadWindowToHandBack, !isAppActive else { return false }
    return !otherWindows.contains { $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey }
  }

  /// The app in front never stopped being active, so it takes key focus back when the key panel leaves the screen.
  /// The panel comes straight back, and no window is made key or main. Floating only: a docked panel's parent could
  /// take key, so the rule never sends one here, and this does nothing for it, nor for a panel already off screen.
  func orderOutAndBackInNow() {
    guard parent == nil, isVisible else { return }
    orderOut(nil)
    orderFrontRegardless()
  }

  /// AppKit returns borrowed keyboard focus when a nonactivating key panel orders out. Use a transparent,
  /// short-lived panel beneath the docked avatar so its workspace never has to move or take key.
  private func releaseDockedKeyNow() {
    guard isVisible else { return }
    let helper = DockedKeyReleasePanel(contentRect: NSRect(x: frame.midX, y: frame.midY, width: 1, height: 1),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    helper.isOpaque = false
    helper.backgroundColor = .clear
    helper.alphaValue = 0
    helper.hasShadow = false
    helper.ignoresMouseEvents = true
    helper.hidesOnDeactivate = false
    helper.isReleasedWhenClosed = false
    helper.isRestorable = false
    helper.isExcludedFromWindowsMenu = true
    helper.animationBehavior = .none
    helper.collectionBehavior = [.ignoresCycle, .transient]
    helper.setAccessibilityElement(false)
    helper.order(.below, relativeTo: windowNumber)
    helper.makeKey()
    helper.orderOut(nil)
    helper.close()
  }

  /// A click on Corc left the question part open (Chase's ruling, 2026-10-29): the panel takes key the way a press
  /// in the field does (`allowKey()`, FIRST), then the cursor goes into the bubble's text input, after any draft. A
  /// field already being typed in is left as it is. With no text input shown (the part closed, the bubble hidden, the
  /// field unable to take text) the panel never takes key. True when the cursor is in the field.
  @discardableResult
  public func focusBubbleTextInput() -> Bool {
    guard let input = bubbleTextInput() else { return false }
    allowKey()
    // The field may be scrolled out of view (an overflowing bubble): a click on Corc brings it back, also when the
    // cursor is already in it.
    ((contentView as? CorcPanelContentView)?.bubbleView as? CorcBubbleHostingView)?.scroll.revealFocused()
    let field = input as? NSTextField
    if let editor = field?.currentEditor(), firstResponder === editor { return true }
    guard makeFirstResponder(input) else {
      disallowKey()
      return false
    }
    // A field selects all its text when it takes focus: the caret goes after the draft instead, so no key replaces it.
    if let editor = field?.currentEditor() {
      editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
    }
    return true
  }

  /// The first text input in the shown bubble (U3's question field), depth first; nil when the bubble is hidden or
  /// shows none.
  func bubbleTextInput() -> NSView? {
    guard let content = contentView as? CorcPanelContentView, !content.bubbleView.isHidden else { return nil }
    return Self.firstTextInput(in: content.bubbleView)
  }

  /// An editable, enabled text field, or an editable text view, that is not hidden: the same inputs `isTextInput`
  /// lets take key.
  static func firstTextInput(in view: NSView) -> NSView? {
    guard !view.isHidden else { return nil }
    if let field = view as? NSTextField { return field.isEditable && field.isEnabled ? field : nil }
    if let text = view as? NSText { return text.isEditable ? text : nil }
    for subview in view.subviews {
      if let input = firstTextInput(in: subview) { return input }
    }
    return nil
  }

  /// Whether key goes back to the window that had it: only while it is on screen and not minimized.
  static func handsKeyBack(isVisible: Bool, isMiniaturized: Bool) -> Bool {
    isVisible && !isMiniaturized
  }
}

private final class DockedKeyReleasePanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}
