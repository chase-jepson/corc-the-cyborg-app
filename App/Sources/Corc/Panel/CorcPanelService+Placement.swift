import AppKit
import CorcAvatarHost

/// Building the panel and putting it where the settings and the workspace window say (plan §4.7).
extension CorcPanelService {
  /// Reads the settings and the workspace state, and builds, places, hides or closes the panel to match.
  /// Idempotent: the watches call it on every window notice.
  func refresh() {
    guard isStarted, !isStopped else { return }
    let settings = dependencies.settings
    placement = CorcPanelPlacement(
      shows: settings.showsCorc, floatsWhenMinimized: settings.corcFloatsWhenMinimized,
      onTopWhileFloating: settings.corcStaysOnTopWhileFloating, workspace: workspace?.state ?? .closed)
    guard settings.showsCorc else {
      // Show Corc is off: nothing stays on screen or running.
      closePanel()
      return
    }
    guard placement != .hidden else {
      // Minimized or closed with floating off: the panel is off screen and the director is paused.
      detachFromWorkspace()
      panel?.orderOut(nil)
      pushVisibility()
      return
    }
    let panel = panel ?? makePanel()
    // A Corc who was never dragged forgets his in-memory spot when he docks; a display change clears it too.
    if !placement.isFloating { restingSpot = nil }
    content?.avatarHeight = settings.corcSize.points
    content?.interaction.allowsDrag = placement.isFloating
    panel.apply(placement)
    place(panel)
    layOutFallback()
    pushVisibility()
    pushMotion()
  }

  // MARK: - Building

  private func makePanel() -> CorcPanelWindow {
    let height = dependencies.settings.corcSize.points
    let runner = CorcAvatarRunner(size: CorcPanelLayout.avatarSize(height: height))
    let bubbleHost = CorcBubbleHostingView(bubble: makeBubbleView())
    // The measure takes the host's size changes from here on, before the content view and the panel exist, so a
    // change while they are built is not lost.
    let measure = CorcBubbleMeasure(host: bubbleHost)
    measure.onMeasured = { [weak self] in self?.bubbleMeasured() }
    let content = CorcPanelContentView(avatarView: runner.view, bubbleView: bubbleHost, avatarHeight: height)
    measure.content = content
    let panel = CorcPanelWindow(contentView: content)

    content.interaction.onClick = { [weak self] in self?.avatarClicked() }
    content.interaction.onHover = { [weak self] in self?.avatarHovered() }
    content.interaction.onDragEnd = { [weak self] in self?.floatingDragEnded() }
    panel.onResignKey = { [weak self] in self?.panelResignedKey() }
    panel.onEscapeFromBubble = { [weak self] in self?.escapeFromBubble() }
    runner.onReady = { [weak self] conductor in self?.pushState(to: conductor) }
    runner.onGiveUp = { [weak self] in self?.showNativeFallback() }

    let center = NotificationCenter.default
    panelObservers = [
      center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let panel = self.panel else { return }
          self.isPanelUncovered = panel.occlusionState.contains(.visible)
          self.pushVisibility()
        }
      },
    ]
    self.runner = runner
    self.bubbleHost = bubbleHost
    self.bubbleMeasure = measure
    self.content = content
    self.panel = panel
    isPanelUncovered = true
    runner.start()
    scheduleBubbleMeasure()
    return panel
  }

  /// Removes the panel and everything it built. A later `refresh()` builds a new one.
  func closePanel() {
    clickListening?.cancel()
    panelObservers.forEach(NotificationCenter.default.removeObserver)
    panelObservers = []
    if let runner {
      self.runner = nil
      Task { await runner.shutdown() }
    }
    detachFromWorkspace()
    panel?.orderOut(nil)
    panel?.close()
    panel = nil
    content = nil
    bubbleHost = nil
    bubbleMeasure = nil
    fallbackView = nil
    bubbleArrangement = nil
  }

  // MARK: - Placing

  /// Puts the panel around Corc. Corc's own frame (the avatar's) comes first; the bubble goes around him, so a
  /// bubble that opens, closes or changes size never moves him.
  private func place(_ panel: CorcPanelWindow, duringFloatingMeasurementDrag: Bool = false) {
    guard let content else { return }
    let avatarSize = CorcPanelLayout.avatarSize(height: content.avatarHeight)
    switch placement {
    case .docked:
      guard let parent = workspace?.window else {
        panel.orderOut(nil)
        return
      }
      let avatar = CorcPanelLayout.frame(size: avatarSize, anchoredAt: CorcPanelLayout.dockAnchor(workspaceFrame: parent.frame))
      surround(avatar, panel: panel, content: content)
      if panel.parent !== parent {
        detachFromWorkspace()
        parent.addChildWindow(panel, ordered: .above)
      }
    case .floating:
      detachFromWorkspace()
      // A saved corner over the Dock is still on its display; Corc is then clamped clear of the Dock and the menu
      // bar. During the owner's drag Corc keeps his current spot (the saved spot is the drag's start).
      let avatar = CorcPanelLayout.floatingFrame(
        size: avatarSize, saved: floatingAnchor ?? restingSpot, screens: Self.screens(), mainVisibleFrame: NSScreen.main?.visibleFrame,
        dragging: content.interaction.isDragging
          ? currentAvatarFrame(panel, content, duringFloatingMeasurementDrag: duringFloatingMeasurementDrag) : nil)
      surround(avatar, panel: panel, content: content)
      // With no saved spot, Corc keeps the spot he is at (in memory only): else every placing would send him to the
      // display with key focus. Only a drag writes the saved spot.
      restingSpot = CorcPanelLayout.restingSpot(
        current: restingSpot, saved: floatingAnchor, avatar: avatar, screens: Self.screens())
    case .hidden:
      return
    }
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  /// Sets the panel to the box around Corc at `avatar` and the bubble beside him. The content view takes the same
  /// placement that sizes the panel, and lays out from it alone.
  private func surround(_ avatar: CGRect, panel: CorcPanelWindow, content: CorcPanelContentView) {
    // A hidden close clears the arrangement without placing the empty bubble. Its old cap is no longer this bubble's history.
    let previousCap = bubbleArrangement == nil ? nil : content.applied?.maxBubble
    let placed = CorcPanelLayout.place(
      avatarHeight: content.avatarHeight, bubbleContent: content.bubbleContent, bubbleSize: content.bubbleSize,
      avatar: avatar, displays: Self.screens().map(\.visibleFrame), keeping: bubbleArrangement,
      previousCap: previousCap)
    bubbleArrangement = placed.arrangement
    content.apply(placed)
    if panel.frame != placed.panelFrame { panel.setFrame(placed.panelFrame, display: true) }
    layOutFallback()
  }

  /// Corc's frame from the last applied avatar cell and the panel's position. A floating drag measurement can
  /// use the panel's already committed WindowServer position while AppKit's frame trails native tracking.
  private func currentAvatarFrame(
    _ panel: CorcPanelWindow, _ content: CorcPanelContentView, duringFloatingMeasurementDrag: Bool = false
  ) -> CGRect {
    CorcFloatingDragFrame.currentAvatarFrame(
      panel: panel, content: content, duringFloatingMeasurementDrag: duringFloatingMeasurementDrag)
  }

  private static func screens() -> [CorcPanelLayout.Screen] {
    NSScreen.screens.map { CorcPanelLayout.Screen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
  }

  func detachFromWorkspace() {
    guard let panel, let parent = panel.parent else { return }
    parent.removeChildWindow(panel)
  }

  /// The owner's drag of the floating panel ended: Corc's bottom right corner is the new floating spot. Only a drag
  /// saves it; a move the app or the system makes (placing, a display change) never does.
  func floatingDragEnded() {
    guard let panel, let content, placement.isFloating else { return }
    // The drag may end with Corc off every display: he moves onto the nearest one, and that corner is the spot
    // saved (else the next placing would send him to the first spot).
    let avatar = CorcPanelLayout.droppedFrame(currentAvatarFrame(panel, content), screens: Self.screens())
    let anchor = CorcPanelLayout.corner(of: avatar)
    floatingAnchor = anchor
    CorcFloatingSpot(defaults: AppDefaults.store).save(anchor)
    surround(avatar, panel: panel, content: content)
  }

  // MARK: - The bubble's size

  /// The bubble's content changed size: measure it once on the next turn, however many changes arrive.
  func scheduleBubbleMeasure() {
    bubbleMeasure?.schedule()
  }

  /// The measure gave the content view the bubble's new size: place the panel at that size.
  private func bubbleMeasured() {
    // A bubble that closed while the panel was hidden must not leave its side behind for the next one.
    if content?.geometry.hasBubble == false { bubbleArrangement = nil }
    if let panel, panel.isVisible { place(panel, duringFloatingMeasurementDrag: true) }
    panel?.releaseIfBubbleFocusGone()
  }

  // MARK: - The native fallback

  /// The page was dropped after repeated crashes: Corc's still art as a native image, never a blank panel.
  func showNativeFallback() {
    guard let content, fallbackView == nil else { return }
    let view: NSView
    if let data = CorcHostAssets.nativeFallbackPNG(), let image = NSImage(data: data) {
      let imageView = NSImageView(image: image)
      imageView.imageScaling = .scaleProportionallyUpOrDown
      view = imageView
    } else {
      let label = NSTextField(labelWithString: "Corc")
      label.alignment = .center
      view = label
    }
    content.addSubview(view, positioned: .below, relativeTo: content.interaction)
    fallbackView = view
    layOutFallback()
  }

  func layOutFallback() {
    guard let content, let fallbackView else { return }
    fallbackView.frame = content.avatarCell
  }
}

extension CorcPanelPlacement {
  var isFloating: Bool {
    if case .floating = self { return true }
    return false
  }
}
