import AppKit
import CommandOSShell
import SessionPaneCore
import SwiftTerm
import SwiftUI

/// Shows one pane's persistent terminal (from `TerminalViewStore`) inside a SwiftUI cell. The host view
/// only borrows the terminal: building or tearing down the host never re-attaches, hides, or replays
/// the pane — so Grid ↔ Single and maximize cannot blank or garble it. All pure logic lives in
/// `SessionPaneCore`; this is thin glue.
struct SessionTerminalView: NSViewRepresentable {
  let pane: SessionPane
  let store: TerminalViewStore
  /// True for the grid's focused cell. Whether its terminal takes keyboard focus is `terminalFocus`'s
  /// call.
  let isFocused: Bool
  /// A click anywhere in the terminal (the terminal itself swallows the mouse event).
  let onClick: () -> Void
  /// Keep the terminal here while this view shows it, even if another surface shows the same pane
  /// (the Agents sheet over the grid — `TerminalHolds`).
  var holdsTerminal = false
  /// The pane was just started, by Launch, New Shell, Sign in or Relaunch: its claim decides whether
  /// the terminal takes focus (R2).
  var newPaneFocus: NewPaneFocus? = nil
  /// The grid's rule for when its cells' terminals take keyboard focus. It outlives this cell's host,
  /// which SwiftUI rebuilds whenever the grid's structure changes. nil outside the grid (the Agents
  /// sheet): the host's own rule, so its terminal takes focus as the host first shows it.
  var terminalFocus: GridTerminalFocus? = nil
  /// How often the user has chosen a pane in the grid: choosing the focused one again sends typing to it.
  var focusChoice = 0

  func makeNSView(context: Context) -> PaneHostView {
    let host = PaneHostView()
    if let terminalFocus { host.focusRule = terminalFocus }
    return host
  }

  func updateNSView(_ host: PaneHostView, context: Context) {
    host.onClick = onClick
    if holdsTerminal { host.hold(pane.id, in: store.holds) }
    // Another surface holds this pane's terminal: leave it there.
    guard store.holds.mayShow(pane.id, in: host) else { return }
    host.embed(store.view(for: pane))
    host.setFocus(isFocused ? GridTerminalFocus.Request(paneID: pane.id, choice: focusChoice) : nil, claim: newPaneFocus)
  }

  /// Take exactly the space offered. Otherwise SwiftUI sizes the host by its Auto Layout fitting size,
  /// which the autoresized terminal pins to its CURRENT frame — so a cell never shrank below the width
  /// it first got, and the grid slid under the Git panel.
  /// Never below one character cell, so the terminal is never squeezed to 0 columns or rows.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PaneHostView, context: Context) -> CGSize? {
    let cell = TerminalMetrics.cellSize
    let size = proposal.replacingUnspecifiedDimensions(by: .zero)
    return CGSize(width: max(size.width, cell.width), height: max(size.height, cell.height))
  }

  static func dismantleNSView(_ host: PaneHostView, coordinator: ()) {
    host.releaseTerminal()
  }
}

/// Container that reparents a borrowed `TerminalView`. SwiftUI can build the next host before it
/// dismantles the previous one, so the terminal is taken defensively (`removeFromSuperview` first) and
/// only released by the host that still holds it.
final class PaneHostView: NSView {
  var onClick: (() -> Void)?
  /// When the terminal takes keyboard focus: the grid's rule, or outside the grid this host's own
  /// (`GridTerminalFocus`). The host itself never decides: a new host must not take focus because it is
  /// new.
  var focusRule = GridTerminalFocus()
  private weak var terminal: TerminalView?
  /// Set while this host holds its pane's terminal, so tearing it down lets go (`TerminalHolds`).
  private weak var holds: TerminalHolds<PaneHostView>?
  /// This cell's request while it is the grid's focused cell.
  private var focusRequest: GridTerminalFocus.Request?
  private var isFocused: Bool { focusRequest != nil }
  /// The new pane's claim while the grid keeps it (`NewPaneFocus`).
  private weak var claim: NewPaneFocus?
  private var clickMonitor: Any?
  private var wheelMonitor: Any?

  func embed(_ view: TerminalView) {
    if let previous = terminal, previous !== view, previous.superview === self {
      focusRule.terminalWillLeave(previous)
      previous.removeFromSuperview()
    }
    terminal = view
    guard view.superview !== self else { return }
    // SwiftUI may build the next host while the last one still holds the terminal: focus it has there
    // stays with it here.
    focusRule.terminalWillLeave(view)
    view.removeFromSuperview()
    // Sized by `placeTerminal()`, never by autoresizing: a host that is not laid out yet (a new window
    // borrowing the terminal) or squeezed for a moment must not shrink it.
    view.autoresizingMask = []
    // A terminal kept at its size while the host is squeezed must not draw over the next cell.
    clipsToBounds = true
    addSubview(view)
    placeTerminal()
  }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    super.resizeSubviews(withOldSize: oldSize)
    placeTerminal()
  }

  /// The terminal fills the host, unless the host holds fewer cells than `PaneSize.smallestUsable`
  /// (after SwiftTerm's scroller reserve) — then it keeps its size (the host clips it) until the host
  /// gets a real one. Resizing to the squeeze would re-wrap the whole buffer at 2 columns
  /// ("co / ck / pi …"), and the damage stays in the scrollback.
  private func placeTerminal() {
    guard let terminal, terminal.superview === self else { return }
    let cell = TerminalMetrics.cellSize
    // The widest scroller SwiftTerm may reserve (a legacy scroller), so the test never passes early.
    let reserve = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    guard
      PaneSize.isUsable(
        width: bounds.width, height: bounds.height, cellWidth: cell.width, cellHeight: cell.height,
        reservedWidth: reserve)
    else { return }
    if terminal.frame != bounds {
      terminal.frame = bounds
    }
  }

  func hold(_ id: UUID, in holds: TerminalHolds<PaneHostView>) {
    self.holds = holds
    holds.hold(id, for: self)
  }

  func releaseTerminal() {
    holds?.releaseAll(from: self)
    holds = nil
    if let terminal, terminal.superview === self {
      focusRule.terminalWillLeave(terminal)
      terminal.removeFromSuperview()
    }
    terminal = nil
  }

  /// The terminal, while this is the grid's focused cell and shows it: where typing goes when no editor
  /// tab is shown (`WorkspaceKeyboardFocus`).
  var focusedTerminal: NSView? {
    guard isFocused, let terminal, terminal.superview === self else { return nil }
    return terminal
  }

  /// `request`: this cell's, while it is the grid's focused cell. The rule decides, on each update,
  /// whether the terminal takes keyboard focus: when the grid's focus moved to it or the user chose it,
  /// never because this host is new — a rebuilt host only keeps focus its terminal had. A pane just
  /// started has a claim, which decides instead (R2). Never pulled back by a status tick.
  func setFocus(_ request: GridTerminalFocus.Request?, claim: NewPaneFocus?) {
    focusRequest = request
    self.claim = claim
    showTerminal()
  }

  /// After the current SwiftUI update, once the host is in the window.
  private func showTerminal() {
    DispatchQueue.main.async { [weak self] in
      guard let self, let terminal = self.terminal, terminal.superview === self else { return }
      self.focusRule.show(terminal, request: self.focusRequest, claim: self.claim)
    }
  }

  /// Leaving the window as the cell is rebuilt (or the window closes): focus the terminal has stays with
  /// it in its next host.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow !== window, let terminal, terminal.superview === self {
      focusRule.terminalWillLeave(terminal)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for monitor in [clickMonitor, wheelMonitor].compactMap({ $0 }) {
      NSEvent.removeMonitor(monitor)
    }
    clickMonitor = nil
    wheelMonitor = nil
    guard window != nil else { return }
    showTerminal()
    clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      if let self, self.contains(event) {
        self.onClick?()
      }
      return event
    }
    // SwiftTerm's `scrollWheel` is not overridable; a terminal with nothing to scroll would swallow
    // the wheel and trap a scrolling grid. Hand it to the grid instead (see `GridWheelRouting`).
    wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      guard let self, self.contains(event), let terminal, let gridScroll = self.enclosingScrollView else {
        return event
      }
      let state = terminal.getTerminal()
      let forwards = GridWheelRouting.forwardsToGrid(
        isGridScrolling: true,
        reportsMouse: terminal.allowMouseReporting && state.mouseMode != .off,
        isAlternateScreen: state.isCurrentBufferAlternate,
        canScrollBack: terminal.canScroll)
      guard forwards else { return event }
      gridScroll.scrollWheel(with: event)
      return nil
    }
  }

  /// Only the on-screen part of the cell: a cell scrolled out of the grid would otherwise catch clicks
  /// and wheels meant for the views around the grid (the Files pane, a banner above it).
  private func contains(_ event: NSEvent) -> Bool {
    event.window === window && visiblyContains(windowPoint: event.locationInWindow)
  }
}
