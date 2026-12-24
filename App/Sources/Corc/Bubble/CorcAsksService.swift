import AppKit
import CommandOSShell
import CorcAsksCore
import Observation
import SwiftUI

/// Corc's asks (plan §4.4; step 6 U2): one snapshot of the live services (`CorcAskSourcesReader`), folded into the
/// run's ONE book (`CorcAskFold`: unseen, then updated, then visible — README contract 3), the notice sweep after each
/// fold (contract 5), and the panel's cues: `asksWaiting` first, then at most one cue per snapshot, then the one sound
/// call. A new snapshot follows every board publish or clear (coalesced to one per main-actor turn, so a post and its
/// banner's publish in one turn are never split), every waiting-alert change, a setting change, the next banner
/// expiry and the note's, and a slow tick for the sources that tell no one (messages, playbooks, files).
///
/// Clicks — the bubble's and every cell's banner — go through the one dispatcher (`CorcAskDispatcher.swift`).
@MainActor
@Observable
final class CorcAsksService: CorcAsksPublishing, CorcOpenAsksReading {
  /// The slow tick for the sources that tell no one when they change.
  static let tickInterval: TimeInterval = 2

  @ObservationIgnored let dependencies: CorcDependencies
  @ObservationIgnored private let sounds: CorcSounds
  /// The panel's inputs U2 calls: `asksWaiting`, the four ask cues, and key resign before a sheet route.
  @ObservationIgnored let panel: any CorcAskPanelInputs
  /// The one book of the run (CorcAsksCore README, contract step 3). Written only by a fold here and by a click's
  /// plan (`CorcAskDispatcher.swift`), always on the CURRENT book.
  @ObservationIgnored var book = CorcAskBook()
  /// The finished rotations already cued (`CorcAskFold`).
  @ObservationIgnored private var cuedRotations: Set<CorcAskID> = []
  /// The failed messages Send Again found in their pane's records: Show only, for the rest of the run.
  @ObservationIgnored var reachedAfterAll: Set<UUID> = []
  /// The panel's ear for a size change (`CorcBubbleProviding.observeContentChanges`), set once by the bubble.
  @ObservationIgnored var onContentChange: (@MainActor () -> Void)?
  /// What the bubble drew when the panel was last told.
  @ObservationIgnored private var toldLayout: CorcBubbleLayout?

  /// What the bubble shows: the book's visible asks.
  private(set) var visible: [CorcAsk] = []
  /// The bubble's stack and the note of the last click.
  var bubble = CorcBubbleModel()

  @ObservationIgnored private var isStarted = false
  /// One refresh per main-actor turn (`CorcRefreshGate`).
  @ObservationIgnored private var gate = CorcRefreshGate()
  @ObservationIgnored private var boardObserver: UUID?
  @ObservationIgnored private var tick: Timer?
  @ObservationIgnored private var wake: Timer?

  init(dependencies: CorcDependencies, sounds: CorcSounds, panel: any CorcAskPanelInputs) {
    self.dependencies = dependencies
    self.sounds = sounds
    self.panel = panel
  }

  // MARK: CorcAsksPublishing

  func start() {
    guard dependencies.isLive, !isStarted else { return }
    isStarted = true
    boardObserver = dependencies.automation?.hub.board.addChangeObserver { [weak self] _ in self?.sourcesChanged() }
    dependencies.waitingAlerts.onAlertsChanged = { [weak self] in self?.sourcesChanged() }
    dependencies.settings.onChange(of: [.corcShowAsksInBubble]) { [weak self] _ in self?.sourcesChanged() }
    tick = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    refresh()
  }

  func stop() {
    isStarted = false
    tick?.invalidate()
    wake?.invalidate()
    (tick, wake) = (nil, nil)
    if let boardObserver { dependencies.automation?.hub.board.removeChangeObserver(boardObserver) }
    boardObserver = nil
    dependencies.waitingAlerts.onAlertsChanged = nil
  }

  /// A source changed: ONE new snapshot on a later main-actor turn, however many changes this turn makes, so a post
  /// and its banner's publish in one turn are swept once, after both (`CorcRefreshGate`).
  func sourcesChanged() {
    guard isStarted, gate.changed() else { return }
    Task { @MainActor [weak self] in
      self?.gate.running()
      self?.refresh()
    }
  }

  // MARK: CorcOpenAsksReading

  func openAskKinds() -> [CorcAskKind] {
    visible.map(\.kind)
  }

  // MARK: The fold

  /// One snapshot, folded (README contract 3), then the sweep (contract 5), then the panel's inputs. Also run at each
  /// click before its plan, so a latch never outlives its ask even while the service is not started.
  func refresh() {
    guard dependencies.isLive else { return }
    let sources = snapshot()
    let fold = CorcAskFold.fold(
      sources, book: book, cuedRotations: cuedRotations, showsAsks: dependencies.settings.corcShowsAsksInBubble)
    book = fold.book
    cuedRotations = fold.cuedRotations
    AgentNotice.sweep(liveAsks: Set(fold.asks.map(\.id)))
    // Set only on a change: each set redraws the bubble, and the tick folds every 2 s.
    if visible != fold.visible { visible = fold.visible }
    var next = bubble.folded(visibleCount: fold.visible.count)
    if next.note != nil, next.noteExpiry(after: sources.now) == nil { next = next.noting(nil, at: sources.now) }
    if next != bubble { bubble = next }
    contentMaybeChanged()
    guard isStarted else { return }
    panel.asksWaiting(fold.visible.count)
    if let cue = fold.cue { play(cue) }
    sounds.policy.newAsksAppeared(count: fold.newCount, isEnabled: sounds.isEnabled)
    if let announcement = fold.announcement { announce(announcement) }
    scheduleWake(after: sources)
  }

  /// A FRESH snapshot of the live state, read now.
  func snapshot() -> AskSources {
    let sources = CorcAskSourcesReader(dependencies: dependencies).snapshot(now: Date(), reachedAfterAll: reachedAfterAll)
    #if DEBUG
      return CorcAskSimulation.adding(showsSampleAsks, to: sources)
    #else
      return sources
    #endif
  }

  func play(_ cue: CorcAskCue) {
    switch cue {
    case .newAsk: panel.newAsk()
    case .paneHeld: panel.paneHeld()
    case .askAnswered: panel.askAnswered()
    case .rotationFinished: panel.rotationFinished()
    }
  }

  /// The bubble's note (why a click ran nothing): shown until the next click or its lifetime, and said to VoiceOver
  /// once, when it is set (review-u2 LOW-6). nil clears it.
  func say(_ note: String?) {
    bubble = bubble.noting(note, at: Date())
    if let note { announce(note) }
    contentMaybeChanged()
  }

  /// VoiceOver says the snapshot's new ask (plan §4.7), Corc's only new-ask announcement, or the bubble's note.
  private func announce(_ announcement: String) {
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
  }

  /// A new snapshot when the next banner expires or the note goes: nothing else tells the bubble then.
  private func scheduleWake(after sources: AskSources) {
    wake?.invalidate()
    wake = nil
    let now = Date()
    guard let next = [sources.nextExpiry, bubble.noteExpiry(after: now)].compactMap({ $0 }).min() else { return }
    wake = Timer.scheduledTimer(withTimeInterval: max(0.05, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }

  // MARK: The bubble

  /// What the bubble draws now.
  func layout() -> CorcBubbleLayout {
    bubble.layout(visible, now: Date())
  }

  /// A question-part event (`CorcBubbleModel.questionPart`). True when the part closed now: stop the question in
  /// flight, once.
  func questionPart(_ event: CorcQuestionPartEvent, state: CorcQuestionPartState) -> Bool {
    let change = bubble.questionPart(event, state: state)
    bubble = change.model
    contentMaybeChanged()
    return change.cancelsQuestion
  }

  /// After every change of the model (a fold, a click, "N more", a question-part event): tells the panel to measure
  /// the bubble again when what it draws changed. Never called from a view's body.
  func contentMaybeChanged() {
    let now = layout()
    guard now != toldLayout else { return }
    toldLayout = now
    onContentChange?()
  }

  /// The bubble's own size changed with nothing in the model changing (U3's answer appeared or went): measure again.
  func contentGeometryChanged() {
    onContentChange?()
  }

  /// The workspace window, as the grid on screen finds it: `FailoverConfirm` shows its sheet there.
  var workspaceWindow: NSWindow? {
    dependencies.waitingAlerts.workspaceWindow
  }

  #if DEBUG
    /// Debug ▸ Show Corc's Sample Asks: one ask of each kind on a pane no agent runs (`CorcAskSimulation`).
    var showsSampleAsks = false {
      didSet { refresh() }
    }
  #endif
}
