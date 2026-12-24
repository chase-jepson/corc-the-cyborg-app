import AppKit

/// Owner ruling R2 (2026-10-02): a shell or agent pane the user starts takes keyboard focus, so the
/// first command can be typed at once, as with VS Code's new terminal. The click that starts it —
/// Launch, the empty pane's New Shell, Sign in, Relaunch — begins a claim, and the pane's terminal
/// takes focus when its cell offers it in the window. That can be seconds after the click ("Starting
/// shell…", "Creating copy…", an agent's resume lookup), so the claim lapses if the user moves on
/// first: a key or a mouse button pressed in any Corc window, a menu opened (a click in the menu
/// bar reaches no window), or another app made active. Focus then stays where the user put it.
/// Dictation and Voice Control insert text with no key-down: dictating where focus already was while a
/// start runs does not end the claim, so the terminal can take focus mid-dictation (review LOW-2; known,
/// kept).
///
/// Once the terminal has focus, the claim holds it for `holdPeriod`. A move away that none of those
/// explain is the app's or AppKit's, not the user's — a popover closing, a removed button handing its
/// focus on, the terminal moving to a rebuilt cell — and focus goes back: at most `maximumReturns`
/// times after another view took it, while focus merely lost to the window as a cell is rebuilt always
/// goes back (up to `maximumLostReturns`, which only stops a loop).
@MainActor
public final class NewPaneFocus {
  /// Where the claim is.
  public enum Phase: Equatable, Sendable {
    /// From the click until the terminal takes focus, or the user moves on.
    case waiting
    /// The terminal has focus: a move the user did not make goes back until the hold ends.
    case holding
    /// Over: the hold ended, the user moved on, or the launch failed.
    case done
  }

  /// How long the terminal keeps focus against moves the user did not make: past a popover's close.
  public static let holdPeriod: Duration = .seconds(1)
  /// How often the hold puts focus back after another view that shows took it. Something that keeps
  /// taking it wins: no tug of war.
  static let maximumReturns = 3
  /// How often the hold puts back focus that was only lost: to the window, or to a view that left it.
  /// Each rebuild of the pane's cell loses focus once as its terminal moves (review LOW-1: four in the
  /// hold used up the old budget and left typing on the window, dropped until a click). Only a loop
  /// reaches this.
  static let maximumLostReturns = 20

  public private(set) var phase = Phase.waiting
  /// A cell has offered its terminal, so it has seen the claim.
  private var wasOffered = false
  private let holdPeriod: Duration
  /// Each press ends the claim. The watch keeps the claim alive until then, or until it ends.
  private(set) var input: WindowInputWatch?
  private var observers: [NSObjectProtocol] = []
  private weak var terminal: NSView?
  private weak var window: NSWindow?
  private var responderWatch: NSKeyValueObservation?
  private var holdEnd: Task<Void, Never>?
  private var returns = 0
  private var lostReturns = 0

  /// Begins the claim, at the user's click.
  public init(holdPeriod: Duration = NewPaneFocus.holdPeriod) {
    self.holdPeriod = holdPeriod
    input = WindowInputWatch(onPress: { self.finish() })
    observers = [NSMenu.didBeginTrackingNotification, NSApplication.didResignActiveNotification].map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { self.finish() }
      }
    }
  }

  /// The user has not moved on, and the terminal has not had focus yet: the new pane becomes the grid's
  /// focused pane. Otherwise focus — the grid's and the keyboard's — stays where the user put it.
  public var wantsFocus: Bool { phase == .waiting }

  /// Over, and a cell has seen it: the grid can let it go. Until a cell has, the claim keeps the pane's
  /// first cell from taking focus on its own.
  public var isSettled: Bool { phase == .done && wasOffered }

  /// The new pane's cell offers its terminal, on each update and as it lands in a window. While the
  /// claim waits, the terminal takes focus once it is in a window and not hidden. While it holds, a
  /// terminal that lost focus to a move the user did not make takes it back (a rebuilt cell). True when
  /// focus moved to the terminal.
  @discardableResult
  public func offer(_ terminal: NSView) -> Bool {
    wasOffered = true
    switch phase {
    case .waiting:
      guard let window = terminal.window, !terminal.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(terminal)
      else { return false }
      hold(terminal, in: window)
      return true
    case .holding:
      return terminal === self.terminal && putBack()
    case .done:
      return false
    }
  }

  /// The launch failed, or the pane closed: nothing takes focus.
  public func cancel() {
    finish()
  }

  private func hold(_ terminal: NSView, in window: NSWindow) {
    phase = .holding
    self.terminal = terminal
    self.window = window
    responderWatch = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.focusMoved() }
    }
    holdEnd = Task { [weak self, holdPeriod] in
      guard (try? await Task.sleep(for: holdPeriod)) != nil else { return }
      self?.finish()
    }
  }

  /// The window's focus changed while the terminal holds it. A press or a menu has ended the claim
  /// already (each is seen before the window acts on it), so a move away is the app's: it goes back on
  /// the next turn, after AppKit's own change.
  private func focusMoved() {
    guard phase == .holding, let window, window.firstResponder !== terminal else { return }
    Task { [weak self] in
      self?.putBack()
    }
  }

  /// Gives focus back to the terminal while the hold lasts. Only a take by another view that shows
  /// counts against `maximumReturns`; focus lost to the window counts against `maximumLostReturns`. A
  /// terminal out of the window is between cells: its new cell offers it again, at no cost.
  @discardableResult
  private func putBack() -> Bool {
    guard phase == .holding, let window, let terminal, window.firstResponder !== terminal else { return false }
    let wasTaken = Self.isTaken(window.firstResponder, in: window)
    guard wasTaken ? returns < Self.maximumReturns : lostReturns < Self.maximumLostReturns else {
      finish()
      return false
    }
    guard terminal.window === window, !terminal.isHiddenOrHasHiddenAncestor else { return false }
    if wasTaken {
      returns += 1
    } else {
      lostReturns += 1
    }
    return window.makeFirstResponder(terminal)
  }

  /// Another view that shows has focus in `window`: not the window itself, nor a view that left it or
  /// is hidden or folded. A field being typed in counts as its field.
  static func isTaken(_ responder: NSResponder?, in window: NSWindow) -> Bool {
    guard let responder, responder !== window else { return false }
    guard let view = KeyboardFocusReturn.field(editedBy: responder) ?? responder as? NSView else { return true }
    return view.window === window && KeyboardFocusReturn.isShown(view)
  }

  /// Ends the claim. The watch, the observers and the hold stop, so nothing keeps the claim alive.
  private func finish() {
    guard phase != .done else { return }
    phase = .done
    input?.stop()
    input = nil
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    observers = []
    responderWatch?.invalidate()
    responderWatch = nil
    holdEnd?.cancel()
    holdEnd = nil
  }
}
