import Foundation

/// An answer a launch needs from the user's own config files — the MED-4 MCP-server check, the status
/// line — kept per account and launch folder and read off the calling thread (review-f2 B9): a launch on
/// the main thread never waits on a file that may sit on a stale network mount.
///
/// - `answer` returns what is cached and refreshes it in the background, one read at a time per key, so
///   the next launch gets a fresh answer.
/// - An answer counts only while it is younger than `maximumAge`, counted from the start of its read
///   (review-f2 N1): an older one is as good as none, so a config file changed since reaches the launch.
/// - With no answer that counts, a caller that may wait (`waitingUpTo`, off the main thread) reads it
///   within that time; one that may not (the main thread) gets nil and decides itself: the MED-4 check
///   fails closed, the status line chains nothing.
/// - `warm` reads ahead (a project opened, the app started, a launch form shows).
public final class LaunchLookupCache<Value: Sendable>: @unchecked Sendable {
  public typealias Key = LaunchLookupKey

  /// An answer and when its read started, on `clock`.
  private struct Answer {
    let value: Value
    let readAt: TimeInterval
  }

  private let lock = NSLock()
  private var answers: [Key: Answer] = [:]
  private var reading: Set<Key> = []
  private let read: @Sendable (Key) -> Value
  private let maximumAge: TimeInterval
  private let clock: @Sendable () -> TimeInterval
  private let startThread: @Sendable (@escaping @Sendable () -> Void) -> Void

  /// `clock`: seconds that never run backwards (`LaunchLookupFreshness.now` unless a test injects one).
  /// `startThread`: runs a read on a thread of its own (tests pass their own).
  public init(
    maximumAge: TimeInterval = LaunchLookupFreshness.maximumAge,
    clock: @escaping @Sendable () -> TimeInterval = LaunchLookupFreshness.now,
    read: @escaping @Sendable (Key) -> Value,
    startThread: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { Thread.detachNewThread($0) }
  ) {
    self.maximumAge = maximumAge
    self.clock = clock
    self.read = read
    self.startThread = startThread
  }

  /// The cached answer for `key` while it is younger than `maximumAge`, refreshed in the background;
  /// with none, read within `waitingUpTo` when given, else nil.
  public func answer(_ key: Key, waitingUpTo timeout: TimeInterval? = nil) -> Value? {
    let now = clock()
    if let cached = lock.withLock({ answers[key] }), now - cached.readAt <= maximumAge {
      refresh(key)
      return cached.value
    }
    guard let timeout else {
      refresh(key)
      return nil
    }
    let read = read
    guard let value = BoundedWork.run(timeout: timeout, { read(key) }) else { return nil }
    keep(value, readAt: now, for: key)
    return value
  }

  /// Reads `key` ahead, in the background.
  public func warm(_ key: Key) {
    refresh(key)
  }

  private func refresh(_ key: Key) {
    guard lock.withLock({ reading.insert(key).inserted }) else { return }
    let read = read
    let clock = clock
    startThread { [self] in
      let readAt = clock()
      let value = read(key)
      keep(value, readAt: readAt, for: key)
      lock.withLock { _ = reading.remove(key) }
    }
  }

  /// Keeps the answer whose read started last: one that started earlier and finished later never
  /// replaces it.
  private func keep(_ value: Value, readAt: TimeInterval, for key: Key) {
    lock.withLock {
      if let kept = answers[key], kept.readAt > readAt { return }
      answers[key] = Answer(value: value, readAt: readAt)
    }
  }
}

/// How long a launch lookup's answer counts (review-f2 N1).
public enum LaunchLookupFreshness {
  /// 30 s: a config change reaches every launch that starts more than 30 s after it, while a launch form
  /// that reads ahead every `rewarmInterval` always finds an answer that still counts.
  public static let maximumAge: TimeInterval = 30
  /// How often a showing launch form reads its lookups ahead again: a third of `maximumAge`, so a slow
  /// read still lands in time.
  public static let rewarmInterval: TimeInterval = 10

  /// The clock an answer's age runs on: seconds on `CLOCK_MONOTONIC_RAW`, which never run backwards and
  /// keep counting while the Mac sleeps (review-cx L3). An answer read before a sleep is as old after it
  /// as the time that passed: a config on a network mount, or synced from another Mac, may change while
  /// this one sleeps. `ProcessInfo.systemUptime` stops in a sleep.
  public static func now() -> TimeInterval {
    TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
  }
}

/// One launch's lookups are per account (its config folder) and launch folder.
public struct LaunchLookupKey: Hashable, Sendable {
  public let accountConfigDirectory: String
  public let launchDirectory: String

  public init(accountConfigDirectory: String, launchDirectory: String) {
    self.accountConfigDirectory = accountConfigDirectory
    self.launchDirectory = launchDirectory
  }
}
