import AppKit

/// When a Sessions grid cell's terminal takes keyboard focus. SwiftUI builds a NEW host view for a cell
/// whenever the grid's structure changes: scroll mode turning on or off (the editor unfolding for the
/// first file, or folding as the last tab closes), Grid ↔ Single, maximize, a banner. Each host used to
/// take focus as its cell became focused, and a new host starts unfocused, so every rebuild of the
/// focused cell took typing from the editor or the Find bar (lane-hosthop, 2026-10-02). The rule now
/// lives with the grid, which outlives its hosts:
/// - The terminal takes focus when the user chooses its pane (a click, ⌘1–9, Go to), the focused one
///   too, and when the grid is first built. Once: never again for a new host of the same cell.
/// - When the app moves the grid's focus on its own (`AppMove`), the terminal takes focus if typing was
///   in the grid, or nowhere. If a view outside the grid has it (the file, the Find bar), only the border
///   moves.
/// - A rebuilt host keeps focus its terminal had as it left its last host, if nothing took it since. It
///   never takes focus the terminal did not have.
/// - A pane just started has a claim, which decides instead (R2, `NewPaneFocus`). Its cell never takes
///   focus on its own after.
/// Outside a grid (the Agents sheet) each host has a rule of its own, so its terminal takes focus as the
/// host first shows it.
@MainActor
public final class GridTerminalFocus {
  /// The grid's focused cell, as that cell sees it.
  public struct Request: Equatable, Sendable {
    public let paneID: UUID
    /// How often the user had chosen a pane: choosing the focused pane again is a new request.
    public let choice: Int

    public init(paneID: UUID, choice: Int = 0) {
      self.paneID = paneID
      self.choice = choice
    }
  }

  /// A move of the grid's focus that the app makes on its own, not a choice of the user's: the focused
  /// pane went (closed, stopped from the Agents sheet, relaunched from it), or the first pane came to an
  /// empty grid. Begun before any terminal goes (`beginAppMove`), so it can tell whether typing was in
  /// the grid.
  public struct AppMove {
    let paneID: UUID?
    let typingWasInGrid: Bool
  }

  /// A terminal that had keyboard focus as it left its host, and the window it had it in. The window is
  /// held by identity only: a host also leaves as its window is deallocated, and a weak reference to a
  /// window being deallocated is fatal.
  private struct Departure {
    weak var terminal: NSView?
    let window: ObjectIdentifier
  }

  /// The request a terminal last took focus for, or a claim decided.
  private var applied: Request?
  /// By terminal, until it shows again.
  private var departures: [ObjectIdentifier: Departure] = [:]
  /// The window the grid's cells show their terminals in, by identity as for `Departure`: the only
  /// window where typing counts as in the grid.
  private var gridWindow: ObjectIdentifier?
  /// Where the app moved the grid's focus while typing was not in the grid: its terminal takes focus as
  /// it shows only if nothing has typing then.
  private var movedByApp: Request?

  public init() {}

  /// A move the app makes on its own begins (`AppMove`): before any terminal goes. `focusedID`: the
  /// grid's focused pane now. `terminal`: that pane's terminal, if it has one. Typing was in the grid
  /// only if that terminal has keyboard focus in the grid's own window — not in the Agents sheet's, which
  /// can borrow it.
  public func beginAppMove(from focusedID: UUID?, terminal: NSView?) -> AppMove {
    guard let terminal, let window = terminal.window, ObjectIdentifier(window) == gridWindow else {
      return AppMove(paneID: focusedID, typingWasInGrid: false)
    }
    return AppMove(paneID: focusedID, typingWasInGrid: window.firstResponder === terminal)
  }

  /// `terminal` is about to leave its host, or its host the window. If it has keyboard focus, its next
  /// host keeps it.
  public func terminalWillLeave(_ terminal: NSView) {
    guard let window = terminal.window, window.firstResponder === terminal else { return }
    departures[ObjectIdentifier(terminal)] = Departure(terminal: terminal, window: ObjectIdentifier(window))
  }

  /// `move` is over, and `request` is the focused cell's now. If the focus moved, its terminal takes
  /// typing when typing was in the grid: it follows the user from the cell that went. Otherwise it takes
  /// typing as it shows only if no shown view of its window has it then (closing the last tab can leave
  /// it on the window): that steals nothing, and keys would drop until a click. If the file, the Find
  /// bar or any other field has typing, only the border moves (corc, review INFO-7 and "a").
  public func finish(_ move: AppMove, at request: Request?) {
    guard let request, request.paneID != move.paneID else { return }
    movedByApp = move.typingWasInGrid ? nil : request
  }

  /// `terminal` shows in its cell's host: after each update, and as the host lands in a window.
  /// `request`: the cell's, while it is the grid's focused cell. True when focus moved to the terminal.
  @discardableResult
  public func show(_ terminal: NSView, request: Request?, claim: NewPaneFocus?) -> Bool {
    guard let window = terminal.window else { return false }
    gridWindow = ObjectIdentifier(window)
    let departure = departures.removeValue(forKey: ObjectIdentifier(terminal))
    let hadFocusHere = departure?.terminal === terminal && departure?.window == ObjectIdentifier(window)
    if let claim {
      if let request { applied = request }
      if claim.offer(terminal) { return true }
    } else if let request, request != applied {
      applied = request
      if request == movedByApp {
        movedByApp = nil
        guard !NewPaneFocus.isTaken(window.firstResponder, in: window) else { return false }
      }
      return window.makeFirstResponder(terminal)
    }
    // A rebuilt host keeps only focus its terminal had, while that is still the focused cell's (a pane
    // hidden by Single mode and shown again unfocused never does), and no view of the window took it.
    guard hadFocusHere, let request, request == applied, !NewPaneFocus.isTaken(window.firstResponder, in: window)
    else { return false }
    return window.makeFirstResponder(terminal)
  }
}
