import AppKit
import PlaybookRunner

/// The scheduler's clock in the app (plan §3.10; lane PB3): the engine's launch (sweep, scan, first
/// tick), then a tick every 60 s while Corc is open, plus the wake notice. Every rule — due
/// slots, catch-up, the lock, the usage stop — is `PlaybookEngine`'s, tested on an injected clock;
/// this only calls it. Schedules run only while Corc is open (launchd is Phase 4).
@MainActor
final class PlaybookScheduler {
  private let engine: PlaybookEngine
  private var loop: Task<Void, Never>?
  private var wakeObserver: (any NSObjectProtocol)?

  init(engine: PlaybookEngine) {
    self.engine = engine
  }

  func start() {
    guard loop == nil else { return }
    loop = Task { [engine] in
      await engine.start()
      // Every pass sleeps: a cancelled sleep throws at once and the loop ends, never spins.
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(PlaybookServiceTunables.tickInterval))
        guard !Task.isCancelled else { return }
        await engine.tick()
      }
    }
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [engine] _ in
      Task { @MainActor in await engine.didWake() }
    }
  }

  /// Quit: no more ticks.
  func stop() {
    loop?.cancel()
    loop = nil
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    wakeObserver = nil
  }
}
