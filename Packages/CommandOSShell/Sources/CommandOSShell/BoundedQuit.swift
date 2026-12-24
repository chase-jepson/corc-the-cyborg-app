/// Runs an async stop with a time limit and tells each caller once when it is done (the quit path of Corc;
/// step 6 I0b). Swift concurrency only.
///
/// The main thread must never wait on a main-actor async stop: the stop needs the main actor to finish, so a
/// blocking wait would hang the quit. `applicationShouldTerminate` returns `.terminateLater`, calls `run`, and
/// replies from `finish`.
///
/// The two tasks capture `self` strongly on purpose: both end (the stop ends or the limit passes), and a caller that
/// drops its reference mid-quit must still get its `finish`.
///
/// A second `run` while a stop is in flight JOINS it: `work` runs once, and every call's `finish` runs exactly
/// once, when that single stop ends or the FIRST call's limit passes. A call that arrives after the limit passed
/// but before the stop ended finishes at once; the stop is not started again.
@MainActor
public final class BoundedQuit {
  private var isWorkRunning = false
  private var hasFinished = false
  private var waiting: [@MainActor () -> Void] = []

  public init() {}

  /// Starts `work` (unless one is running) and returns at once. `finish` runs on the main actor, exactly once.
  public func run(
    limit: Duration, work: @escaping @MainActor () async -> Void, finish: @escaping @MainActor () -> Void
  ) {
    if isWorkRunning {
      if hasFinished { finish() } else { waiting.append(finish) }
      return
    }
    isWorkRunning = true
    hasFinished = false
    waiting = [finish]
    let timer = Task { @MainActor in
      do { try await Task.sleep(for: limit) } catch { return }  // cancelled: the stop ended first
      self.fireAll()
    }
    Task { @MainActor in
      await work()
      timer.cancel()
      self.fireAll()
      self.isWorkRunning = false
    }
  }

  private func fireAll() {
    hasFinished = true
    let pending = waiting
    waiting = []
    for action in pending { action() }
  }
}
