import AgentSignalsCore
import AppKit
import Foundation
import OrchestrationCore
import SessionPaneCore
import SwiftTerm
import TerminalCore
import TerminalTheming
import ThemeCore

/// ONE SwiftTerm `TerminalView` per pane for the pane's whole life. The view is created and attached
/// (`pane.focus(sink:)`, which replays the pane's full output) exactly once; layout changes (Grid ↔
/// Single, maximize, project switch) only move the same view between host views, so a terminal never
/// receives another pane's bytes and never has to be rebuilt from a partial replay — the old
/// shared-view re-attach garbled the screen that way. One app-wide store (keyed by pane id), so every
/// surface — each project's grid and the Agents sheet — borrows the same view for a pane.
@MainActor
final class TerminalViewStore {
  static let shared = TerminalViewStore()

  private struct Entry {
    let view: TerminalView
    let coordinator: PaneTerminalCoordinator
  }

  private var entries: [UUID: Entry] = [:]
  private var keyMonitor: Any?
  /// Which panes' Option key composes, for the headers' `⌥ Compose` chip. Observed; `entries` is not.
  let composeModes = PaneComposeModes()
  /// Which host keeps a pane's terminal when two show the pane (the Agents sheet over the grid).
  let holds = TerminalHolds<PaneHostView>()
  /// The theme's terminal colors; nil leaves SwiftTerm's own (System dark: today's look).
  private var palette: TerminalPalette?
  /// The keystroke tap's listener (core-three I1b #2): the signals service.
  weak var inputObserver: PaneInputObserving?
  /// Panes whose input is locked (I1b #4, I7), kept for views made later.
  private var lockedPanes: Set<UUID> = []
  /// Adopted successors whose first view attach replays output a headless terminal answered, with the
  /// last frame it consumed (I1b #6). Set off the main actor by adopt; taken by the first `view(for:)`.
  private nonisolated let firstReplays = PendingReplays()
  /// A fresh view's own colors, to put a themed view back for System dark.
  private lazy var viewDefaults = TerminalViewDefaults.capture()

  /// Settings ▸ Terminal reaches the live panes through here: a font change re-fonts every view, a
  /// larger scrollback grows it. No other setting touches a pane.
  init() {
    TerminalMetrics.preferences.follow(liveViews: { [weak self] in self?.entries.values.map(\.view) ?? [] })
  }

  /// The pane's terminal view, created and attached on first request, with the terminal settings of
  /// that moment: font and size, scrollback, and whether Option is Meta (`TerminalPreferences`).
  func view(for pane: SessionPane) -> TerminalView {
    entries[pane.id]?.view ?? makeView(for: pane, cells: nil)
  }

  /// A Codex agent pane's view as the pane starts (`PaneViewStart`, #89): no window and no frame, so `window(of:)` stays nil and nothing draws. It reads its frames and answers its queries as a
  /// shown view does, at its PTY's size, so the rows are the ones the CLI drew for. Making it sends the PTY nothing: only a first frame does, on the path every resize takes (`sizeChanged`). The first mount embeds this view.
  func startOffWindow(_ pane: SessionPane) {
    guard entries[pane.id] == nil else { return }
    let size = pane.session.windowSize()
    _ = makeView(for: pane, cells: size.map { (columns: Int($0.columns), rows: Int($0.rows)) })
  }

  /// `cells`: what its terminal holds until it has a frame; nil is SwiftTerm's own default.
  private func makeView(for pane: SessionPane, cells: (columns: Int, rows: Int)?) -> TerminalView {
    let view = TerminalMetrics.preferences.makeTerminalView(cells: cells)
    if palette != nil { TerminalThemeApplier.apply(palette, to: view, defaults: viewDefaults) }
    installKeyMonitor()
    let coordinator = PaneTerminalCoordinator(pane: pane) { [weak self] input in
      self?.inputObserver?.pane(pane.id, willReceive: input)
    }
    coordinator.setInputLocked(lockedPanes.contains(pane.id))
    // cl5b: after each main-queue turn of frames, one look folds into the pane's lead region.
    coordinator.lookAfterFeeds = { [weak self] in self?.lookAtLeadRegion(of: pane.id) }
    view.terminalDelegate = coordinator
    #if DEBUG
    // The flag's PTY tap starts before the view's first frame, so it holds the view's whole history.
    let terminal = view.getTerminal()
    _ = PtyTaps.shared.start(pane, columns: terminal.cols, rows: terminal.rows)
    #endif
    coordinator.attach(to: view, answeredThrough: firstReplays.take(pane.id))
    entries[pane.id] = Entry(view: view, coordinator: coordinator)
    // This can run inside `updateNSView`: the map records the new view's mode on the next turn (A2).
    composeModes.paneAppeared(pane.id) { [weak view] in view?.optionAsMetaKey }
    return view
  }

  /// The window pane `id`'s terminal view is in right now; nil if it has no view or is not in one.
  func window(of id: UUID) -> NSWindow? {
    entries[id]?.view.window
  }

  /// Pane `id`'s terminal view, if it has one; never makes one.
  func terminal(of id: UUID) -> NSView? {
    entries[id]?.view
  }

  /// What pane `id`'s terminal shows now, for the Codex screen check (CT-122) and the paste rule: its rows,
  /// each up to the terminal's width (`TerminalScreenRows`; a narrowed pane keeps old cells past its edge), the cursor,
  /// whether the CLI shows it, and whether a frame is half drawn — with the view's own facts for the record
  /// of a held write (`ViewFacts`). Nil when the pane has no view; never makes one.
  func screen(of id: UUID) -> PaneScreen? {
    guard let entry = entries[id] else { return nil }
    let terminal = entry.view.getTerminal()
    let rows = TerminalScreenRows.rows(of: terminal)
    let cursor = terminal.getCursorLocation()
    let screen = PaneScreen(
      rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: entry.coordinator.isCursorVisible,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive,
      view: entry.coordinator.viewFacts(of: entry.view))
    // cl5b: the lead region folds this read, in the same main-actor hop (review-cl5d S2).
    return entry.coordinator.withLeadRegion(on: screen)
  }

  /// cl5b: the look after a main-queue turn of frames: a read of the screen, which folds it — for a watched Claude
  /// pane only (review-cl5b L3); no other pane's lead region is ever read. A pane off the alternate screen (Claude's
  /// classic view) has no lead rows, so its look is folded unread, its rows never read.
  private func lookAtLeadRegion(of id: UUID) {
    guard let entry = entries[id], inputObserver?.keepsLeadRegion(of: id) == true else { return }
    guard entry.view.getTerminal().isCurrentBufferAlternate else {
      _ = entry.coordinator.withLeadRegion(on: Self.offTheAlternateScreen)
      return
    }
    _ = screen(of: id)
  }

  /// What a look reads off the alternate screen: no lead rows.
  private static let offTheAlternateScreen = PaneScreen(
    rows: [], cursorRow: 0, cursorColumn: 0, isCursorVisible: true, isAlternateScreen: false)

  /// cl5b: Corc's injector wrote `bytes` into pane `id` at `time`, from any thread. The pane's lead region reads it
  /// as it reads the owner's writes (`LeadRegionInput`): one that may scroll ends the proof of the flow's bottom. The
  /// note lands after a hop to the main queue, so a look in between may still count a proof read before it; moot while
  /// every byte the injector writes is harmless (review-cl5b L6), and stamped with the write's own time.
  nonisolated static func noteAutomationWrite(_ bytes: Data, pane id: UUID, at time: Date) {
    guard let scroll = LeadRegionInput.scroll(ofAutomationWrite: bytes) else { return }
    DispatchQueue.main.async {
      MainActor.assumeIsolated { shared.entries[id]?.coordinator.noteInput(scroll, at: time) }
    }
  }

  /// The theme's terminal colors for every pane's view, now and for views made later. Never touches the
  /// font or the frame: no resize, no SIGWINCH.
  func apply(_ palette: TerminalPalette?) {
    guard palette != self.palette else { return }
    self.palette = palette
    for entry in entries.values {
      TerminalThemeApplier.apply(palette, to: entry.view, defaults: viewDefaults)
    }
  }

  /// Locks or unlocks pane `id`'s input (core-three I1b #4, I7): while locked, the user's keys, pastes,
  /// Enters and mouse reports are dropped before the PTY; focus reports and query answers still go
  /// through. The signals service locks and unlocks it for a rotation's `paused` step and puts the
  /// reason on the pane's banner.
  func setInputLocked(_ isLocked: Bool, pane id: UUID) {
    if isLocked { lockedPanes.insert(id) } else { lockedPanes.remove(id) }
    entries[id]?.coordinator.setInputLocked(isLocked)
  }

  /// Replay at adopt (core-three I1b #6, delta #10, I28), I1c's `AdoptedSuccessorReplay` with corc4's
  /// bound: pane `id` is an adopted successor whose headless terminal consumed (answered) its frames up
  /// to `sequence` while it was staged, and consumes nothing after. Its view's first attach replays the
  /// pane's output: the view's answers to replayed frames up to `sequence` never reach the PTY; every
  /// frame above it — one that landed after the headless terminal's last read, or a live one — gets the
  /// view's answer. Thread-safe: adopt calls it off the main actor, before the pane shows in any listing
  /// (so before its view can be made).
  nonisolated func dropQueryAnswersInFirstReplay(of id: UUID, throughSequence sequence: UInt64) {
    firstReplays.insert(id, answeredThrough: sequence)
  }

  /// Stop live delivery and drop the view — on close, relaunch, or when the pane vanished elsewhere.
  func release(_ id: UUID) {
    lockedPanes.remove(id)
    guard let entry = entries.removeValue(forKey: id) else { return }
    composeModes.forget(id)
    entry.coordinator.detach()
    entry.view.removeFromSuperview()
  }

  /// Sees every key-down before the pane terminal that has the keyboard does:
  /// - Any key may switch the pane's Option mode (SwiftTerm's ⌥⌘O, matched on the layout's letter and
  ///   also in its kitty path), so the compose map re-reads the view once the key is handled (A2).
  /// - A pane toggled to compose mode (Option not Meta) gets nothing from SwiftTerm for ⌥←, ⌥→, ⌥⌫
  ///   and ⌥↩; send the word-editing bytes Meta mode sends (`TerminalOptionKey`) instead. SwiftTerm's
  ///   `doCommand` cannot be overridden, so this catches the key first.
  private func installKeyMonitor() {
    guard keyMonitor == nil else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let (id, view) = paneView(receiving: event) else { return event }
      composeModes.keyDownWillReach(id) { [weak view] in view?.optionAsMetaKey }
      return sendOptionWordKey(event, to: view) ? nil : event
    }
  }

  /// The pane terminal that `event` goes to, if it goes to one.
  private func paneView(receiving event: NSEvent) -> (UUID, TerminalView)? {
    guard let view = event.window?.firstResponder as? TerminalView,
      let id = entries.first(where: { $0.value.view === view })?.key
    else { return nil }
    return (id, view)
  }

  private func sendOptionWordKey(_ event: NSEvent, to view: TerminalView) -> Bool {
    guard
      let bytes = TerminalOptionKey.wordEditingBytes(
        keyCode: event.keyCode, modifierFlags: event.modifierFlags.rawValue, isMeta: view.optionAsMetaKey)
    else { return false }
    view.send(bytes)
    return true
  }

  /// Release every view whose pane is no longer registered anywhere.
  func prune(keeping liveIDs: Set<UUID>) {
    for id in entries.keys where !liveIDs.contains(id) {
      release(id)
    }
  }
}

/// The keystroke tap's listener (core-three I1b #2, A10): told of each of the user's own keys, pastes
/// and Enters in a pane, before the bytes reach the PTY — never of focus, mouse or query answers.
@MainActor
protocol PaneInputObserving: AnyObject {
  func pane(_ id: UUID, willReceive input: PaneInputKind)
  /// cl5b: pane `id` is a watched Claude pane, whose view keeps a lead region worth a look after its frames.
  func keepsLeadRegion(of id: UUID) -> Bool
}

/// Live wiring between one pane and its one terminal view: PTY frames in, keystrokes and resizes out.
// `@unchecked Sendable`: same bridging shape as before this lane — the sink runs on the pane's drain
// thread and touches `terminalView` and `input` ONLY inside `DispatchQueue.main.async`; `attach`/`detach`,
// the lock and replay calls and the TerminalViewDelegate callbacks (SwiftTerm calls them on the main
// thread) are main-thread only.
final class PaneTerminalCoordinator: NSObject, TerminalViewDelegate, @unchecked Sendable {
  /// How long the view's size must hold still before the child hears it (one SIGWINCH per drag, not
  /// one per drag tick).
  private static let resizeQuietPeriod: TimeInterval = 0.12

  private let pane: SessionPane
  private weak var terminalView: TerminalView?
  private var shellDrain: ShellFrameDrain?
  private var shellAttachRetry: Task<Void, Never>?
  private var shellAttachment: SessionPane.ShellFrameAttachment?
  private let resizes: ResizeDebouncer
  /// The keystroke tap, the input lock and replay at adopt (core-three I1b #2, #4, #6).
  private var input = PaneInputRouter()
  /// One user paste goes to the PTY as one write (review-i1b round 2, N4).
  private var pastes = PaneWriteCoalescer()
  /// Whether the CLI shows its cursor, from the same frames the view draws, in the same order (CT-122).
  private var cursor = CursorVisibilityTracker()
  /// When the view last changed size (`ViewFacts.isAcrossResize`, CX8d): the terminal has the new height at once, and the CLI redraws after the PTY hears it. Main thread.
  private var lastSizeChange: TimeInterval?
  /// Told of the user's own input before it is written (the signals service, through the store).
  private let onUserInput: @MainActor (PaneInputKind) -> Void

  init(pane: SessionPane, onUserInput: @escaping @MainActor (PaneInputKind) -> Void = { _ in }) {
    self.pane = pane
    self.onUserInput = onUserInput
    // Through the pane, so the child's SIGWINCH redraw is not read as it working.
    self.resizes = ResizeDebouncer(quietPeriod: Self.resizeQuietPeriod, minimum: .smallestUsable) { [pane] size in
      try pane.resize(rows: size.rows, columns: size.columns)
    }
  }

  /// `answeredThrough`: the pane is an adopted successor whose headless terminal consumed its frames up
  /// to this one. Each frame is tagged at sink-call time (`FirstAttachReplay`): the view's answers to a
  /// frame this attach replays at or below the bound are dropped (I1b #6, I28).
  @MainActor func attach(to view: TerminalView, answeredThrough: UInt64? = nil) {
    terminalView = view
    #if DEBUG
    let tap = PtyTaps.shared.tap(for: pane.id)
    self.tap = tap
    let tracing = tap != nil
    #else
    let tracing = false
    #endif
    // A diagnostic frame tap keeps its exact original stream, including the time each replay frame was reported.
    if pane.metadata.kind == .shell, answeredThrough == nil, !tracing {
      attachShell()
      return
    }
    let replay = answeredThrough.map(FirstAttachReplay.init(answeredThrough:))
    let focus = { [weak self, pane, frames] in
      pane.focus { frame in
        let bytes = ArraySlice(frame.bytes)
        let isAnswered = replay?.isAnswered(frame.sequence) ?? false
        let fed = FedFrame(session: frame.sessionID, sequence: frame.sequence, nanos: frame.monotonicNanoseconds)
        // Counted before the hop: a look can tell a frame on its way from one never read (`ViewFeed`).
        frames.handed(at: ProcessInfo.processInfo.systemUptime)
        #if DEBUG
        tap?.record(Self.tapped(frame))
        #endif
        DispatchQueue.main.async {
          self?.feed(bytes, isAnswered: isAnswered)
          self?.noteFed(fed)
          #if DEBUG
          tap?.record(Self.tappedFeed(frame.sequence))
          #endif
        }
      }
    }
    if let replay { replay.attaching(focus) } else { focus() }
  }

  @MainActor private func attachShell() {
    let drain = ShellFrameDrain(read: { [weak pane] offsets, limit in
      pane?.tryFrames(in: offsets, limit: limit)
    }) { [weak self] frame in
      guard let self else { return }
      feed(ArraySlice(frame.bytes), isAnswered: false)
      noteFed(FedFrame(session: frame.sessionID, sequence: frame.sequence, nanos: frame.monotonicNanoseconds))
    }
    shellDrain = drain
    let attach = { [weak self, pane, frames] in
      guard let self else { return true }
      self.shellAttachment = pane.tryFocusOffsets { offsets in
        frames.handed(count: offsets.count, at: ProcessInfo.processInfo.systemUptime)
        drain.handed(offsets)
      } live: { offset, _ in
        frames.handed(at: ProcessInfo.processInfo.systemUptime)
        drain.handed(offset..<(offset + 1))
      }
      return self.shellAttachment != nil
    }
    guard !attach() else { return }
    // A concurrent host replay owns its lock. Retry on a later turn so this window keeps dispatching input.
    shellAttachRetry = Task { @MainActor in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(1))
        if Task.isCancelled || attach() { return }
      }
    }
  }

  /// Feeds one frame to the view. SwiftTerm answers a query from inside `feed`, so the router knows
  /// which frame an answer belongs to (I1b #6).
  @MainActor
  private func feed(_ bytes: ArraySlice<UInt8>, isAnswered: Bool) {
    guard let terminalView else { return frames.took(bytes: 0, at: ProcessInfo.processInfo.systemUptime) }
    input.willFeed(isAnswered: isAnswered)
    terminalView.feed(byteArray: bytes)
    cursor = cursor.feeding(bytes)
    frames.took(bytes: bytes.count, at: ProcessInfo.processInfo.systemUptime)
    input.didFeed()
  }

  /// The CLI shows its cursor, as of the last frame the view drew. Main thread.
  var isCursorVisible: Bool { cursor.isCursorVisible }

  /// cl5b: the region rule's fold of this view (`ClaudeLeadRegionWatch`): a look after each main-queue turn of frames
  /// and at every read of the screen, and every write that may scroll — the owner's (`admitted`) and Corc's
  /// injector's (`TerminalViewStore.noteAutomationWrite`). Dropped with the view. Main thread.
  private var region = ClaudeLeadRegionWatch()
  /// The newest frame the view took; nil before the first.
  private var fedFrame: FedFrame?
  /// The view took frames since the last look.
  private var isLookDue = false
  private var isLookScheduled = false
  /// Reads the pane's screen, which folds a look (`TerminalViewStore.screen(of:)`). Main thread.
  var lookAfterFeeds: (@MainActor () -> Void)?

  /// The view took `frame`: a look is due, once per main-queue turn.
  @MainActor
  private func noteFed(_ frame: FedFrame) {
    fedFrame = frame
    frames.tookFrame(sequence: frame.sequence)
    isLookDue = true
    guard !isLookScheduled else { return }
    isLookScheduled = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        self?.isLookScheduled = false
        self?.lookAfterFeeds?()
      }
    }
  }

  /// `screen` with the view's lead region, folding `screen` into it first when the view took frames since the last
  /// look: the look and the read are one main-actor hop, through the newest frame the view took (review-cl5d S2).
  @MainActor
  func withLeadRegion(on screen: PaneScreen) -> PaneScreen {
    if isLookDue, let fed = fedFrame {
      region = region.looking(at: screen, session: fed.session, fedThrough: fed.sequence, at: fed.readAt())
      // A half-drawn look is no reading (review-cl5d S3): the next read looks again.
      isLookDue = screen.isRedrawing
    }
    return screen.with(leadRegion: region.snapshot)
  }

  /// A write that may scroll went to the PTY at `time`.
  @MainActor
  func noteInput(_ scroll: ClaudeLeadRegionWatch.InputScroll, at time: Date) {
    region = region.notingInput(scroll, at: time)
  }

  /// The frames handed to the view and taken by it, with the bytes and the times, for the record of a held
  /// write. Handed on the pane's read thread, taken and read on the main thread.
  private let frames = ViewFeed()

  /// The view beside its rows (`ViewFacts`): its size and its PTY's, its top visible row and SwiftTerm's
  /// private `yBase` (the buffer's line count less its rows), its feed, and whether it has the keyboard.
  /// Main thread.
  @MainActor
  func viewFacts(of view: TerminalView) -> ViewFacts {
    let terminal = view.getTerminal()
    let pty = pane.session.windowSize()
    let lineCount = ViewFacts.lineCount(atLeast: terminal.rows) { terminal.bufferLine(atRow: $0) != nil }
    let focus = ViewFacts.Focus(
      isFirstResponder: view.window?.firstResponder === view, isWindowKey: view.window?.isKeyWindow ?? false,
      isAppActive: NSApp.isActive, isFocusReporting: cursor.isFocusReporting)
    return ViewFacts(
      columns: terminal.cols, rows: terminal.rows, ptyColumns: pty.map { Int($0.columns) }, ptyRows: pty.map { Int($0.rows) },
      topVisibleRow: terminal.getTopVisibleRow(), bufferBase: lineCount - terminal.rows,
      feed: frames.snapshot(at: ProcessInfo.processInfo.systemUptime), focus: focus,
      secondsSinceSizeChange: lastSizeChange.map { ProcessInfo.processInfo.systemUptime - $0 })
  }

  func setInputLocked(_ isLocked: Bool) {
    input.setLocked(isLocked)
  }

  @MainActor func detach() {
    shellAttachRetry?.cancel()
    shellAttachRetry = nil
    if let shellAttachment, let shellDrain {
      pane.hide(renderedThrough: shellDrain.ownedThrough ?? shellAttachment.startsAfter)
    } else if shellDrain == nil {
      pane.hide()
    }
    shellAttachment = nil
    shellDrain?.cancel()
    shellDrain = nil
    terminalView = nil
    #if DEBUG
    PtyTaps.shared.end(pane)
    #endif
  }

  #if DEBUG
  /// The flag's PTY tap of this pane (`PtyTaps`); nil without the flag. Main thread.
  private var tap: PtyTap?

  /// A frame handed to the view, as the tap keeps it.
  private static func tapped(_ frame: TerminalFrame) -> PtyTapRecord {
    var out = PtyTapRecord.now("out").with(bytes: frame.bytes)
    out.seq = frame.sequence
    out.readNs = frame.monotonicNanoseconds
    return out
  }

  /// The view took frame `sequence`.
  private static func tappedFeed(_ sequence: UInt64) -> PtyTapRecord {
    var fed = PtyTapRecord.now("fed")
    fed.seq = sequence
    return fed
  }
  #endif

  // MARK: TerminalViewDelegate — keyboard input and window events

  /// Through the pane, so the redraw after a focus report is not read as it working. Every write goes
  /// through the router first: a locked pane's input and a replayed query's answer are dropped, and the
  /// user's own input is recorded before it is written.
  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    let bytes = Data(data)
    if let kind = admitted(bytes), let whole = coalesced(bytes, kind: kind) { try? pane.write(whole) }
  }

  /// SwiftTerm sends a paste as three writes in one turn (`ESC[200~`, the text, `ESC[201~`): they go
  /// to the PTY as one, so an automation write can't take the session's write lock inside the paste
  /// (N4). A paste whose end never comes is written at the end of the turn. A terminal reply is never
  /// held inside a paste: the coalescer lets it out at once. Main thread.
  private func coalesced(_ bytes: Data, kind: PaneInputKind) -> Data? {
    let wasHolding = pastes.isHolding
    let whole = pastes.take(bytes, kind: kind, isInPasteAfter: input.isInPaste)
    if whole == nil, !wasHolding {
      DispatchQueue.main.async { [weak self] in
        guard let self, let rest = pastes.flush() else { return }
        try? pane.write(rest)
      }
    }
    return whole
  }

  /// Routes one write from the view; its kind when it goes to the PTY, nil when it is dropped. Main
  /// thread (SwiftTerm's delegate).
  private func admitted(_ bytes: Data) -> PaneInputKind? {
    guard case .forward(let kind) = input.route(bytes) else { return nil }
    #if DEBUG
    tap?.record(PtyTapRecord.now("src").with(bytes: bytes).sourced("user.\(kind)"))
    #endif
    if kind.isUserInput { MainActor.assumeIsolated { onUserInput(kind) } }
    // cl5b: a write that may scroll ends the lead region's proof of the flow's bottom (`LeadRegionInput`).
    if let scroll = LeadRegionInput.scroll(bytes, kind: kind) { MainActor.assumeIsolated { noteInput(scroll, at: Date()) } }
    return kind
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    guard newCols > 0, newRows > 0 else { return }
    lastSizeChange = ProcessInfo.processInfo.systemUptime
    #if DEBUG
    var size = PtyTapRecord.now("size")
    size.cols = newCols
    size.rows = newRows
    tap?.record(size)
    #endif
    resizes.request(PaneSize(rows: UInt16(newRows), columns: UInt16(newCols)))
  }

  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func scrolled(source: TerminalView, position: Double) {}
  /// ⌘-click on a link (#72): an http(s) web link opens in the default browser (slice 1); a file path goes
  /// to `TerminalPathOpener` (slice 2: editor inside the project, Finder outside). Nothing else opens.
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
    if let url = TerminalLinkPolicy.webURL(for: link) {
      NSWorkspace.shared.open(url)
      return
    }
    MainActor.assumeIsolated { TerminalPathOpener.open(link, in: pane) }
  }
  func clipboardCopy(source: TerminalView, content: Data) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// A frame the view took (cl5b): its PTY session, its number, and when the PTY delivered it.
private struct FedFrame: Sendable {
  let session: UUID
  let sequence: UInt64
  let nanos: UInt64

  /// Its read time on the wall clock, as the monitor stamps the same frame (`SessionPaneOutput`).
  func readAt() -> Date {
    let now = PaneClock.nowNanos()
    return Date().addingTimeInterval(-(now > nanos ? Double(now - nanos) / 1_000_000_000 : 0))
  }
}

/// Replay bounds set from any thread and taken once on the main thread.
// `@unchecked Sendable`: `bounds` is read and written only under `lock`.
private final class PendingReplays: @unchecked Sendable {
  private let lock = NSLock()
  private var bounds: [UUID: UInt64] = [:]

  func insert(_ id: UUID, answeredThrough sequence: UInt64) {
    lock.withLock { bounds[id] = max(sequence, bounds[id] ?? sequence) }
  }

  /// `id`'s bound, if one was set; it is not pending any more.
  func take(_ id: UUID) -> UInt64? {
    lock.withLock { bounds.removeValue(forKey: id) }
  }
}

/// The store's nonisolated `dropQueryAnswersInFirstReplay(of:throughSequence:)` (I1b) is the seam: it
/// keeps the bound until the pane's first view is made, and that view's coordinator drops its answers to
/// the replayed frames at or below it (`FirstAttachReplay`, `PaneInputRouter`). The conformance lives in
/// this file: `AdoptedSuccessorReplay` inherits `Sendable`, which a class may take only in its own file.
extension TerminalViewStore: AdoptedSuccessorReplay {}
