/// While Corc is the active app, asks for a missing-folder check every `interval` (QA pass 4
/// LOW-3). A project folder renamed, moved or deleted while Corc stayed frontmost showed as
/// missing only after the app was re-activated; meanwhile the window kept offering New Shell and New
/// Agent for a folder that was gone. Off while another app is active: becoming active checks anyway.
///
/// Every pass sleeps first, so the loop never spins. `check` is `AppModel.refreshMissingProjects`:
/// off the main thread, one check at a time, and it only decides what the window shows — it never
/// acts on a folder.
@MainActor
public final class MissingFolderPoll {
  public static let interval: Duration = .seconds(3)

  private let interval: Duration
  private let sleep: @Sendable (Duration) async throws -> Void
  private let check: @MainActor () -> Void
  private var loop: Task<Void, Never>?

  public init(
    interval: Duration = MissingFolderPoll.interval,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    check: @escaping @MainActor () -> Void
  ) {
    self.interval = interval
    self.sleep = sleep
    self.check = check
  }

  public var isPolling: Bool { loop != nil }

  /// The app became active (start, once) or stopped being active (stop).
  public func setActive(_ isActive: Bool) {
    guard isActive else {
      loop?.cancel()
      loop = nil
      return
    }
    guard loop == nil else { return }
    loop = Task { [interval, sleep, weak self] in
      while !Task.isCancelled {
        do { try await sleep(interval) } catch { return }
        guard !Task.isCancelled, let self else { return }
        self.check()
      }
    }
  }
}
