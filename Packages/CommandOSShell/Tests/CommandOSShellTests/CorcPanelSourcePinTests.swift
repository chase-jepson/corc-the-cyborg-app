import XCTest

/// Step 6 U1: the pins outside the Panel folder: the quit path in `AppDelegate`, the launch start, the commands line
/// and the workspace-window return. Source text only.
final class CorcPanelSourcePinTests: XCTestCase {
  private static let delegate = "App/Sources/AppDelegate.swift"

  private func delegateCode() throws -> String { try CorcPin.code(Self.delegate) }

  /// ⟲ review-i0b (a): `applicationShouldTerminate` returns `.terminateLater` after the unsaved-changes check, calls
  /// `corc.beginQuit`, and its closure holds the ONLY reply.
  func testTheQuitReturnsTerminateLaterAndRepliesOnlyInsideBeginQuit() throws {
    let code = try delegateCode()
    let body = try XCTUnwrap(CorcPinBody.of("func applicationShouldTerminate(", in: code))
    let check = try XCTUnwrap(body.range(of: "UnsavedChangesAlert.confirm("))
    XCTAssertTrue(body.contains("return .terminateCancel"))
    let begin = try XCTUnwrap(body.range(of: "corc.beginQuit {"))
    let later = try XCTUnwrap(body.range(of: "return .terminateLater"))
    XCTAssertLessThan(check.lowerBound, begin.lowerBound, "the unsaved-changes check comes first")
    XCTAssertLessThan(begin.lowerBound, later.lowerBound)
    XCTAssertTrue(body.contains("corc.beginQuit { NSApp.reply(toApplicationShouldTerminate: true) }"), "the closure is the reply")
    XCTAssertEqual(code.components(separatedBy: "reply(toApplicationShouldTerminate").count - 1, 1, "more than one reply in AppDelegate")
    XCTAssertEqual(body.components(separatedBy: "reply(toApplicationShouldTerminate").count - 1, 1)
    // Corc is the only thing the delegate may still return `.terminateNow` for: no model, no Corc.
    XCTAssertEqual(body.components(separatedBy: "return .terminateNow").count - 1, 1)
    XCTAssertTrue(body.contains("guard let corc = Self.appModel?.corc else { return .terminateNow }"))
  }

  /// ⟲ review-i0b (a): nothing in AppDelegate's quit path blocks the main thread.
  func testNoBlockingWaitInAppDelegate() throws {
    let code = try delegateCode()
    for blocking in [
      "DispatchSemaphore", ".wait(", "RunLoop.main.run", "RunLoop.current.run", "CFRunLoopRunInMode", "CFRunLoopRun", "sleep(", "usleep(",
      "Thread.sleep", "while ", "repeat {", "DispatchGroup", ".sync {", "semaphore",
    ] {
      XCTAssertFalse(code.contains(blocking), "AppDelegate can block the main thread: \(blocking)")
    }
  }

  /// ⟲ review-i0b: `applicationWillTerminate` is not edited for Corc: it never mentions it.
  func testWillTerminateKnowsNothingOfCorc() throws {
    let code = try delegateCode()
    let body = try XCTUnwrap(CorcPinBody.of("func applicationWillTerminate(", in: code))
    XCTAssertFalse(body.lowercased().contains("corc"))
  }

  /// ⟲ Corc starts after launch, in `applicationDidFinishLaunching`, and only there.
  func testCorcStartsInApplicationDidFinishLaunching() throws {
    let code = try delegateCode()
    let body = try XCTUnwrap(CorcPinBody.of("func applicationDidFinishLaunching(", in: code))
    XCTAssertTrue(body.contains("Self.appModel?.corc?.start()"))
    XCTAssertEqual(code.components(separatedBy: "corc?.start()").count - 1, 1)
  }

  /// ⟲ The doc comment on `applicationWillTerminate` no longer claims the old 1.5 s bound for the whole quit.
  func testTheWillTerminateDocNoLongerCallsTheWholeQuitAboutOnePointFiveSeconds() throws {
    let text = try CorcPin.text(Self.delegate)
    XCTAssertFalse(text.contains("/// Bounded — about 1.5 s at most — so quitting never hangs."))
  }

  /// ⟲ ONE `.commands` line holds the menu bar's `openWindow` for the panel, and it adds no menu item.
  func testOneCommandsLineHoldsTheWindowOpener() throws {
    let app = try CorcPin.code("App/Sources/CommandOSApp.swift")
    XCTAssertEqual(app.components(separatedBy: "CorcPanelCommands(").count - 1, 1)
    let commands = try CorcPin.code("App/Sources/Corc/Panel/CorcPanelCommands.swift")
    XCTAssertTrue(commands.contains("@Environment(\\.openWindow) private var openWindow"))
    XCTAssertTrue(commands.contains("model.corc?.panel.useWindowOpener(openWindow)"))
    XCTAssertTrue(commands.contains("CommandGroup(after: .windowList) { EmptyView() }"), "the empty group is load-bearing")
    XCTAssertFalse(commands.contains("Button(") || commands.contains("Toggle("), "Corc adds no menu item")
  }

  /// ⟲ review-i0b (e): `showWorkspaceWindow()` deminiaturizes a minimized window, reopens a closed one through the
  /// held `openWindow`, then orders the window front.
  func testShowWorkspaceWindowDeminiaturizesReopensAndFronts() throws {
    let code = try CorcPin.code("App/Sources/Corc/Panel/CorcPanelService+Workspace.swift")
    let body = try XCTUnwrap(CorcPinBody.of("func showWorkspaceWindow()", in: code))
    XCTAssertTrue(body.contains("window.deminiaturize(nil)"))
    XCTAssertTrue(body.contains("openWindow?(id: Self.workspaceSceneID)"))
    XCTAssertTrue(body.contains("makeKeyAndOrderFront(nil)"))
    let app = try CorcPin.code("App/Sources/CommandOSApp.swift")
    XCTAssertTrue(app.contains("static let workspaceWindowID = \"workspace\""), "the scene id the panel opens moved")
    XCTAssertTrue(try CorcPin.code("App/Sources/Corc/Panel/CorcWorkspaceWatch.swift").contains("static let sceneID = \"workspace\""))
  }

  /// ⟲ The panel adds no debug hook (review-i0b (f)): no launch-argument or environment switch in the Panel folder.
  func testThePanelAddsNoDebugHook() throws {
    let panel = try CorcPanelStubPinTests.panelCode()
    for hook in ["CommandLine.arguments", "ProcessInfo.processInfo.environment", "getenv("] {
      XCTAssertFalse(panel.contains(hook), "the Panel folder reads \(hook)")
    }
    XCTAssertEqual(panel.components(separatedBy: "_webProcessIdentifier").count - 1, 0, "the private key stays in the host package")
  }

  /// ⟲ review-u3: a press on a text input in the bubble lets the panel take key; the panel resigning key ends the
  /// field's engagement (Corc can rest and sleep), without waiting for a `userDisengaged`.
  func testBubblePressTakesKeyAndResignEndsEngagement() throws {
    let window = try CorcPin.code(CorcPanelStubPinTests.windowSource)
    XCTAssertTrue(window.contains("hit.isDescendant(of: content.bubbleView)"))
    XCTAssertTrue(window.contains("onResignKey?()"))
    let service = try CorcPin.code(CorcPanelStubPinTests.service)
    let resign = try XCTUnwrap(CorcPinBody.of("func panelResignedKey()", in: service))
    XCTAssertTrue(resign.contains("isFieldEngaged = false") && resign.contains("send(.userDisengaged)"))
    XCTAssertTrue(try placementCode().contains("panel.onResignKey = { [weak self] in self?.panelResignedKey() }"))
  }

  private func placementCode() throws -> String {
    try CorcPin.code(CorcPanelStubPinTests.panelFolder + "/CorcPanelService+Placement.swift")
  }

  /// Only a handled wheel may return before the key rule. A press follows the tested rule and native dispatch.
  /// The only other `allowKey()` call is the click's field focus, before the field takes the cursor.
  func testSendEventHandlesTheWheelThenAppliesTheTestedKeyRuleAndForwards() throws {
    let window = try CorcPin.code(CorcPanelStubPinTests.windowSource)
    let body = try XCTUnwrap(CorcPinBody.of("override func sendEvent(_ event: NSEvent)", in: window))
    let lines = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    XCTAssertEqual(Array(lines.prefix(5)), [
      "let previousKey = dispatchedQuestionKey",
      "dispatchedQuestionKey = event.type == .keyDown ? event : nil",
      "defer { dispatchedQuestionKey = previousKey }",
      "if event.type == .scrollWheel, bubbleWheelAtInnerEdge(event) { return }",
      "if Self.takesKey(eventType: event.type, hit: bubbleHit(event)) { allowKey() }",
    ])
    XCTAssertTrue(lines.contains("if event.type == .keyDown, event.keyCode == 53,"))
    XCTAssertTrue(lines.contains("let isTab = event.type == .keyDown && event.keyCode == 48"))
    XCTAssertTrue(lines.contains("let traversing = isTab && firstResponder === questionFieldEditor && isKeyWindow"))
    let fieldTravel = try XCTUnwrap(body.range(of: "if traversing && event.modifierFlags.contains(.shift)"))
    let ordinary = try XCTUnwrap(body.range(of: "if traversing {", range: fieldTravel.upperBound..<body.endIndex))
    let dispatch = body[fieldTravel.lowerBound..<ordinary.lowerBound].split(separator: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    XCTAssertEqual(Array(dispatch.suffix(3)), ["} else {", "super.sendEvent(event)", "}"],
      "every ordinary press is forwarded to AppKit after its key rule")
    let allowKeys = window.components(separatedBy: "allowKey()").count - window.components(separatedBy: "disallowKey()").count
    XCTAssertEqual(allowKeys, 3, "allowKey is declared once and called only from sendEvent and focusBubbleTextInput")
    let focus = try XCTUnwrap(CorcPinBody.of("public func focusBubbleTextInput()", in: window))
    let guarded = try XCTUnwrap(focus.range(of: "guard let input = bubbleTextInput() else { return false }"))
    let key = try XCTUnwrap(focus.range(of: "allowKey()"))
    let cursor = try XCTUnwrap(focus.range(of: "makeFirstResponder(input)"))
    XCTAssertLessThan(guarded.lowerBound, key.lowerBound, "no key without a field to focus")
    XCTAssertLessThan(key.lowerBound, cursor.lowerBound, "the panel is key before the field takes the cursor")
  }

  /// ⟲ S1 (M1b), changed by Chase's ruling (2026-10-29): a hover or a drag on Corc never makes the panel key; a click
  /// does only through the field focus, while the question part is open (`CorcClickFocusTests` proves the rest). The
  /// handlers and the interaction layer name no key call.
  func testOnlyAClickThatLeavesTheQuestionOpenTakesKey() throws {
    let panel = try CorcPanelStubPinTests.panelCode()
    let keyCalls = ["allowKey", "takeKeyFocus", "makeKey", "becomeKey", "makeFirstResponder", "focusBubbleTextInput"]
    for handler in ["func avatarClicked()", "func avatarHovered()", "func floatingDragEnded()"] {
      let body = try XCTUnwrap(CorcPinBody.of(handler, in: panel), "\(handler) is gone")
      for call in keyCalls {
        XCTAssertFalse(body.contains(call), "\(handler) names \(call)")
      }
    }
    XCTAssertEqual(panel.components(separatedBy: "focusTextInput(").count - 1, 1, "one field focus request")
    let click = try XCTUnwrap(CorcPinBody.of("func avatarClicked()", in: panel))
    let toggled = try XCTUnwrap(click.range(of: "bubble?.avatarClicked()"))
    let focus = try XCTUnwrap(click.range(of: "bubbleMeasure?.focusTextInput(bubble?.isQuestionOpen == true)"))
    XCTAssertLessThan(toggled.lowerBound, focus.lowerBound, "the focus follows the part's state after the click")
    let callbacks = try placementCode().split(separator: "\n").filter { $0.contains("content.interaction.on") }
    XCTAssertEqual(callbacks.count, 3, "onClick, onHover, onDragEnd: re-pin a new callback")
    for line in callbacks {
      for call in keyCalls {
        XCTAssertFalse(line.contains(call), "an interaction callback names \(call): \(line)")
      }
    }
    let layer = try CorcPin.code("Packages/CorcAvatarCore/Sources/CorcAvatarHost/Panel/CorcInteractionView.swift")
    for call in keyCalls {
      XCTAssertFalse(layer.contains(call), "CorcInteractionView names \(call)")
    }
  }

  /// ⟲ (lane-raise K1) AppKit's own key change for a press makes the panel key only for a view that needs it (a text
  /// input): set once, in the panel's init. A real panel's value is pinned in CorcPanelWindowTests.
  func testAppKitMakesThePanelKeyOnlyForATextInput() throws {
    let window = try CorcPin.code(CorcPanelStubPinTests.windowSource)
    let initBody = try XCTUnwrap(CorcPinBody.of("public init(contentView: NSView)", in: window))
    XCTAssertTrue(initBody.contains("becomesKeyOnlyIfNeeded = true"))
    XCTAssertEqual(window.components(separatedBy: "becomesKeyOnlyIfNeeded").count - 1, 1, "set in one place only")
  }

  /// ⟲ L5: the panel never calls `resignKey()` itself (AppKit calls it); key goes back with `makeKey()` on the window
  /// that had it.
  func testThePanelNeverResignsKeyItself() throws {
    let window = try CorcPin.code(CorcPanelStubPinTests.windowSource)
    XCTAssertEqual(window.components(separatedBy: "resignKey()").count - 1, 2, "only the override and its super call")
    XCTAssertTrue(window.contains("super.resignKey()"))
    let disallow = try XCTUnwrap(CorcPinBody.of("public func disallowKey()", in: window))
    XCTAssertTrue(disallow.contains("previous.makeKey()"))
    XCTAssertTrue(disallow.contains("Self.handsKeyBack(isVisible: previous.isVisible, isMiniaturized: previous.isMiniaturized)"))
  }

  /// ⟲ lane-focus item 4 (corc's ADDENDUM 2, 2026-10-29): with another app in front and no other window of ours that
  /// could take key, a close sends key back to that app by ordering the FLOATING panel out and back in, under the
  /// tested rule (`returnsKeyToTheAppInFront`, CorcClickFocusTests) and before the hand-back. The rule reads every
  /// other app window. The order-out path asks no window for key or main, never activates the app, and does nothing
  /// docked. "Active" is the system's view: AppKit's own `NSApp.isActive` turns true while a non-activating panel is key.
  func testAnotherAppInFrontGetsItsKeysBackWithNoMakeKey() throws {
    let window = try CorcPin.code(CorcPanelStubPinTests.windowSource)
    let disallow = try XCTUnwrap(CorcPinBody.of("public func disallowKey()", in: window))
    let activeRead = try XCTUnwrap(disallow.range(of: "let active = isAppActive()"))
    let candidates = try XCTUnwrap(disallow.range(of: "let otherWindows = NSApp.windows.filter { $0 !== self }"))
    let ordinaryStart = try XCTUnwrap(disallow.range(of: "let toTheAppInFront = Self.returnsKeyToTheAppInFront("))
    let ordinary = String(disallow[ordinaryStart.lowerBound...])
    let rule = try XCTUnwrap(disallow.range(of: "let toTheAppInFront = Self.returnsKeyToTheAppInFront("))
    XCTAssertTrue(ordinary.contains("isKey: isKeyWindow, hadWindowToHandBack: previous != nil, isAppActive: active,"))
    XCTAssertTrue(ordinary.contains("otherWindows: otherWindows.map(KeyCandidate.init))"),
      "the ordinary path considers every other window, including a docked parent")
    XCTAssertFalse(ordinary.contains("filter"), "only the guarded docked Escape may exclude its parent")
    XCTAssertLessThan(activeRead.lowerBound, candidates.lowerBound)
    XCTAssertLessThan(candidates.lowerBound, rule.lowerBound)
    let reorder = try XCTUnwrap(disallow.range(of: "orderOutAndBackIn(self)\n      return"))
    let handBack = try XCTUnwrap(disallow.range(of: "previous.makeKey()"))
    XCTAssertLessThan(rule.lowerBound, reorder.lowerBound)
    XCTAssertLessThan(reorder.lowerBound, handBack.lowerBound, "the out-and-back-in returns before any hand-back")
    for forbidden in ["makeMain", "activate("] {
      XCTAssertFalse(disallow.contains(forbidden), "disallowKey names \(forbidden)")
    }
    let ruleBody = try XCTUnwrap(CorcPinBody.of("static func returnsKeyToTheAppInFront(", in: window))
    let ruleLines = ruleBody.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    XCTAssertEqual(
      ruleLines.suffix(2),
      [
        "guard isKey, !hadWindowToHandBack, !isAppActive else { return false }",
        "return !otherWindows.contains { $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey }",
      ])
    XCTAssertTrue(
      window.contains(
        "self.init(isVisible: window.isVisible, isMiniaturized: window.isMiniaturized, canBecomeKey: window.canBecomeKey)"))
    let hook = "var orderOutAndBackIn: @MainActor (CorcPanelWindow) -> Void = { $0.orderOutAndBackInNow() }"
    XCTAssertTrue(window.contains(hook), "the default is the real path")
    let out = try XCTUnwrap(CorcPinBody.of("func orderOutAndBackInNow()", in: window))
    let outLines = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    XCTAssertEqual(
      outLines, ["guard parent == nil, isVisible else { return }", "orderOut(nil)", "orderFrontRegardless()"],
      "floating and shown only: out, then front again; nothing else")
    for forbidden in ["makeKey", "makeMain", "activate", "becomeKey", "ChildWindow"] {
      XCTAssertFalse(out.contains(forbidden), "the order-out path names \(forbidden)")
    }
    let active = try XCTUnwrap(window.range(of: "var isAppActive: @MainActor () -> Bool = {"))
    let system = try XCTUnwrap(window.range(of: "NSRunningApplication.current.isActive"))
    XCTAssertLessThan(active.lowerBound, system.lowerBound)
    let frontmost = "|| NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier"
    XCTAssertTrue(window.contains(frontmost))
    XCTAssertFalse(window.contains("NSApp.isActive"), "AppKit's own flag reads true while the panel is key")
  }

  /// The docked exception belongs only to a synchronous Escape close and consumes its borrow before callbacks.
  func testOnlyDockedEscapeExcludesItsOriginalParentFromKeyCandidates() throws {
    let window = try CorcPin.code(CorcPanelStubPinTests.windowSource)
    let disallow = try XCTUnwrap(CorcPinBody.of("public func disallowKey()", in: window))
    let borrow = try XCTUnwrap(disallow.range(of: "let escapedBorrow = closingQuestionWithEscape ? dockedKeyBorrow : nil"))
    let clear = try XCTUnwrap(disallow.range(of: "dockedKeyBorrow = nil"))
    let closeFlag = try XCTUnwrap(disallow.range(of: "closingQuestionWithEscape = false"))
    let guardedStart = try XCTUnwrap(disallow.range(of: "if let escapedBorrow, let parent, parent === escapedBorrow.parent,"))
    let ordinary = try XCTUnwrap(disallow.range(of: "let toTheAppInFront = Self.returnsKeyToTheAppInFront("))
    let docked = String(disallow[guardedStart.lowerBound..<ordinary.lowerBound])
    XCTAssertTrue(docked.contains("Self.handsKeyBack(isVisible: parent.isVisible, isMiniaturized: parent.isMiniaturized), parent.canBecomeKey,"))
    XCTAssertTrue(docked.contains("!escapedBorrow.application.isTerminated, escapedBorrow.application == foregroundApplication(),"))
    XCTAssertTrue(docked.contains("isKey: isKeyWindow, hadWindowToHandBack: previous != nil, isAppActive: active,"))
    XCTAssertTrue(docked.contains("otherWindows: otherWindows.filter { $0 !== parent }.map(KeyCandidate.init))"))
    XCTAssertTrue(docked.contains("releaseDockedKey(self)\n      return"))
    XCTAssertEqual(disallow.components(separatedBy: "$0 !== parent").count - 1, 1)
    XCTAssertLessThan(borrow.lowerBound, clear.lowerBound)
    XCTAssertLessThan(clear.lowerBound, closeFlag.lowerBound)
    XCTAssertLessThan(closeFlag.lowerBound, guardedStart.lowerBound)
  }

  /// ⟲ S2: the panel observes the bubble ONCE, when it takes it; the measure exists before the content view and the
  /// panel; every new panel measures at the end of its build; a click on Corc reaches the bubble.
  func testTheBubbleIsObservedOnceAndMeasuredFromTheStart() throws {
    let service = try CorcPin.code(CorcPanelStubPinTests.service)
    let attach = try XCTUnwrap(CorcPinBody.of("func attach(bubble: any CorcBubbleProviding)", in: service))
    XCTAssertTrue(attach.contains("bubble.observeContentChanges { [weak self] in self?.scheduleBubbleMeasure() }"))
    let panel = try CorcPanelStubPinTests.panelCode()
    XCTAssertEqual(panel.components(separatedBy: "observeContentChanges").count - 1, 1, "observed once")
    let build = try XCTUnwrap(CorcPinBody.of("private func makePanel()", in: try placementCode()))
    let host = try XCTUnwrap(build.range(of: "CorcBubbleHostingView(bubble: makeBubbleView())"))
    let measure = try XCTUnwrap(build.range(of: "CorcBubbleMeasure(host: bubbleHost)"))
    let content = try XCTUnwrap(build.range(of: "CorcPanelContentView("))
    let window = try XCTUnwrap(build.range(of: "CorcPanelWindow(contentView: content)"))
    XCTAssertLessThan(host.lowerBound, measure.lowerBound)
    XCTAssertLessThan(measure.lowerBound, content.lowerBound, "the measure takes size changes before the content view is built")
    XCTAssertLessThan(content.lowerBound, window.lowerBound)
    let tail = build.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(2)
    XCTAssertEqual(Array(tail), ["scheduleBubbleMeasure()", "return panel"], "a new panel measures its bubble")
    XCTAssertTrue(build.contains("measure.content = content"))
    let schedule = try XCTUnwrap(CorcPinBody.of("func scheduleBubbleMeasure()", in: try placementCode()))
    XCTAssertEqual(schedule.trimmingCharacters(in: .whitespacesAndNewlines), "bubbleMeasure?.schedule()")
    let click = try XCTUnwrap(CorcPinBody.of("func avatarClicked()", in: service))
    let engaged = try XCTUnwrap(click.range(of: "send(.userEngaged)"))
    let forwarded = try XCTUnwrap(click.range(of: "bubble?.avatarClicked()"))
    XCTAssertLessThan(engaged.lowerBound, forwarded.lowerBound)
  }

  /// ⟲ L4: only the end of the owner's drag saves the floating spot (no save on a move notice); a display change
  /// places the panel again.
  func testOnlyTheEndOfADragSavesTheFloatingSpot() throws {
    let panel = try CorcPanelStubPinTests.panelCode()
    XCTAssertEqual(panel.components(separatedBy: ".save(").count - 1, 1)
    let saved = try XCTUnwrap(CorcPinBody.of("func floatingDragEnded()", in: panel))
    XCTAssertTrue(saved.contains("CorcFloatingSpot(defaults: AppDefaults.store).save(anchor)"))
    // D-L1: the spot saved is CORC's (the avatar's) dropped frame clamped onto the nearest display, and the panel is
    // set around him there. The bubble never decides his spot.
    XCTAssertTrue(
      saved.contains("let avatar = CorcPanelLayout.droppedFrame(currentAvatarFrame(panel, content), screens: Self.screens())"))
    XCTAssertTrue(saved.contains("let anchor = CorcPanelLayout.corner(of: avatar)"))
    XCTAssertTrue(saved.contains("surround(avatar, panel: panel, content: content)"))
    XCTAssertFalse(panel.contains("didMoveNotification, object: panel"), "a move notice saves nothing")
    XCTAssertTrue(try placementCode().contains("content.interaction.onDragEnd = { [weak self] in self?.floatingDragEnded() }"))
    XCTAssertTrue(try placementCode().contains("CorcPanelLayout.floatingFrame("))
    XCTAssertTrue(
      try placementCode().contains("? currentAvatarFrame(panel, content, duringFloatingMeasurementDrag: duringFloatingMeasurementDrag) : nil)"),
      "the drag passes Corc's frame, read by the helper pinned below")
    // Corc's cell comes from the last placement, never from view frames: those can hold a newer bubble than the panel.
    let frameHelper = try XCTUnwrap(CorcPinBody.of("private func currentAvatarFrame(", in: try placementCode()))
    XCTAssertTrue(frameHelper.contains("CorcFloatingDragFrame.currentAvatarFrame("))
    XCTAssertFalse(frameHelper.contains("layoutSubtreeIfNeeded"), "no forced layout: it lays out a new bubble in an old panel")
    XCTAssertFalse(frameHelper.contains("interaction.frame"))
    let committed = try CorcPin.code("Packages/CorcAvatarCore/Sources/CorcAvatarHost/Panel/CorcFloatingDragFrame.swift")
    XCTAssertTrue(committed.contains("content.avatarScreenFrame(panelFrame: resolved)"))
    XCTAssertTrue(committed.contains("CGWindowListCopyWindowInfo([.optionOnScreenBelowWindow, .optionIncludingWindow], CGWindowID(panel.windowNumber))"))
    XCTAssertTrue(committed.contains("kCGWindowOwnerPID as String"))
    XCTAssertTrue(
      try placementCode().contains("size: avatarSize, saved: floatingAnchor"), "the floating frame is CORC's, never the panel's")
    // The bubble goes around Corc: docked and floating both hand his frame to `surround`, which asks the tested rule.
    let surround = try XCTUnwrap(CorcPinBody.of("private func surround(", in: try placementCode()))
    XCTAssertTrue(surround.contains("CorcPanelLayout.place("))
    XCTAssertTrue(surround.contains("keeping: bubbleArrangement"))
    XCTAssertTrue(
      surround.contains("let previousCap = bubbleArrangement == nil ? nil : content.applied?.maxBubble")
        && surround.contains("previousCap: previousCap"),
      "a new bubble must not inherit the old cap after a hidden close cleared its arrangement")
    // One source of truth: the placement that sizes the panel is the one the content view lays out from.
    XCTAssertTrue(surround.contains("content.apply(placed)"))
    XCTAssertTrue(surround.contains("panel.setFrame(placed.panelFrame, display: true)"))
    XCTAssertTrue(surround.contains("layOutFallback()"), "the native fallback picture follows Corc")
    let fallback = try XCTUnwrap(CorcPinBody.of("func layOutFallback()", in: try placementCode()))
    XCTAssertTrue(fallback.contains("content.avatarCell"))
    // A bubble that closed while the panel was hidden forgets its side before the visibility check.
    let measured = try XCTUnwrap(CorcPinBody.of("private func bubbleMeasured()", in: try placementCode()))
    let forget = try XCTUnwrap(measured.range(of: "if content?.geometry.hasBubble == false { bubbleArrangement = nil }"))
    let visible = try XCTUnwrap(measured.range(of: "panel.isVisible"))
    XCTAssertLessThan(forget.lowerBound, visible.lowerBound)
    XCTAssertTrue(measured.contains("place(panel, duringFloatingMeasurementDrag: true)"))
    // With no saved spot, Corc keeps his spot in memory (never in defaults) instead of following the key display.
    let place = try placementCode()
    XCTAssertTrue(place.contains("saved: floatingAnchor ?? restingSpot"), "the in-memory spot is separate from the saved one")
    XCTAssertTrue(place.contains("restingSpot = CorcPanelLayout.restingSpot(\n        current: restingSpot, saved: floatingAnchor, avatar: avatar, screens: Self.screens())"))
    XCTAssertTrue(place.contains("if !placement.isFloating { restingSpot = nil }"), "docking forgets the in-memory spot")
    XCTAssertTrue(try CorcPin.code(CorcPanelStubPinTests.service).contains("self?.restingSpot = nil\n        self?.refresh()"), "a display change forgets it")
    XCTAssertFalse(place.contains("floatingAnchor = CorcPanelLayout.corner(of: avatar)"), "only a drag writes the saved spot")
    // The bubble's height budget: the asks and the answer share the room; the field and the buttons stay in view.
    let bubbleView = try CorcPin.code("App/Sources/Corc/Bubble/CorcBubbleView.swift")
    XCTAssertTrue(bubbleView.contains("CorcBubbleBudget.split("))
    XCTAssertTrue(bubbleView.contains(".environment(\\.corcQuestionRoom, split.question)"))
    XCTAssertTrue(bubbleView.contains("CorcBubbleBudget.noteLines(for: layout.note, width: width - CorcBubbleBudget.padding)"))
    XCTAssertTrue(bubbleView.contains("questionNeed: questionNeed"), "the split uses the measured question height")
    XCTAssertTrue(bubbleView.contains(".onPreferenceChange(CorcQuestionNeedKey.self) { questionNeed = $0 }"))
    XCTAssertTrue(bubbleView.contains("value = nextValue() ?? value"), "a sibling's empty preference keeps the measurement")
    // The scroll fallback is ONE unconditional modifier on the parts (no if/else, no ViewThatFits: they rebuild @State).
    let padded = try XCTUnwrap(bubbleView.range(of: ".padding(CorcBubbleBudget.edge)"))
    let scrolled = try XCTUnwrap(bubbleView.range(of: ".corcBubbleScrollFallback(resetOn:"))
    let framed = try XCTUnwrap(bubbleView.range(of: ".frame(width: width, alignment: .leading)"))
    XCTAssertLessThan(padded.lowerBound, scrolled.lowerBound, "the padding scrolls with the parts")
    XCTAssertLessThan(scrolled.lowerBound, framed.lowerBound)
    XCTAssertTrue(
      bubbleView.contains(".corcBubbleScrollFallback(resetOn: AnyHashable(layout.asks.first?.id), trailingPadding: CorcBubbleBudget.edge)"),
      "a new ask opens at the top and only the reserved padding takes scrollbar presses")
    XCTAssertFalse(bubbleView.contains("ViewThatFits"))
    // ONE source of truth: the views take their chrome from the package constants the budget reads.
    for use in [
      "spacing: CorcBubbleBudget.partSpacing", ".padding(CorcBubbleBudget.edge)", "spacing: CorcBubbleBudget.asksSpacing",
      ".frame(minHeight: CorcBubbleBudget.footerHeight)",
    ] {
      XCTAssertTrue(bubbleView.contains(use), "CorcBubbleView must use \(use)")
    }
    XCTAssertTrue(try CorcPin.code("App/Sources/Corc/Answers/CorcQuestionView.swift").contains(
        ".frame(maxHeight: CorcBubbleBudget.answerHeight(room: questionRoom, topics: topics.count))"))
    let question = try CorcPin.code("App/Sources/Corc/Answers/CorcQuestionView.swift")
    XCTAssertTrue(question.contains(".preference(key: CorcQuestionNeedKey.self, value: neededHeight)"))
    XCTAssertTrue(question.contains("measuredAnswerHeight = height"), "the native document's full height reaches the split")
    XCTAssertTrue(question.contains("min(measuredAnswerHeight, CorcBubbleBudget.answerMaximum)"),
                  "the split requests room from the answer's natural height")
    XCTAssertTrue(question.contains("CorcSelectableAnswer(lines: shown.lines, cap: answerCap)"),
                  "native overflow uses the current question-room budget")
    XCTAssertTrue(question.contains("measuredTopicsHeight = $0"), "wrapped Help buttons reach the split")
    // A field that takes focus, or text typed in it, is brought into view in an overflowing bubble.
    XCTAssertTrue(question.contains("onChange: { flow.draftChanged(); scroll?.revealFocused() }"), "typed text stays in view")
    XCTAssertTrue(
      question.contains(".onChange(of: isFieldFocused) { _, isFocused in scroll?.setFocus(isFocused ? fieldFrame : nil) }"),
      "focus brings the field in")
    XCTAssertTrue(question.contains("if isFieldFocused { scroll?.setFocus($0) }"), "a field pushed by an ask above stays in view")
    XCTAssertTrue(question.contains(".onDisappear { scroll?.setFocus(nil) }"), "a field that goes forgets its focus")
    XCTAssertTrue(question.contains(".frame(in: .named(CorcBubbleScroll.space))"))
    for use in [
      "spacing: CorcBubbleBudget.questionSpacing", ".frame(minHeight: CorcBubbleBudget.fieldHeight)",
      "spacing: CorcBubbleBudget.answerSpacing", ".frame(minHeight: CorcBubbleBudget.topicRowHeight)",
    ] {
      XCTAssertTrue(question.contains(use), "CorcQuestionView must use \(use)")
    }
    XCTAssertEqual(try placementCode().components(separatedBy: "surround(avatar, panel: panel, content: content)").count - 1, 3)
    let start = try XCTUnwrap(CorcPinBody.of("func start()", in: try CorcPin.code(CorcPanelStubPinTests.service)))
    XCTAssertTrue(start.contains("onDisplaysChange: { [weak self] in\n        self?.restingSpot = nil\n        self?.refresh()\n      }"))
    let screen = try CorcPin.code(CorcPanelStubPinTests.panelFolder + "/CorcScreenWatch.swift")
    XCTAssertTrue(screen.contains("NSApplication.didChangeScreenParametersNotification"))
  }

  /// ⟲ L7: the page's ready replays the waiting count through `pageReady` (the wave, then the cue); the runner no
  /// longer sends `.appOpened` itself.
  func testThePagesReadyReplaysTheAsksThatWait() throws {
    let service = try CorcPin.code(CorcPanelStubPinTests.service)
    let ready = try XCTUnwrap(CorcPinBody.of("func pushState(to conductor: CorcAvatarConductor)", in: service))
    XCTAssertTrue(ready.contains("conductor.pageReady(asksWaiting: waitingCount)"))
    XCTAssertFalse(try CorcPanelStubPinTests.panelCode().contains("send(.appOpened)"))
  }

  /// ⟲ corc1's addendum 1: U2 announces each new ask with its own words, so the panel posts no VoiceOver
  /// announcement (two would double up).
  func testThePanelPostsNoAnnouncement() throws {
    let panel = try CorcPanelStubPinTests.panelCode()
    for post in ["announcementRequested", "NSAccessibility.post", ".announcement:", "Corc has a new ask"] {
      XCTAssertFalse(panel.contains(post), "the Panel folder posts an announcement: \(post)")
    }
  }

  /// ⟲ S4 and L3: the runner and the workspace watch follow the tested rules (`CorcAvatarEvents`,
  /// `CorcWorkspaceRules`); the WebContent pid line is logged at .notice, in Debug builds only.
  func testTheRunnerAndTheWatchFollowTheTestedRules() throws {
    let runner = try CorcPin.code(CorcPanelStubPinTests.panelFolder + "/CorcAvatarRunner.swift")
    XCTAssertTrue(runner.contains("switch events.handle(event)"))
    XCTAssertFalse(runner.contains("crashes"), "the crash count lives in CorcAvatarEvents")
    let debug = try XCTUnwrap(runner.range(of: "#if DEBUG"))
    let pid = try XCTUnwrap(runner.range(of: "log.notice(\"corc webcontent pid="))
    let end = try XCTUnwrap(runner.range(of: "#endif"))
    XCTAssertTrue(debug.lowerBound < pid.lowerBound && pid.lowerBound < end.lowerBound)
    XCTAssertFalse(runner.contains("nonisolated(unsafe)"))
    let watch = try CorcPin.code(CorcPanelStubPinTests.panelFolder + "/CorcWorkspaceWatch.swift")
    XCTAssertTrue(watch.contains("CorcWorkspaceRules.locate(in:"))
    XCTAssertTrue(watch.contains("CorcWorkspaceRules.notice(from: sender"))
    XCTAssertTrue(watch.contains("CorcWorkspaceRules.state(of:"))
    XCTAssertTrue(watch.contains("case is CorcPanelWindow: sender = .corcPanel"))
  }
}
