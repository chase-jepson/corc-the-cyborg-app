import Foundation

/// The colors a pane's terminal shows right now, shared between the app (which changes them on a theme
/// switch) and every pane's read loop (which answers color queries with them). Lock-protected: the read
/// loops run on their own threads.
public final class LiveTerminalColors: @unchecked Sendable {
  private let lock = NSLock()
  private var current: TerminalColors

  public init(_ colors: TerminalColors) {
    current = colors
  }

  public var colors: TerminalColors {
    get {
      lock.lock()
      defer { lock.unlock() }
      return current
    }
    set {
      lock.lock()
      current = newValue
      lock.unlock()
    }
  }
}
