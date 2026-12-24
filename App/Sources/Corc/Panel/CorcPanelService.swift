import AppKit
import CommandOSShell
import CorcAvatarHost
import SettingsCore
import SwiftUI

/// Corc's floating panel (plan §4.7): the one non-activating panel with the avatar and, beside it, the bubble.
///
/// This file holds the lifecycle and the seams; `CorcPanelService+Placement.swift` builds and places the panel;
/// `CorcPanelService+Workspace.swift` brings the workspace window back. The rules (layout, placement, the sleep and
/// wake sequencing, the window settings) are in CorcAvatarCore, where `swift test` covers them.
///
/// - Nothing is created before `start()`, and `start()` does nothing in a snapshot run (`isLive`).
/// - U3's question field starts key focus through `takeKeyFocus()`, a press in the field, or a click on Corc that
///   opens the question part. Tab can then move through the bubble's visible controls.
/// - Settings are read through `SettingsStore`, live, and never written.
@MainActor
final class CorcPanelService: CorcPanelHosting, CorcActivityReceiving, CorcAskCues, CorcAnswerCues, CorcKeyFocusing,
  CorcWorkspaceWindowShowing
{
  /// How long a click on Corc keeps him listening, when no question field took over.
  static let clickListeningSeconds: Double = 2.5

  let dependencies: CorcDependencies
  /// Set once by `CorcServices.init`, after the bubble (which holds the asks and the answers) is built. Weak:
  /// `CorcServices` owns the bubble, and the bubble leads back here through the asks and the answers.
  private weak var bubble: (any CorcBubbleProviding)?

  var isStarted = false
  var isStopped = false

  // What start() builds.
  var workspace: CorcWorkspaceWatch?
  var screen: CorcScreenWatch?
  var keys: CorcKeyActivityWatch?

  // What the first visible placement builds.
  var runner: CorcAvatarRunner?
  var panel: CorcPanelWindow?
  var content: CorcPanelContentView?
  var bubbleHost: CorcBubbleHostingView?
  var bubbleMeasure: CorcBubbleMeasure?
  var fallbackView: NSView?
  var panelObservers: [NSObjectProtocol] = []

  // State the panel holds for the director and the placement.
  var placement = CorcPanelPlacement.hidden
  /// Where Corc floated last: his (the avatar's) bottom right corner.
  var floatingAnchor: CGPoint?
  /// Where a never-dragged Corc floats now: in memory only, never saved (`CorcPanelLayout.restingSpot`).
  var restingSpot: CGPoint?
  /// Which side and edge of Corc the open bubble sits on; chosen when it opens, kept while it fits, nil when closed.
  var bubbleArrangement: CorcPanelLayout.Arrangement?
  var isPanelUncovered = true
  var openWindow: OpenWindowAction?
  var waitingCount = 0
  var isFieldEngaged = false
  var clickListening: Task<Void, Never>?

  init(dependencies: CorcDependencies) {
    self.dependencies = dependencies
  }

  /// Called once by `CorcServices.init`: the content the panel embeds beside the avatar. The panel asks for the
  /// bubble's changes here, once (the seam's rule), and measures the bubble again after each.
  func attach(bubble: any CorcBubbleProviding) {
    self.bubble = bubble
    bubble.observeContentChanges { [weak self] in self?.scheduleBubbleMeasure() }
  }

  /// The bubble's content for a new panel; empty until U2 fills the bubble.
  func makeBubbleView() -> AnyView {
    bubble?.bubbleView() ?? AnyView(EmptyView())
  }

  // MARK: - Lifecycle

  func start() {
    guard dependencies.isLive, !isStarted, !isStopped else { return }
    isStarted = true
    floatingAnchor = CorcFloatingSpot(defaults: AppDefaults.store).load()
    dependencies.settings.onChange(of: [.corcShow, .corcFloatWhenMinimized, .corcAlwaysOnTopWhileFloating, .corcAnimate, .corcSize]) {
      [weak self] _ in self?.refresh()
    }
    workspace = CorcWorkspaceWatch { [weak self] in self?.refresh() }
    screen = CorcScreenWatch(
      onChange: { [weak self] in
        self?.pushVisibility()
        self?.pushMotion()
      },
      // A display added, removed or resized: the floating spot is clamped onto the displays again.
      onDisplaysChange: { [weak self] in
        self?.restingSpot = nil
        self?.refresh()
      })
    keys = CorcKeyActivityWatch { [weak self] in self?.paneActivity() }
    // The workspace window may not exist yet when launch ends: look once it has had a moment, and again on every
    // window notice.
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      self?.workspace?.refresh()
    }
  }

  func stop() async {
    guard !isStopped else { return }
    isStopped = true
    keys?.stop()
    screen?.stop()
    workspace?.stop()
    clickListening?.cancel()
    panelObservers.forEach(NotificationCenter.default.removeObserver)
    panelObservers = []
    // The animation stops before the web view goes (the host bounds the wait), then the panel closes.
    let running = runner
    runner = nil
    await running?.shutdown()
    closePanel()
  }

  // MARK: - Activity

  func paneActivity() {
    runner?.conductor?.paneActivity()
  }

  func asksWaiting(_ count: Int) {
    waitingCount = max(count, 0)
    runner?.conductor?.asksWaiting(waitingCount)
  }

  // MARK: - Ask cues

  /// Before the page is ready there is no conductor: `pushState(to:)` replays the waiting count then, and the cue
  /// plays after Corc's wave. The VoiceOver words for a new ask are U2's ("New ask: …"); the panel posts none.
  func newAsk() {
    runner?.conductor?.newAsk()
  }

  func askAnswered() { runner?.conductor?.send(.askAnswered) }

  func paneHeld() { runner?.conductor?.paneHeld() }

  func rotationFinished() { runner?.conductor?.send(.rotationFinished) }

  // MARK: - Answer cues

  func userEngaged() {
    isFieldEngaged = true
    clickListening?.cancel()
    runner?.conductor?.send(.userEngaged)
  }

  func userDisengaged() {
    isFieldEngaged = false
    runner?.conductor?.send(.userDisengaged)
  }

  func helpSearching(_ isSearching: Bool) { runner?.conductor?.send(.helpSearching(isSearching)) }

  func modelWaitStarted() { runner?.conductor?.send(.modelWaitStarted) }

  func answerAppeared(wordCount: Int) { runner?.conductor?.send(.answerAppeared(wordCount: wordCount)) }

  func cannotAnswer() { runner?.conductor?.send(.cannotAnswer) }

  // MARK: - Key focus

  func takeKeyFocus() {
    panel?.allowKey()
  }

  func questionFieldBlurred() {
    panel?.questionFieldBlurred()
  }

  func escapeFromBubble() {
    (bubble as? CorcBubbleService)?.questionPart(.escape)
  }

  func resignKeyFocus() {
    panel?.disallowKey()
  }

  /// The panel stopped being key: the owner went back to a pane or a window. The question field is no longer in
  /// use, whatever its focus state says, so Corc can rest and sleep again.
  func panelResignedKey() {
    guard isFieldEngaged else { return }
    isFieldEngaged = false
    runner?.conductor?.send(.userDisengaged)
  }

  // MARK: - Clicks on Corc

  /// A click on Corc (not on the question field): he listens for a moment, unless the field has taken over, and the
  /// bubble opens or closes its question part. A click that leaves the part open puts the cursor in its field
  /// (Chase's ruling, 2026-10-29): the panel takes key after the next measure. A click that closes it takes no key,
  /// and the close gives key back (`resignKeyFocus()`). VoiceOver's press on Corc comes here too.
  func avatarClicked() {
    runner?.conductor?.send(.userEngaged)
    bubble?.avatarClicked()
    bubbleMeasure?.focusTextInput(bubble?.isQuestionOpen == true)
    clickListening?.cancel()
    guard !isFieldEngaged else { return }
    clickListening = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(Self.clickListeningSeconds))
      guard !Task.isCancelled, let self, !self.isFieldEngaged else { return }
      self.runner?.conductor?.send(.userDisengaged)
    }
  }

  /// The pointer is over Corc: a sleeping Corc wakes (the director ignores it otherwise).
  func avatarHovered() {
    runner?.conductor?.send(.wake)
  }

  // MARK: - What the director is told

  func pushVisibility() {
    let visibility = CorcPanelVisibility(
      placement: placement, isUncovered: isPanelUncovered, isScreenLocked: screen?.isLocked ?? false,
      isScreenAsleep: screen?.isAsleep ?? false)
    runner?.conductor?.send(.visible(visibility.isVisible))
  }

  func pushMotion() {
    let allowed = corcMotionAllowed(animates: dependencies.settings.corcAnimates, reduceMotion: screen?.reducesMotion ?? false)
    runner?.conductor?.send(.motionAllowed(allowed))
  }

  /// The page is ready: tell the new conductor everything the panel already knows. Asks that waited while the page
  /// loaded get their cue after Corc's wave.
  func pushState(to conductor: CorcAvatarConductor) {
    pushMotion()
    pushVisibility()
    conductor.pageReady(asksWaiting: waitingCount)
  }
}
