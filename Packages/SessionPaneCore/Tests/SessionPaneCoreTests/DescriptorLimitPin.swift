import Darwin

/// Pins a low soft RLIMIT_NOFILE while a test runs. Every forked session child closes each fd number
/// below that limit before it execs (~245k from a terminal-launched run), which takes up to a second
/// under load. Tests that do not measure that cost pin it low so load cannot skew their timing.
/// Children of the app itself are never lowered; this is test-only.
struct DescriptorLimitPin {
  static let pinnedSoftLimit: rlim_t = 1_024

  private let original: rlimit

  init() {
    var current = rlimit()
    getrlimit(RLIMIT_NOFILE, &current)
    original = current
    var pinned = current
    pinned.rlim_cur = min(current.rlim_cur, Self.pinnedSoftLimit)
    setrlimit(RLIMIT_NOFILE, &pinned)
  }

  func restore() {
    var restored = original
    setrlimit(RLIMIT_NOFILE, &restored)
  }
}
